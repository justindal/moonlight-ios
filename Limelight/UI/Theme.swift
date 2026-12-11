import SwiftUI

extension Color {
    /// Moonlight's warm gold accent, with light, dark and high-contrast variants in the asset catalog.
    static let moonlightAccent = Color("MoonlightAccent")
}

/// A settings row label with its symbol on a small neutral tile.
struct SettingsLabel: View {
    let title: Text
    let systemImage: String
    var subtitle: Text?
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var tileSize: CGFloat = 30

    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = Text(title)
        self.systemImage = systemImage
    }

    init(verbatim title: String, systemImage: String, subtitle: Text? = nil) {
        self.title = Text(verbatim: title)
        self.systemImage = systemImage
        self.subtitle = subtitle
    }

    var body: some View {
        Label {
            if let subtitle {
                VStack(alignment: .leading, spacing: 2) {
                    title
                    subtitle
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                title
            }
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: tileSize, height: tileSize)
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
