import SwiftUI

/// The five tabs, in tab-bar order ([decision 0007](../../../docs/decisions/0007-navigation.md)).
enum AppTab: String, CaseIterable, Identifiable {
    case plan, recipes, list, pantry, spending

    var id: String { rawValue }

    /// The tab opened on first launch. The app reopens on the last-used tab after that.
    static var launchDefault: AppTab {
        #if DEBUG
        // `-sampleTab list` opens a tab to look at.
        if let tab = UserDefaults.standard.string(forKey: "sampleTab").flatMap(AppTab.init) { return tab }
        #endif
        return .plan
    }

    var title: LocalizedStringKey {
        switch self {
        case .plan: "Plan"
        case .recipes: "Recipes"
        case .list: "List"
        case .pantry: "Pantry"
        case .spending: "Spending"
        }
    }

    var systemImage: String {
        switch self {
        case .plan: "calendar"
        case .recipes: "book.closed"
        case .list: "checklist"
        case .pantry: "refrigerator"
        case .spending: "chart.bar"
        }
    }
}
