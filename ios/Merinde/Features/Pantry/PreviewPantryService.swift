#if DEBUG
import Foundation

/// A made-up pantry for SwiftUI previews and sample mode (`SampleMode`). Reads a list by its commas and
/// numbers. "fail" doesn't read, "nothing" finds no food. Debug builds only.
actor PreviewPantryService: PantryService {
    private var saved: [PantryItem]
    private let delay: Duration

    init(empty: Bool = false, delay: Duration = .seconds(2)) {
        saved = empty ? [] : Self.samples
        self.delay = delay
    }

    func items() async throws -> [PantryItem] { saved }

    func read(_ text: String, household: UUID, today: Day, language: String) async throws -> [DraftItem] {
        try await Task.sleep(for: delay)
        if text.lowercased().contains("fail") { throw AIFailure.interrupted }
        if text.lowercased().contains("nothing") { return [] }
        return text.split(whereSeparator: { $0 == "," || $0.isNewline }).enumerated().map { index, part in
            var words = part.split(separator: " ").map(String.init)
            var amount = PantryAmount.level(.have)
            if let value = words.first.flatMap(Amount.parse) {
                words.removeFirst()
                let unit = words.count > 1 ? PantryUnit(rawValue: words[0].lowercased()) : nil
                if unit != nil { words.removeFirst() }
                amount = .quantity(value, unit ?? .pc)
            }
            let name = words.joined(separator: " ")
            let isSourCream = ["smântână", "smantana", "sour cream"].contains(name.lowercased())
            return DraftItem(
                name: name.prefix(1).uppercased() + name.dropFirst(), amount: amount,
                expiresOn: today.adding(days: [21, 400, 4, 9][index % 4]), isEstimated: true,
                match: isSourCream ? ProductMatch(id: UUID(), name: "\(name.capitalized) 20%", score: 0.7) : nil)
        }
    }

    func add(_ drafts: [DraftItem], household: UUID) async throws -> [PantryItem] {
        try await Task.sleep(for: .milliseconds(500))
        let new = drafts.map {
            PantryItem(id: UUID(), name: $0.title, amount: $0.amount, expiresOn: $0.expiresOn, isEstimated: $0.isEstimated)
        }
        saved += new
        return new
    }

    func undoAdd(_ ids: [PantryItem.ID]) async throws { saved.removeAll { ids.contains($0.id) } }

    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock {
        try await Task.sleep(for: .milliseconds(300))
        guard let index = saved.firstIndex(where: { $0.id == id }) else { throw URLError(.fileDoesNotExist) }
        var stock = change.applied(to: saved[index].stock)
        if change.expiry == .unknown, saved[index].category != nil { (stock.expiresOn, stock.isEstimated) = (Day().adding(days: 6), true) }
        saved[index].stock = stock
        return stock
    }

    func delete(_ id: PantryItem.ID) async throws { saved.removeAll { $0.id == id } }

    static let samples: [PantryItem] = {
        let ro = AppLocale.language == "ro", today = Day()
        func item(_ en: String, _ name: String, _ amount: PantryAmount, _ days: Int?, estimated: Bool = false, category: String? = nil) -> PantryItem {
            PantryItem(
                id: UUID(), name: ro ? name : en, category: category, amount: amount, expiresOn: days.map { today.adding(days: $0) }, isEstimated: estimated)
        }
        return [
            item("Yogurt", "Iaurt", .quantity(1, .pc), -1),
            item("Spinach", "Spanac", .quantity(500, .g), 1, estimated: true, category: "vegetables_fresh"),
            item("Chicken breast", "Piept de pui", .quantity(600, .g), 2, estimated: true),
            item("Milk", "Lapte", .level(.have), 5, estimated: true),
            item("Eggs", "Ouă", .quantity(6, .pc), 21, estimated: true),
            item("Rice", "Orez", .quantity(0.5, .kg), 400, estimated: true),
            item("Salt", "Sare", .level(.have), nil),
            item("Sunflower oil", "Ulei de floarea-soarelui", .level(.low), nil),
            item("Paprika", "Boia", .level(.out), nil),
            item("Butter", "Unt", .quantity(0, .g), 10),
        ]
    }()
}
#endif
