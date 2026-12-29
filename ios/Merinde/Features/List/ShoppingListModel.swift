import Foundation
import Observation

/// Owns the household's shopping list.
@MainActor
@Observable
final class ShoppingListModel {
    enum State: Equatable {
        case loading, loaded
        /// The first load failed; there is nothing to show.
        case failed(String)
    }

    private(set) var state = State.loading
    private(set) var errorMessage: String?
    /// What was typed or dictated and isn't on the list yet.
    private(set) var entries: [ListEntry] = []

    /// Rows that came with a refresh, for a few seconds.
    private(set) var justAdded: Set<ListItem.ID> = []

    /// As the backend has it.
    private var saved: [ListItem] = [] { didSet { if saved != oldValue { keep() } } }
    /// Ticks made here that the backend doesn't have yet, the last one per item.
    private(set) var unsent: [ListItem.ID: ListTick] = [:] { didSet { if unsent != oldValue { keep() } } }
    /// Foods from a button are being added; another tap would only say that they are there.
    private(set) var isAdding = false
    /// The backend couldn't be reached with the last ticks.
    private(set) var isWaiting = false

    /// The whole list, as it shows.
    var items: [ListItem] {
        saved.map { item in
            guard let tick = unsent[item.id] else { return item }
            var item = item
            item.apply(tick)
            return item
        }
    }

    /// What still has to be bought.
    var open: [ListItem] { items.filter { !$0.isTicked } }
    /// In the cart, the last one first.
    var ticked: [ListItem] { items.filter(\.isTicked).sorted { ($0.tickedAt ?? .distantPast) > ($1.tickedAt ?? .distantPast) } }

    var aisles: [(aisle: Aisle, items: [ListItem])] {
        let groups = Dictionary(grouping: open, by: \.aisle)
        return Aisle.allCases.compactMap { aisle in groups[aisle].map { (aisle, $0) } }
    }

    /// For Share: what is still to buy, one per line.
    var text: String {
        open.map { item in ["•", item.name, item.amountText].compactMap(\.self).joined(separator: " ") }.joined(separator: "\n")
    }

    /// The most the backend takes at once.
    private static let batch = 60
    static let maxTicks = 200

    /// Ticks were saved, which changes the pantry too.
    @ObservationIgnored var onTicksSaved: () async -> Void = {}

    @ObservationIgnored private let service: any ShoppingListService
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    /// Counts local changes, so a load that began before one doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var order = LoadOrder()
    /// Sending the ticks, one request at a time.
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?

    /// Whose list this is. Nil before `start` and after signing out.
    @ObservationIgnored private var owner: (household: UUID, user: UUID)?
    @ObservationIgnored private let store: PhoneStore?
    private static let file = "shopping-list.json"
    /// How long a new row is marked.
    @ObservationIgnored private let markTime: Duration
    /// Until ticks that couldn't be sent are tried again.
    @ObservationIgnored private let retryTime: Duration

    init(service: any ShoppingListService, store: PhoneStore? = nil, markTime: Duration = .seconds(5), retryTime: Duration = .seconds(20)) {
        self.service = service
        self.store = store
        self.markTime = markTime
        self.retryTime = retryTime
    }

    /// Whose list to show, as this phone last knew it and with the ticks it didn't send.
    func start(for household: HouseholdInfo) {
        let new = (household: household.id, user: household.currentUserID)
        if let owner {
            guard owner != new else { return }
            reset()
        }
        let known = store?.read(SavedList.self, from: Self.file)
        if let known, known.household == new.household, known.user == new.user {
            if state != .loaded {
                saved = known.items
                state = .loaded
            }
            for tick in known.ticks where unsent[tick.item] == nil { unsent[tick.item] = tick }
        } else {
            // Someone else's, from a session that ended by itself.
            store?.erase(Self.file)
        }
        owner = new
        keep()
    }

    /// At once, since iOS may end the app any time.
    private func keep() {
        guard let owner, state == .loaded else { return }
        store?.write(SavedList(household: owner.household, user: owner.user, items: saved, ticks: Array(unsent.values)), to: Self.file)
    }

    /// Sends what wasn't sent, then reads the list. A failed refresh keeps the list on screen.
    func load() async {
        let generation = resetCount
        await send()
        guard generation == resetCount else { return }
        let (changes, number) = (changeCount, order.next())
        do {
            let latest = try await service.items()
            guard generation == resetCount, !order.isOld(number) else { return }
            guard changes == changeCount else { return await load() }
            let isFirst = state != .loaded
            show(latest, number)
            state = .loaded
            if isFirst { keep() }
            errorMessage = nil
        } catch {
            guard !Self.isCancellation(error), generation == resetCount, !order.isOld(number) else { return }
            let isOffline = AIFailure(error) == .offline
            let message = isOffline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load the list. Try again.")
            // Offline the list is as good as it gets, and the screen says so.
            if state == .loaded { errorMessage = isOffline ? nil : message } else { state = .failed(message) }
        }
    }

    /// Marks what is new, unless it is the first load.
    private func show(_ latest: [ListItem], _ number: Int) {
        order.show(number)
        let known = Set(saved.map(\.id))
        let new = state == .loaded ? Set(latest.map(\.id)).subtracting(known) : []
        saved = latest
        guard !new.isEmpty else { return }
        justAdded.formUnion(new)
        Task {
            try? await Task.sleep(for: markTime)
            justAdded.subtract(new)
        }
    }

    // MARK: Ticking

    /// Shows at once, also without internet, and is sent as soon as possible.
    func setTicked(_ id: ListItem.ID, _ isTicked: Bool) {
        guard let owner, let item = items.first(where: { $0.id == id }), item.isTicked != isTicked else { return }
        unsent[id] = ListTick(item: id, isTicked: isTicked, at: Date(), by: owner.user)
        Task { await send() }
    }

    /// Sends the ticks that weren't. Those it can't send stay for the next time.
    func send() async {
        while let running = sending { await running.value }
        guard !unsent.isEmpty, owner != nil else { return }
        let generation = resetCount
        let task = Task { await sendAll(generation) }
        sending = task
        await task.value
    }

    /// For the person of this `generation`. The next one doesn't wait for it, and has their own.
    private func sendAll(_ generation: Int) async {
        defer { if generation == resetCount { sending = nil } }
        // More may be ticked while these are on their way.
        while generation == resetCount, !unsent.isEmpty {
            // The oldest first, as many as the server takes at once.
            let batch = unsent.values.sorted { $0.at < $1.at }.prefix(Self.maxTicks)
            let ticks = Dictionary(uniqueKeysWithValues: batch.map { ($0.item, $0) })
            var refused: Set<ListItem.ID> = []
            do {
                refused = try await service.tick(Array(batch))
            } catch where error.isRefusal {
                refused = Set(ticks.keys)
            } catch {
                guard generation == resetCount, !Self.isCancellation(error) else { return }
                isWaiting = error is URLError
                if !isWaiting { errorMessage = String(localized: "Couldn't save your ticks. They are sent again later.") }
                sendLater()
                return
            }
            guard generation == resetCount else { return }
            isWaiting = false
            // Someone else may have changed the same items later, so the backend has the last word.
            let number = order.next()
            let latest = try? await service.items()
            guard generation == resetCount else { return }
            changeCount += 1
            if order.isOld(number) {
                // What is on screen was read later, so it has these ticks.
            } else if let latest {
                show(latest, number)
                errorMessage = nil
            } else {
                for index in saved.indices where !refused.contains(saved[index].id) {
                    if let tick = ticks[saved[index].id] { saved[index].apply(tick) }
                }
            }
            if !refused.isEmpty { errorMessage = String(localized: "Couldn't save your ticks.") }
            for (id, tick) in ticks where unsent[id] == tick { unsent[id] = nil }
            if refused.count < ticks.count { Task { await onTicksSaved() } }
        }
    }

    /// The phone may think it has internet when the shop's signal is too weak, so a new connection isn't enough.
    private func sendLater() {
        retry?.cancel()
        retry = Task {
            try? await Task.sleep(for: retryTime)
            if !Task.isCancelled { await send() }
        }
    }

    /// For tests: waits until the ticks are sent or have to wait.
    func waitForTicks() async {
        await Task.yield()
        while let sending { await sending.value }
    }

    /// Takes the ticked items off the list, but not one somebody unticked meanwhile. False when it couldn't.
    @discardableResult
    func clearTicked() async -> Bool { await finishShopping() != nil }

    /// What was in the cart and is off the list now. Nil when that couldn't be saved.
    func finishShopping() async -> [ListItem]? {
        await send()
        // Clearing an item before its tick arrives would lose it for the pantry.
        guard unsent.isEmpty else {
            errorMessage = String(localized: "Needs internet. Check your connection and try again.")
            return nil
        }
        let done = ticked, ids = done.map(\.id)
        guard !ids.isEmpty else { return [] }
        let rows = rows(ids)
        return await change { try await self.service.clear(ids) }
            locally: { $0.removeAll { ids.contains($0.id) } } back: { Self.putBack(rows, in: &$0) } ? done : nil
    }

    // MARK: Changing items

    func setAmount(_ id: ListItem.ID, quantity: Double?, unit: PantryUnit?) async {
        let old = saved.first { $0.id == id }
        await change { try await self.service.setAmount(id, quantity: quantity, unit: unit) } locally: { items in
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            (items[index].quantity, items[index].unit) = (quantity, unit)
        } back: { items in
            // Unless it was changed again meanwhile.
            guard let old, let index = items.firstIndex(where: { $0.id == id }), items[index].quantity == quantity, items[index].unit == unit
            else { return }
            (items[index].quantity, items[index].unit) = (old.quantity, old.unit)
        }
    }

    /// Takes an item off the list and offers Undo.
    func remove(_ item: ListItem, toasts: ToastCenter) async {
        let (generation, rows) = (resetCount, rows([item.id]))
        guard await change({ try await self.service.remove(item.id) }, locally: { $0.removeAll { $0.id == item.id } }, back: { Self.putBack(rows, in: &$0) }),
            generation == resetCount
        else { return }
        toasts.show(String(localized: "Removed “\(item.name)”"), actionTitle: String(localized: "Undo"), action: button(for: generation) {
            await self.change { try await self.service.restore(item) } locally: { $0.append(item) } back: { $0.removeAll { $0.id == item.id } }
        })
    }

    /// What a button on a toast does. The toast may still show when someone else has signed in, and then it does nothing.
    private func button(for generation: Int, _ work: @escaping @MainActor () async -> Void) -> @MainActor () -> Void {
        { Task { if generation == self.resetCount { await work() } } }
    }

    /// These items and where they are, to put them back.
    private func rows(_ ids: [ListItem.ID]) -> [(index: Int, item: ListItem)] {
        saved.enumerated().filter { ids.contains($0.element.id) }.map { ($0.offset, $0.element) }
    }

    private static func putBack(_ rows: [(index: Int, item: ListItem)], in items: inout [ListItem]) {
        for row in rows where !items.contains(where: { $0.id == row.item.id }) { items.insert(row.item, at: min(row.index, items.count)) }
    }

    /// Shows a change at once. When it can't be saved, `back` takes it back, and nothing else: more may have been
    /// saved meanwhile.
    @discardableResult
    private func change(
        _ save: () async throws -> Void, locally: (inout [ListItem]) -> Void, back: (inout [ListItem]) -> Void
    ) async -> Bool {
        let generation = resetCount
        changeCount += 1
        locally(&saved)
        do {
            try await save()
            guard generation == resetCount else { return true }
            changeCount += 1
            await load()
            return true
        } catch {
            guard generation == resetCount else { return false }
            changeCount += 1
            back(&saved)
            await load()
            errorMessage = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't save the change. Try again.")
            return false
        }
    }

    // MARK: Adding

    func contains(_ name: String, productID: UUID?) -> Bool { item(for: name, productID: productID) != nil }

    /// The food still to buy, also as "ou" for "ouă".
    private func item(for name: String, productID: UUID?) -> ListItem? {
        let words = FoodName.words(name), open = open
        return open.first { $0.productID != nil && $0.productID == productID } ?? open.first { FoodName.words($0.name) == words }
    }

    /// Whether the list has it already, and as much as is needed.
    func covers(_ food: NeededFood) -> Bool {
        guard let item = item(for: food.name, productID: food.productID) else { return false }
        guard let there = item.quantity, let quantity = food.quantity, let unit = food.unit,
            let needed = unit.convert(quantity, to: item.unit ?? .pc)
        else { return true }
        return needed <= there + 0.001
    }

    /// Adds what was typed or dictated, read by the pantry's parser. More can be added meanwhile.
    func add(_ text: String, reader: any PantryService, toasts: ToastCenter) {
        let entry = ListEntry(text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !entry.text.isEmpty else { return }
        entries.append(entry)
        read(entry, reader: reader, toasts: toasts)
    }

    func retry(_ entry: ListEntry, reader: any PantryService, toasts: ToastCenter) {
        var entry = entry
        // An answer of ours that can't be used would come back under the same id.
        if entry.status == .failed(.unusableAnswer) {
            entry.call = AICall()
            if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index].call = entry.call }
        }
        read(entry, reader: reader, toasts: toasts)
    }

    /// Without reading it.
    func addAsWritten(_ entry: ListEntry, toasts: ToastCenter) {
        finish(entry, toasts: toasts) { entry.asWritten }
    }

    func dismiss(_ entry: ListEntry) { entries.removeAll { $0.id == entry.id } }

    private func read(_ entry: ListEntry, reader: any PantryService, toasts: ToastCenter) {
        finish(entry, toasts: toasts) {
            let foods = try await reader.read(entry.text, entry.call, isShoppingList: true).map(NeededFood.init)
            if foods.isEmpty { throw AIFailure.unusableAnswer }
            return foods
        }
    }

    private func finish(_ entry: ListEntry, toasts: ToastCenter, foods: @escaping () async throws -> [NeededFood]) {
        set(entry.id, .adding)
        let generation = resetCount
        Task {
            do {
                let foods = try await foods()
                // Signed out or dismissed meanwhile.
                guard generation == resetCount, entries.contains(where: { $0.id == entry.id }) else { return }
                var left = foods, additions: [ListAddition] = []
                try await add(&left, to: &additions)
                guard generation == resetCount else { return }
                await load()
                guard generation == resetCount else { return }
                dismiss(entry)
                if additions.isEmpty { toasts.show(String(localized: "Already on the list"), actionTitle: String(localized: "OK")) {} }
            } catch {
                if generation == resetCount { set(entry.id, .failed(AIFailure(error))) }
            }
        }
    }

    private func set(_ id: ListEntry.ID, _ status: ListEntry.Status) {
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].status = status }
    }

    /// Adds the foods and offers Undo, or to try again when they couldn't be saved.
    func add(_ foods: [NeededFood], toasts: ToastCenter) async { await add(foods, after: [], toasts: toasts) }

    /// `done` is what an earlier try has added, so that Undo takes it all back.
    private func add(_ foods: [NeededFood], after done: [ListAddition], toasts: ToastCenter) async {
        guard !isAdding else { return }
        let generation = resetCount
        isAdding = true
        var left = foods, additions = done
        do {
            try await add(&left, to: &additions)
            guard generation == resetCount else { return }
            await load()
            guard generation == resetCount else { return }
            isAdding = false
            guard !additions.isEmpty else {
                return toasts.show(String(localized: "Already on the list"), actionTitle: String(localized: "OK")) {}
            }
            let all = additions
            toasts.show(String(localized: "Added \(all.count) to the list"), actionTitle: String(localized: "Undo"), action: button(for: generation) {
                await self.undo(all, toasts: toasts)
            })
        } catch {
            guard generation == resetCount else { return }
            // Before the toast: its "Try again" can be tapped while the list loads.
            isAdding = false
            let (rest, saved) = (left, additions)
            toasts.show(String(localized: "Couldn't add to the list"), actionTitle: String(localized: "Try again"), action: button(for: generation) {
                await self.add(rest, after: saved, toasts: toasts)
            })
            // What was added before it failed shows.
            if rest.count < foods.count { await load() }
        }
    }

    /// Takes each part out of `foods` once it is saved.
    private func add(_ foods: inout [NeededFood], to additions: inout [ListAddition]) async throws {
        // By the name on the list, so that it stays one row.
        for index in foods.indices {
            if let item = item(for: foods[index].name, productID: foods[index].productID) { foods[index].name = item.name }
        }
        let generation = resetCount
        while !foods.isEmpty {
            let part = Array(foods.prefix(Self.batch))
            additions += try await service.add(part)
            // Signed out: the rest would go to the next person's household.
            guard generation == resetCount else { throw CancellationError() }
            foods.removeFirst(part.count)
            changeCount += 1
        }
    }

    private func undo(_ additions: [ListAddition], toasts: ToastCenter) async {
        let generation = resetCount
        var left = additions
        do {
            // The last one first, as it may have raised an amount that an earlier one added.
            while !left.isEmpty {
                let part = Array(left.suffix(Self.batch))
                try await service.undo(part.reversed())
                guard generation == resetCount else { return }
                left.removeLast(part.count)
            }
        } catch {
            guard generation == resetCount else { return }
            let rest = left
            toasts.show(String(localized: "Couldn't undo"), actionTitle: String(localized: "Try again"), action: button(for: generation) {
                await self.undo(rest, toasts: toasts)
            })
        }
        changeCount += 1
        await load()
    }

    /// Back to the start when the person signs out. Ticks that weren't sent are lost.
    func reset() {
        pause()
        store?.erase(Self.file)
    }

    /// Back to the start when the session has ended by itself. What the phone keeps stays, with the ticks that
    /// weren't sent, until the same person is back.
    func pause() {
        resetCount += 1
        owner = nil
        retry?.cancel()
        // The next person doesn't wait for this one's request.
        sending = nil
        isWaiting = false
        state = .loading
        saved = []
        unsent = [:]
        entries = []
        isAdding = false
        justAdded = []
        errorMessage = nil
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
