import SwiftUI

// Color.moonlightAccent comes from the generated asset symbols for MoonlightAccent in Images.xcassets.

/// The app's few shared measurements. Posters get the tighter corner, panels the softer one.
enum Metrics {
    static let posterRadius: CGFloat = 8
    static let panelRadius: CGFloat = 12
    #if os(tvOS)
    static let shelfPosterWidth: CGFloat = 220
    static let shelfSpacing: CGFloat = 40
    static let sectionSpacing: CGFloat = 64
    #else
    static let shelfPosterWidth: CGFloat = 112
    static let shelfSpacing: CGFloat = 12
    static let sectionSpacing: CGFloat = 36
    #endif
}

extension Color {
    /// The accent as a fill. The light mode accent is darkened to work as text, which looks muddy on a button.
    static let moonlightGold = Color(red: 0.949, green: 0.714, blue: 0.329)
}

extension View {
    /// A filled accent button. Dark text reads better than white on the gold in both appearances.
    func prominentButtonStyle() -> some View {
        buttonStyle(.borderedProminent)
            .tint(.moonlightGold)
            .foregroundStyle(.black)
    }

    /// A quiet text button. tvOS draws no focus on a borderless button, so it gets a bordered one there.
    @ViewBuilder
    func secondaryButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.bordered)
        #else
        buttonStyle(.borderless)
        #endif
    }

    /// The accent for a settings form. tvOS colors toggle labels with the tint, and gold on a focused
    /// white row is hard to read, so forms there keep the system colors.
    @ViewBuilder
    func formTint() -> some View {
        #if os(tvOS)
        tint(.primary)
        #else
        tint(.moonlightAccent)
        #endif
    }
}

extension View {
    /// A small title in the navigation bar on iOS. tvOS has no inline titles.
    @ViewBuilder
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

extension View {
    /// Box art tiles: plain on iOS, the lifted focus effect on tvOS.
    @ViewBuilder
    func tileButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.borderless)
        #else
        buttonStyle(.plain)
        #endif
    }

    /// Rows such as a PC: plain on iOS, a focusable card on tvOS.
    @ViewBuilder
    func rowButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.card)
        #else
        buttonStyle(.plain)
        #endif
    }
}

extension View {
    /// The title of a tab's first screen. The tvOS sidebar already names the tab.
    @ViewBuilder
    func tabRootTitle(_ title: LocalizedStringKey) -> some View {
        #if os(tvOS)
        self
        #else
        navigationTitle(title)
        #endif
    }
}

extension View {
    /// A solid sheet. The default glass lets the game art behind it show through the text.
    @ViewBuilder
    func solidSheetBackground() -> some View {
        #if os(iOS)
        presentationBackground(Color(.systemGroupedBackground))
        #else
        self
        #endif
    }
}
