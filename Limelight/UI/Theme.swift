import SwiftUI

extension Color {
    /// Moonlight's warm gold accent, with light, dark and high-contrast variants in the asset catalog.
    static let moonlightAccent = Color("MoonlightAccent")
}

/// A settings row label with its symbol on a small neutral tile.
struct SettingsLabel: View {
    let title: Text
    let systemImage: String

    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = Text(title)
        self.systemImage = systemImage
    }

    init(verbatim title: String, systemImage: String) {
        self.title = Text(verbatim: title)
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            title
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color(white: 0.23), in: .rect(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// A filled accent button. Dark text reads better than white on the gold in both appearances.
    func prominentButtonStyle() -> some View {
        buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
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
