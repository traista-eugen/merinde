import UIKit

enum Appearance {
    /// Large navigation titles are serif (New York bold) app-wide; inline titles stay SF Pro
    /// ([design system](../../../docs/design/design-system.md#type)).
    static func apply() {
        let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .largeTitle)
        let serif = base.withDesign(.serif)?.withSymbolicTraits(.traitBold) ?? base
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont(descriptor: serif, size: 0),
            .foregroundColor: UIColor.ink,
        ]
        UINavigationBar.appearance().largeTitleTextAttributes = attributes
        // Again on the appearance objects: `toolbarBackground` on a pushed screen makes the bar use those,
        // and the title would lose the font when the person comes back.
        let standard = UINavigationBarAppearance()
        standard.configureWithDefaultBackground()
        standard.largeTitleTextAttributes = attributes
        let atTop = UINavigationBarAppearance()
        atTop.configureWithTransparentBackground()
        atTop.largeTitleTextAttributes = attributes
        UINavigationBar.appearance().standardAppearance = standard
        UINavigationBar.appearance().scrollEdgeAppearance = atTop
    }
}
