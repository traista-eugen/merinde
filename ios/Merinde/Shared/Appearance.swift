import UIKit

enum Appearance {
    /// Large navigation titles are serif (New York bold) app-wide; inline titles stay SF Pro
    /// ([design system](../../../docs/design/design-system.md#type)).
    static func apply() {
        let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .largeTitle)
        let serif = base.withDesign(.serif)?.withSymbolicTraits(.traitBold) ?? base
        UINavigationBar.appearance().largeTitleTextAttributes = [
            .font: UIFont(descriptor: serif, size: 0),
            .foregroundColor: UIColor.ink,
        ]
    }
}
