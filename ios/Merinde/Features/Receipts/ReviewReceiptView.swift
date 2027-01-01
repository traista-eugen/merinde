import SwiftUI

/// What was read from a receipt, to check before it is saved.
struct ReviewReceiptView: View {
    let draft: ReceiptDraft
    @Binding var path: [ReceiptSheet.Page]
    let onClose: () -> Void

    @Environment(ReceiptsModel.self) private var receipts
    @Environment(HouseholdModel.self) private var household
    @Environment(ToastCenter.self) private var toasts
    @Environment(Connectivity.self) private var connectivity

    @State private var showsFromList = false
    @State private var asksToSave = false
    @State private var asksToDiscard = false
    @State private var couldNotDiscard = false

    /// On its way, or it may be saved: nothing can be changed.
    private var isLocked: Bool { draft.status == .waiting }
    @State private var isSending = false

    var body: some View {
        List {
            problems
            header
            if !draft.toCheck.isEmpty { check }
            if !draft.fromList.isEmpty { fromList }
            if !draft.matched.isEmpty { matched }
            ending
        }
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) { action }
        .navigationTitle("Receipt")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    if !isLocked { Button("Add a line", systemImage: "plus", action: addLine) }
                    Button("Throw this receipt away", systemImage: "trash", role: .destructive) { asksToDiscard = true }
                }
                .disabled(isSending)
            }
        }
        .confirmationDialog("Throw this receipt away?", isPresented: $asksToDiscard, titleVisibility: .visible) {
            Button("Throw away", role: .destructive, action: discard)
        } message: {
            Text(draft.discardText)
        }
        .alert("Check this before saving", isPresented: $asksToSave) {
            Button("Save anyway", action: save)
            Button("Check again", role: .cancel) {}
        } message: {
            Text(questions.joined(separator: "\n"))
        }
        .alert("Couldn't throw it away", isPresented: $couldNotDiscard) {
            Button("OK") {}
        } message: {
            Text("It may be saved already, and that needs internet to undo. Try again later.")
        }
        .task(id: draft.twin?.id) { await receipts.findTwin(of: draft.id) }
        .announces(draft.isRefused ? Self.refused : nil)
    }

    // MARK: What to look at first

    private static var refused: String { String(localized: "Merinde couldn't save this receipt") }

    @ViewBuilder
    private var problems: some View {
        if isLocked, !isSending {
            ReceiptNotice(
                title: String(localized: "Waiting to be sent"),
                text: draft.canBeTakenBack
                    ? String(localized: "Merinde sends it by itself when there is internet.")
                    : String(localized: "It may be saved already, so it can't be changed now. Merinde sends it again by itself."),
                systemImage: "icloud.and.arrow.up", color: .saffron
            ) {
                if draft.canBeTakenBack { Button("Change it") { receipts.takeBack(draft.id) } }
            }
        }
        if draft.isRefused {
            ReceiptNotice(
                title: Self.refused, text: String(localized: "Check the date, the shop and the amounts, and try again. Nothing is lost."),
                systemImage: "exclamationmark.circle", color: .beet) {}
        }
        if let twin = draft.twin {
            ReceiptNotice(
                title: String(localized: "Saved already?"), text: ReceiptText.twin(twin, in: household.household),
                systemImage: "doc.on.doc", color: .saffron
            ) {
                if let id = twin.id { Button("See it") { path.append(.saved(id)) } }
                Button("It's another one") { change { $0.isAnother() } }
                Button("Throw this away", role: .destructive) { asksToDiscard = true }.tint(.beet)
            }
        }
        if draft.hasOddDate(), let date = draft.date {
            ReceiptNotice(
                title: oddDate(date), text: String(localized: "Years are easy to misread."), systemImage: "calendar.badge.exclamationmark", color: .saffron
            ) {
                Button("It's right") { change { $0.confirmDate() } }
                Button("Change it") { path.append(.header) }
            }
        }
    }

    private func oddDate(_ date: Day) -> String {
        String(localized: "\(date.date.formatted(date: .abbreviated, time: .omitted)). Is the year right?")
    }

    /// What has to be seen before it is saved.
    private var questions: [String] {
        let allergens = draft.unseenAllergens.map { "\($0.name): \(ReceiptText.says($0.hiddenAllergens))" }
        return (allergens.isEmpty ? [] : allergens + [String(localized: "The food keeps the warning.")])
            + (draft.hasOddDate() ? draft.date.map { [oddDate($0)] } ?? [] : [])
    }

    // MARK: The receipt

    private var header: some View {
        Section {
            Button { path.append(.header) } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        shop
                        Spacer(minLength: 0)
                        total(.trailing)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        shop
                        total(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isLocked)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Corrects the shop, the date and the total")
            if let difference = draft.difference, difference != 0, let currency = draft.currency {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ReceiptText.difference(difference, currency)).font(.subheadline.weight(.semibold)).foregroundStyle(Color.saffron)
                    Text(difference > 0
                        ? "A line may be missing. You can save it like this."
                        : "It may be a discount for the whole receipt, or a line that is there twice. You can save it like this.")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                    if difference > 0, !isLocked { Button("Add a line", action: addLine).font(.subheadline.weight(.semibold)).buttonStyle(.borderless) }
                }
            }
        }
        .listRowBackground(Color.card)
    }

    private var shop: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(draft.shop).font(.title3.weight(.semibold)).fontDesign(.serif).foregroundStyle(Color.ink)
            Text(ReceiptText.place(draft.branch, draft.date, draft.time)).font(.footnote).foregroundStyle(Color.inkSecondary)
            if draft.date == nil { missing("When was it?") }
            switch (draft.currency == nil, draft.needsCountry) {
            case (true, true): missing("Which currency and country?")
            case (true, false): missing("Which currency?")
            case (false, true): missing("Which country?")
            case (false, false): EmptyView()
            }
        }
    }

    private func total(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            if let total = draft.totalText {
                Text(total).font(.title2.bold()).fontDesign(.serif).monospacedDigit().foregroundStyle(Color.ink)
            } else {
                missing("How much was it?")
            }
            if draft.saved > 0 {
                Text("saved \(Money.plain(draft.saved))").font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(Color.herb)
            }
        }
    }

    private func missing(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(Color.beet)
    }

    // MARK: Lines

    private var check: some View {
        Section {
            ForEach(draft.toCheck) { line in
                ReceiptLineRow(line: line, currency: draft.currency, isLocked: isLocked, onOpen: { path.append(.match(line.id)) }, change: change(line)) {
                    path.append(.line(line.id))
                }
                .listRowBackground(Color.card.overlay(Color.saffron.opacity(0.2)))
            }
        } header: {
            Label { Text("Check these · \(draft.toCheck.count)") } icon: { Image(systemName: "exclamationmark.circle") }
                .foregroundStyle(Color.saffron)
                .fontWeight(.semibold)
        }
    }

    private var fromList: some View {
        Section {
            if showsFromList { ForEach(draft.fromList) { row($0) } }
        } header: {
            Button { withAnimation { showsFromList.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(showsFromList ? 90 : 0)).accessibilityHidden(true)
                    Text("Already added from the list · \(draft.fromList.count)")
                }
                .fontWeight(.semibold)
                .foregroundStyle(Color.herb)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(showsFromList ? Text("Expanded") : Text("Collapsed"))
        } footer: {
            if showsFromList { Text("They are in the pantry since you ticked them, so they aren't added twice.") }
        }
    }

    private var matched: some View {
        Section { ForEach(draft.matched) { row($0) } } header: { Text("Matched · \(draft.matched.count)") } footer: {
            Text("What is ticked here goes to the pantry.")
        }
    }

    private func row(_ line: ReceiptLine) -> some View {
        ReceiptLineRow(line: line, currency: draft.currency, isLocked: isLocked, onOpen: { path.append(.line(line.id)) }, change: change(line)) {
            path.append(.line(line.id))
        }
        .listRowBackground(Color.card)
    }

    private var ending: some View {
        Section {
        } footer: {
            VStack(alignment: .leading, spacing: 10) {
                if !draft.unmatchedTicks.isEmpty, !isLocked {
                    Text("Ticked on the list, but not found here: \(draft.unmatchedTicks.map(\.name).formatted(.list(type: .and))). If one is on the receipt, open its line and say so, or it's in the pantry twice.")
                }
                Label("Merinde never saves card numbers, loyalty numbers or names.", systemImage: "lock.shield")
            }
        }
    }

    // MARK: Actions

    private var action: some View {
        VStack(spacing: 6) {
            if isLocked, !isSending {
                Button { send { _ = await receipts.send(draft.id) } } label: { Text("Send now").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!connectivity.isOnline)
            } else {
                Button { if questions.isEmpty { save() } else { asksToSave = true } } label: {
                    Group { if isSending { ProgressView() } else { Text("Save receipt") } }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSending || !draft.canSave)
            }
            if let hint { Text(hint).font(.footnote).foregroundStyle(Color.inkSecondary).multilineTextAlignment(.center) }
        }
        .modifier(PinnedActions())
    }

    private var hint: String? {
        if isLocked { return connectivity.isOnline ? nil : String(localized: "Needs internet") }
        if !draft.hasHeader { return String(localized: "Fill in what's missing at the top first.") }
        if !draft.canSave { return String(localized: "One of the lines isn't complete yet.") }
        return connectivity.isOnline ? nil : String(localized: "No internet: it waits on this phone and is sent later.")
    }

    private func save() { send { await receipts.save(draft.id) } }

    private func send(_ work: @escaping () async -> Void) {
        guard !isSending else { return }
        isSending = true
        Task {
            await work()
            isSending = false
            // Closed, or another receipt meanwhile.
            guard receipts.shown == draft.id else { return }
            switch receipts.draft(draft.id)?.status {
            case .waiting:
                onClose()
                let message = receipts.isKept
                    ? String(localized: "The receipt waits on this phone and is sent later")
                    : String(localized: "This phone has no room to keep the receipt. Leave Merinde open until it's sent.")
                toasts.show(message, actionTitle: String(localized: "OK")) {}
            // Saved, and the sheet is closing; or somebody has to look.
            case nil, .checking: break
            }
        }
    }

    private func discard() {
        isSending = true
        Task {
            let isGone = await receipts.discard(draft.id)
            isSending = false
            guard receipts.shown == draft.id else { return }
            if !isGone { couldNotDiscard = true }
        }
    }

    private func addLine() {
        let line = ReceiptLine(name: "", paid: max(0, draft.difference ?? 0))
        change { $0.lines.append(line) }
        path.append(.line(line.id))
    }

    private func change(_ change: (inout ReceiptDraft) -> Void) { receipts.change(draft.id, change) }

    private func change(_ line: ReceiptLine) -> ((inout ReceiptLine) -> Void) -> Void {
        { change in receipts.change(draft.id) { $0.change(line.id, change) } }
    }
}

/// One line of a receipt: what it says, what it is and what it cost.
private struct ReceiptLineRow: View {
    let line: ReceiptLine
    let currency: String?
    let isLocked: Bool
    let onOpen: () -> Void
    let change: ((inout ReceiptLine) -> Void) -> Void
    /// The page with everything about it.
    let onDetails: () -> Void

    private var hasToggle: Bool { line.kind == .item && line.tickedID == nil && !line.needsCheck }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            if hasToggle { toggle }
            VStack(alignment: .leading, spacing: 8) {
                Button(action: onOpen) { summary.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spoken)
                    .accessibilityHint(line.needsCheck ? "Picks the right product" : "Corrects this line")
                    .accessibilityAddTraits(.isButton)
                if !isLocked {
                    if line.needsCheck { answers } else if line.asksForPack { packs }
                }
            }
            .padding(.vertical, 4)
        }
        .disabled(isLocked)
    }

    private var toggle: some View {
        Button { change { $0.goesToPantry.toggle() } } label: {
            Image(systemName: line.goesToPantry ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(line.goesToPantry ? Color.accentColor : Color.inkSecondary)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add \(line.name) to the pantry")
        .accessibilityAddTraits(line.goesToPantry ? .isSelected : [])
    }

    private var summary: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) { texts.lineLimit(2) }
                Spacer(minLength: 0)
                price
            }
            // Two lines are enough only where the name doesn't need more.
            VStack(alignment: .leading, spacing: 4) {
                texts
                price
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var price: some View {
        if let paid = line.paid { ReceiptPrice(kind: line.kind, paid: paid, discount: line.discount ?? 0) }
    }

    @ViewBuilder
    private var texts: some View {
        if !line.rawText.isEmpty { Text(line.rawText).font(.caption.monospaced()).foregroundStyle(Color.inkSecondary) }
        Text([title, line.amountText].compactMap(\.self).joined(separator: " · ")).font(.headline).foregroundStyle(Color.ink)
        if line.kind == .item, !line.goesToPantry { Text("Spending only").font(.footnote).foregroundStyle(Color.inkSecondary) }
        if let discount = line.discount, discount > 0 { DiscountTag(label: line.discountLabel, discount: discount) }
        if !line.hasAmounts { Text(Self.noAmount).font(.footnote.weight(.semibold)).foregroundStyle(Color.beet) }
        if line.isProductGone { Text("This product isn't there any more. Choose another.").font(.footnote.weight(.semibold)).foregroundStyle(Color.beet) }
        if !line.hiddenAllergens.isEmpty { ReceiptAllergenNote(allergens: line.hiddenAllergens) }
    }

    /// "Garlic?" while nobody is sure.
    private var title: String {
        guard !line.name.isEmpty else { return String(localized: "No name yet") }
        return line.needsCheck && line.isUncertain ? String(localized: "\(line.name)?") : line.name
    }

    private static var noAmount: String { String(localized: "An amount is missing") }

    private var spoken: String {
        let discount = line.discount ?? 0
        return [
            title, line.spokenAmount, line.paid.map { ReceiptPrice.spoken(line.kind, paid: $0, discount: discount, currency: currency) },
            discount > 0 ? DiscountTag.text(line.discountLabel, discount) : nil,
            line.hasAmounts ? nil : Self.noAmount,
            line.hiddenAllergens.isEmpty ? nil : ReceiptText.says(line.hiddenAllergens),
            line.isProductGone ? String(localized: "This product isn't there any more. Choose another.") : nil,
            line.kind == .item && !line.goesToPantry ? String(localized: "Spending only") : nil,
            line.rawText.isEmpty ? nil : String(localized: "The receipt says \(line.rawText)"),
        ].compactMap(\.self).joined(separator: ", ")
    }

    private var answers: some View {
        FlowLayout {
            // VoiceOver says of which line.
            if !line.isProductGone {
                Button("That's right") { change { $0.confirm() } }.accessibilityLabel("\(line.name): that's right")
            }
            Button("Something else", action: onOpen).accessibilityLabel("\(line.name): something else")
            Button("Amounts", action: onDetails).accessibilityLabel("\(line.name): amounts")
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }

    private var packs: some View {
        FlowLayout {
            Text("Pack size?").font(.subheadline).foregroundStyle(Color.inkSecondary)
            ForEach(line.packs.prefix(3), id: \.self) { pack in
                Button(pack.text ?? String(localized: "By the piece")) { change { $0.pack = pack } }
            }
            Button("Other size", action: onDetails)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
    }
}

#if DEBUG
#Preview {
    NavigationStack { ReviewReceiptView(draft: PreviewReceiptService.draft(), path: .constant([])) {} }
        .previewEnvironment()
}
#endif
