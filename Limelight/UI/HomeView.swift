import SwiftUI

/// What's playing, what was played lately, and the PCs.
struct HomeView: View {
    #if os(tvOS)
    private static let hostCardWidth: CGFloat = 560
    private static let hostSpacing: CGFloat = 40
    private static let recentTileWidth: CGFloat = 240
    #else
    private static let recentTileWidth: CGFloat = 120
    private static let hostCardWidth: CGFloat = 300
    private static let hostSpacing: CGFloat = 12
    #endif

    @Environment(HostStore.self) private var hosts
    @Environment(AppRouter.self) private var router
    @AppStorage(StartScreen.storageKey) private var startScreen = StartScreen.games.rawValue

    var body: some View {
        ScrollViewReader { proxy in
            content
                .scrollsToControllerFocus(proxy)
        }
        .tabRootTitle("Home")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    router.isAddingPC = true
                } label: {
                    Label("Add PC", systemImage: "plus")
                }
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if hosts.hosts.isEmpty {
                    emptyState
                } else if startScreen == StartScreen.computers.rawValue {
                    computers
                    nowPlaying
                    favorites
                    recents
                } else {
                    nowPlaying
                    favorites
                    recents
                    computers
                }
            }
            .padding(.vertical, 16)
        }
        .background(alignment: .top) { backdrop }
    }

    // MARK: Sections

    @ViewBuilder
    private var nowPlaying: some View {
        if let game = hosts.runningGames.first {
            NowPlayingCard(game: game)
                .padding(.horizontal)
        }
    }

    @ViewBuilder
    private var favorites: some View {
        gameRow("Favorites", games: hosts.favoriteGames.filter { !$0.isRunning })
    }

    @ViewBuilder
    private var recents: some View {
        // Favorites already have their own row
        gameRow("Recently Played", games: hosts.recentGames.filter { !$0.isRunning && !$0.isFavorite })
    }

    @ViewBuilder
    private func gameRow(_ title: LocalizedStringKey, games: [GameItem]) -> some View {
        if !games.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(games.prefix(12)) { game in
                            Button {
                                hosts.open(game)
                            } label: {
                                GameTile(game: game)
                                    .frame(width: Self.recentTileWidth)
                            }
                            .tileButtonStyle()
                            .contextMenu { GameMenu(game: game) }
                            .controllerFocusable(id: game.id) {
                                hosts.open(game)
                            } secondaryAction: {
                                hosts.optionsGame = game
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
            }
        }
    }

    private var computers: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Computers")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.hostCardWidth), spacing: Self.hostSpacing)], spacing: Self.hostSpacing) {
                ForEach(hosts.hosts) { host in
                    NavigationLink(value: PCRoute(hostID: host.id)) {
                        HostCard(host: host)
                    }
                    .rowButtonStyle()
                    .controllerFocusable(id: host.id) {
                        router.homePath.append(PCRoute(hostID: host.id))
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No PCs Yet", systemImage: "desktopcomputer")
        } description: {
            Text("Moonlight finds PCs running Sunshine on your network. You can also add one by its address.")
        } actions: {
            Button("Add PC") { router.isAddingPC = true }
                .prominentButtonStyle()
        }
        .padding(.top, 80)
    }

    /// A soft wash of the running game's art behind the top of the screen.
    @ViewBuilder
    private var backdrop: some View {
        if let game = hosts.runningGames.first ?? hosts.recentGames.first {
            BoxArtView(game: game, cornerRadius: 0)
                .frame(height: 360)
                .blur(radius: 60)
                .opacity(0.45)
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct SectionHeader: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .padding(.horizontal)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The running game, big, with Resume and Quit.
private struct NowPlayingCard: View {
    @Environment(HostStore.self) private var hosts
    let game: GameItem
    @State private var isQuitting = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            BoxArtView(game: game)
                .aspectRatio(3 / 4, contentMode: .fit)
                .frame(width: 110)
                .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Now Playing")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(Color.moonlightAccent)
                Text(game.name)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                Text(game.hostName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        hosts.play(game)
                    } label: {
                        Label("Resume", systemImage: "play.fill")
                            .padding(.horizontal, 6)
                    }
                    .prominentButtonStyle()

                    Button(role: .destructive) {
                        Task {
                            isQuitting = true
                            if !(await hosts.quit(on: game.hostID)) {
                                hosts.alert = AlertMessage(
                                    title: String(localized: "Couldn't Quit"),
                                    message: String(localized: "The game was started on another device, or the PC didn't respond. Quit it on the PC.")
                                )
                            }
                            isQuitting = false
                        }
                    } label: {
                        if isQuitting {
                            ProgressView()
                        } else {
                            Text("Quit")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isQuitting)
                }
                .padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A PC with its status and a Wake button when it's asleep.
private struct HostCard: View {
    @Environment(HostStore.self) private var hosts
    let host: HostItem

    #if os(tvOS)
    private static let iconSize: CGFloat = 80
    private static let padding: CGFloat = 24
    #else
    private static let iconSize: CGFloat = 44
    private static let padding: CGFloat = 14
    #endif

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Stacks the Wake button under the name at accessibility text sizes.
    private var layout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 14))
    }

    var body: some View {
        layout {
            Image(systemName: "desktopcomputer")
                .font(.title2)
                .foregroundStyle(host.status == .online ? Color.moonlightAccent : .secondary)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .background(.quaternary, in: .rect(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(host.name)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    HostStatusLabel(host: host)
                    if host.isPaired && host.gameCount > 0 {
                        Text("\(host.gameCount) games")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            if host.status == .offline && host.canWake {
                Button("Wake") { hosts.wakeAndWait(host.id) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                #if os(iOS)
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                #endif
            }
        }
        .padding(Self.padding)
        .background(.background.secondary, in: .rect(cornerRadius: 16, style: .continuous))
        .contentShape(.rect)
    }
}
