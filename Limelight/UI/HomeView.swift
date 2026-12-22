import SwiftUI

/// The PCs with their games, or every PC's latest games first, depending on the Start Screen setting.
struct HomeView: View {
    @Environment(HostStore.self) private var hosts
    @Environment(AppRouter.self) private var router
    @AppStorage(StartScreen.storageKey) private var startScreen = StartScreen.defaultValue.rawValue

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                    if hosts.hosts.isEmpty {
                        NoPCsView()
                    } else if startScreen == StartScreen.computers.rawValue {
                        ComputerShelves()
                    } else {
                        GamesFirst()
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollsToControllerFocus(proxy)
        }
        .tabRootTitle("Home")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add PC", systemImage: "plus") { router.isAddingPC = true }
            }
        }
    }
}

private struct NoPCsView: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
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
}

// MARK: - PCs first

/// A shelf of games for each PC that has any, then the PCs that don't.
private struct ComputerShelves: View {
    @Environment(HostStore.self) private var hosts

    var body: some View {
        let withGames = hosts.hosts.filter { $0.isPaired && $0.gameCount > 0 }
        let others = hosts.hosts.filter { !($0.isPaired && $0.gameCount > 0) }

        ForEach(withGames) { host in
            ComputerShelf(host: host)
        }
        if !others.isEmpty {
            // Needs a heading only when there are shelves above it
            ComputerList(title: withGames.isEmpty ? nil : "Other PCs", hosts: others)
        }
    }
}

/// One PC: its name and status, the running game, and its games with the ones you play first.
private struct ComputerShelf: View {
    @Environment(HostStore.self) private var hosts
    let host: HostItem

    private var games: [GameItem] {
        hosts.gamesByPreference.filter { $0.hostID == host.id && !$0.isRunning }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                ComputerLink(host: host)
                HostAction(host: host)
            }
            .padding(.horizontal)

            if let running = hosts.runningGame(on: host.id) {
                RunningGameRow(game: running)
            }
            GameShelf(games: games, showsHost: false)
        }
    }
}

/// The PC's name and status, leading to its page.
private struct ComputerLink: View {
    @Environment(AppRouter.self) private var router
    let host: HostItem

    var body: some View {
        NavigationLink(value: PCRoute(hostID: host.id)) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(host.name)
                        .font(.title2.weight(.bold))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(host.statusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(tvOS)
            .padding(20)
            #endif
            .contentShape(.rect)
        }
        .rowButtonStyle()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .controllerFocusable(id: host.id) {
            router.homePath.append(PCRoute(hostID: host.id))
        }
    }
}

/// The one thing a PC needs before it can stream, if anything.
private struct HostAction: View {
    @Environment(HostStore.self) private var hosts
    let host: HostItem

    var body: some View {
        if host.status == .offline && host.canWake {
            Button("Wake") { hosts.wakeAndWait(host.id) }
                .buttonStyle(.bordered)
                .accessibilityLabel("Wake \(host.name)")
        } else if host.status == .online && !host.isPaired {
            Button("Pair") { hosts.pair(host.id) }
                .buttonStyle(.bordered)
                .accessibilityLabel("Pair \(host.name)")
        }
    }
}

// MARK: - Games first

/// The running games, favorites and recent games from every PC, then the PCs.
private struct GamesFirst: View {
    @Environment(HostStore.self) private var hosts

    var body: some View {
        let favorites = hosts.favoriteGames.filter { !$0.isRunning }
        // Favorites already have their own shelf
        let recents = hosts.recentGames.filter { !$0.isRunning && !$0.isFavorite }
        let showsHost = hosts.hosts.count > 1

        ForEach(hosts.runningGames) { game in
            RunningGameRow(game: game, showsHost: showsHost)
        }
        if !favorites.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("Favorites")
                GameShelf(games: favorites, showsHost: showsHost)
            }
        }
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("Recently Played")
                GameShelf(games: recents, showsHost: showsHost)
            }
        }
        ComputerList(title: "PCs", hosts: hosts.hosts)
    }
}

// MARK: - Parts

struct SectionHeader: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.title2.weight(.bold))
            .padding(.horizontal)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row of games that scrolls sideways to the edges of the screen.
private struct GameShelf: View {
    let games: [GameItem]
    let showsHost: Bool
    @ScaledMetric private var width = Metrics.shelfPosterWidth

    var body: some View {
        ScrollView(.horizontal) {
            // Not lazy: a lazy stack takes its height from the first tile and shrinks posters with longer names
            HStack(alignment: .top, spacing: Metrics.shelfSpacing) {
                ForEach(games.prefix(20)) { game in
                    GameButton(game: game, showsHost: showsHost)
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }
}

/// PCs as plain rows with their status and the action they need.
private struct ComputerList: View {
    @Environment(AppRouter.self) private var router
    var title: LocalizedStringKey?
    let hosts: [HostItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                SectionHeader(title)
            }
            ForEach(hosts) { host in
                HStack(spacing: 12) {
                    NavigationLink(value: PCRoute(hostID: host.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(host.name)
                                .lineLimit(1)
                            Text(host.statusText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                        #if os(tvOS)
                        .padding(.horizontal, 20)
                        #endif
                        .contentShape(.rect)
                        .accessibilityElement(children: .combine)
                    }
                    .rowButtonStyle()
                    .controllerFocusable(id: host.id) {
                        router.homePath.append(PCRoute(hostID: host.id))
                    }
                    HostAction(host: host)
                }
                .padding(.horizontal)
                if host.id != hosts.last?.id {
                    Divider()
                        .padding(.leading)
                }
            }
        }
    }
}
