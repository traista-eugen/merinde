import Foundation
import Observation

/// What the household spent, what got dearer or cheaper, and what the shopping list costs at each shop. The backend
/// works all of it out: nothing here is a saving it didn't give.
@MainActor
@Observable
final class PricesModel {
    enum State: Equatable {
        case loading, loaded
        /// The first load failed; there is nothing to show.
        case failed
    }

    private(set) var state = State.loading
    private(set) var spending: [SpendingPeriod: [Spending]] = [:]
    private(set) var changes: PriceChanges?
    /// A refresh failed: what shows is from before.
    private(set) var isOld = false
    /// Nil when it isn't known. For a moment after a tick it is still the one from before.
    private(set) var list: ListPrices?

    /// What was still to buy when `list` was asked for.
    @ObservationIgnored private var listed: [ListItem] = []
    @ObservationIgnored let service: any PriceService
    @ObservationIgnored private let waitTime: Duration
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    @ObservationIgnored private var order = LoadOrder()
    @ObservationIgnored private var listOrder = LoadOrder()

    init(service: any PriceService, waitTime: Duration = .milliseconds(800)) { (self.service, self.waitTime) = (service, waitTime) }

    /// Back to the start when the person signs out or their household goes.
    func reset() {
        resetCount += 1
        (state, spending, changes, isOld, list, listed) = (.loading, [:], nil, false, nil, [])
    }

    func load() async {
        let (generation, number, today) = (resetCount, order.next(), Day())
        do {
            async let week = service.spending(by: .week, today: today)
            async let month = service.spending(by: .month, today: today)
            async let latest = service.changes(today: today)
            let answers = try await (week, month, latest)
            guard generation == resetCount, !order.isOld(number) else { return }
            order.show(number)
            (spending, changes, state, isOld) = ([.week: answers.0, .month: answers.1], answers.2, .loaded, false)
        } catch {
            guard generation == resetCount, !order.isOld(number), !Task.isCancelled else { return }
            if state == .loaded { isOld = true } else { state = .failed }
        }
    }

    /// Asks again after a change of the list. `items` is what is still to buy. The backend only counts what it knows, so
    /// while ticks are on their way (`isSent` is false) this waits for the next call. Offline only the sums for these very
    /// items stay.
    func loadList(for items: [ListItem], isSent: Bool = true, isOffline: Bool = false) async {
        let generation = resetCount
        guard !items.isEmpty else {
            // An answer on its way is for a list that is gone.
            listOrder.show(listOrder.next())
            return (list, listed) = (nil, [])
        }
        if isOffline {
            if !Self.isSame(items, listed) { list = nil }
            return
        }
        guard isSent else { return }
        // Several ticks in a row ask once.
        if list != nil { try? await Task.sleep(for: waitTime) }
        guard !Task.isCancelled, generation == resetCount else { return }
        let number = listOrder.next()
        do {
            let latest = try await service.listPrices(today: Day())
            guard generation == resetCount, !listOrder.isOld(number) else { return }
            listOrder.show(number)
            (list, listed) = (latest, items)
        } catch {
            guard !listOrder.isOld(number), !Task.isCancelled else { return }
            // Sums for another list would be wrong.
            if !Self.isSame(items, listed) { list = nil }
        }
    }

    private static func isSame(_ one: [ListItem], _ other: [ListItem]) -> Bool {
        func key(_ items: [ListItem]) -> [String] { items.map { "\($0.id) \($0.quantity ?? 0) \($0.unit?.rawValue ?? "")" }.sorted() }
        return key(one) == key(other)
    }
}
