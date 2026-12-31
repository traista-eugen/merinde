import Foundation

/// What can change about a pantry item: how much there is and when it goes bad.
struct PantryStock: Codable, Equatable, Sendable {
    var amount: PantryAmount
    var expiresOn: Day?
    var isEstimated = false
}

/// A change made by hand. What isn't set stays as it is.
struct PantryEdit: Equatable, Sendable {
    enum Expiry: Equatable, Sendable {
        case on(Day)
        /// No date from the person; the backend estimates one if it knows the kind of food.
        case unknown
    }

    var amount: PantryAmount?
    var expiry: Expiry?

    func merged(with newer: PantryEdit) -> PantryEdit {
        PantryEdit(amount: newer.amount ?? amount, expiry: newer.expiry ?? expiry)
    }

    func applied(to stock: PantryStock) -> PantryStock {
        var stock = stock
        if let amount { stock.amount = amount }
        switch expiry {
        case .on(let day): (stock.expiresOn, stock.isEstimated) = (day, false)
        case .unknown: (stock.expiresOn, stock.isEstimated) = (nil, false)
        case nil: break
        }
        return stock
    }
}

extension PantryAmount {
    /// One tap on the stepper: a step that suits the amount, landing on a round number. Never below zero.
    func stepped(up: Bool) -> PantryAmount {
        guard case .quantity(let value, let unit) = self else { return self }
        // In thousandths, so 0.3 kg is exact.
        let now = (value * 1000).rounded()
        // Going down from 100 g the step is the smaller one: 90, not 50.
        let size = up ? now : now - 1
        let step: Double = switch unit {
        case .pc: 1000
        case .g, .ml: size < 100_000 ? 10_000 : size < 1_000_000 ? 50_000 : 100_000
        case .kg, .l: 100
        }
        let next = up ? (now / step).rounded(.down) * step + step : (now / step).rounded(.up) * step - step
        return .quantity(max(0, next) / 1000, unit)
    }
}
