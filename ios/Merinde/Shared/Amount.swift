import Foundation

/// Writes quantities the way a cook would: "500 g", "½ tsp", "3".
enum Amount {
    /// Nil when there is no quantity ("to taste").
    static func text(_ quantity: Double?, _ unit: String?) -> String? {
        guard let quantity else { return nil }
        // Metric amounts read as decimals ("1.5 kg"), the rest as fractions ("1½ cloves").
        let isMetric = unit.map(["g", "kg", "ml", "l"].contains) ?? false
        let number = isMetric ? decimal(quantity) : number(quantity)
        guard let unit, unit != "pc" else { return number }
        return "\(number)\(unitName(unit, for: quantity))"
    }

    /// As `text`, with all three decimals of a scale: "0,345 kg".
    static func exact(_ quantity: Double?, _ unit: String?) -> String? {
        guard let quantity, let unit, ["g", "kg", "ml", "l"].contains(unit) else { return text(quantity, unit) }
        return "\(quantity.formatted(.number.precision(.fractionLength(0...3)))) \(unit)"
    }

    /// For VoiceOver, as `exact`.
    static func spokenExact(_ quantity: Double?, _ unit: String?) -> String? {
        guard let quantity else { return nil }
        let measure: Dimension
        switch unit {
        case "g": measure = UnitMass.grams
        case "kg": measure = UnitMass.kilograms
        case "ml": measure = UnitVolume.milliliters
        case "l": measure = UnitVolume.liters
        default: return text(quantity, unit)
        }
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...3))
        if let mass = measure as? UnitMass {
            return Measurement(value: quantity, unit: mass).formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: style))
        }
        guard let volume = measure as? UnitVolume else { return nil }
        return Measurement(value: quantity, unit: volume).formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: style))
    }

    /// For VoiceOver: "500 grams" rather than "500 g".
    static func spoken(_ quantity: Double?, _ unit: String?) -> String? {
        guard let quantity else { return nil }
        switch unit {
        case "g": return Measurement(value: quantity, unit: UnitMass.grams).formatted(.measurement(width: .wide, usage: .asProvided))
        case "kg": return Measurement(value: quantity, unit: UnitMass.kilograms).formatted(.measurement(width: .wide, usage: .asProvided))
        case "ml": return Measurement(value: quantity, unit: UnitVolume.milliliters).formatted(.measurement(width: .wide, usage: .asProvided))
        case "l": return Measurement(value: quantity, unit: UnitVolume.liters).formatted(.measurement(width: .wide, usage: .asProvided))
        default: return text(quantity, unit)
        }
    }

    /// Whole numbers and the fractions cooks use; anything else with up to two decimals.
    static func number(_ value: Double) -> String {
        let whole = value.rounded(.down)
        let fractions: [(Double, String)] = [(0.25, "¼"), (1.0 / 3, "⅓"), (0.5, "½"), (2.0 / 3, "⅔"), (0.75, "¾")]
        if let match = fractions.first(where: { abs(value - whole - $0.0) < 0.01 }), whole < 10 {
            return whole == 0 ? match.1 : "\(Int(whole))\(match.1)"
        }
        return decimal(value)
    }

    /// A number to edit in a text field, without fractions or thousands separators.
    static func editable(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }

    /// Reads a typed number with either decimal mark, whatever the phone's region uses.
    static func parse(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(text), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    /// " tsp", " cloves", " de căței": the unit with its space, in the form that goes with `quantity`.
    /// The catalogue's plurals need the number in the text, so it is taken off again: ours may be "1½".
    private static func unitName(_ unit: String, for quantity: Double) -> String {
        // ½ and 1 take the singular; 1½ takes the plural, as in both languages.
        let count = quantity <= 1 ? 1 : max(2, Int(quantity.rounded()))
        let counted: String
        switch unit {
        case "tsp": counted = String(localized: "\(count) tsp")
        case "tbsp": counted = String(localized: "\(count) tbsp")
        case "cup": counted = String(localized: "\(count) cups")
        case "pinch": counted = String(localized: "\(count) pinches")
        case "bunch": counted = String(localized: "\(count) bunches")
        case "clove": counted = String(localized: "\(count) cloves")
        case "slice": counted = String(localized: "\(count) slices")
        default: return " \(unit)"
        }
        return String(counted.drop(while: \.isNumber))
    }

    static func minutes(_ total: Int) -> String {
        let (hours, minutes) = total.quotientAndRemainder(dividingBy: 60)
        if hours == 0 { return String(localized: "\(minutes) min") }
        if minutes == 0 { return String(localized: "\(hours) h") }
        return String(localized: "\(hours) h \(minutes) min")
    }

    /// For VoiceOver: "1 hour, 20 minutes".
    static func spokenMinutes(_ total: Int) -> String {
        Duration.seconds(total * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
}
