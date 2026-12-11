import SwiftUI

/// What's playing, what was played lately, and the PCs.
struct HomeView: View {
    #if os(tvOS)
    private static let hostCardWidth: CGFloat = 560
    private static let hostSpacing: CGFloat = 40
    private static let recentTileWidth: CGFloat = 240
    #else
    private static let recentTileWidth: CGFloat = 120
    private static let hostCardWidth: CGFloat = 340
    private static let hostSpacing: CGFloat = 12
    #endif

    @Environment(HostStore.self) private var hosts
    @Environment(AppRouter.self) private var router
    @AppStorage(StartScreen.storageKey) private var startScreen = StartScreen.defaultValue.rawValue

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
                    // Each PC card already offers Resume for its running game
                    computers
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
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.hostCardWidth), spacing: Self.hostSpacing, alignment: .top)], spacing: Self.hostSpacing) {
                ForEach(hosts.hosts) { host in
                    HostCard(host: host)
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

/// A PC at a glance: its status, what it's running, its recent games, how the last stream went, and the one action that fits.
private struct HostCard: View {
    @Environment(HostStore.self) private var hosts
    @Environment(AppRouter.self) private var router
    let host: HostItem

    #if os(tvOS)
    private static let iconSize: CGFloat = 72
    private static let padding: CGFloat = 28
    private static let thumbCount = 5
    #else
    private static let iconSize: CGFloat = 44
    private static let padding: CGFloat = 16
    private static let thumbCount = 4
    #endif

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var running: GameItem? { hosts.runningGame(on: host.id) }

    /// This PC's games, recently played first, then favorites and the rest.
    private var shelf: [GameItem] {
        let recent = hosts.recentGames.filter { $0.hostID == host.id }
        let others = hosts.gamesByPreference.filter { $0.hostID == host.id && !recent.contains($0) }
        return Array((recent + others).filter { !$0.isRunning }.prefix(Self.thumbCount))
    }

    /// The art behind the card: the running game, or the last one played here.
    private var featured: GameItem? {
        running ?? hosts.recentGames.first { $0.hostID == host.id }
    }

    var body: some View {
        let _ = hosts.lastStreamEnded
        let report = StreamReport.load(hostID: host.id)

        VStack(alignment: .leading, spacing: 14) {
            header
            if host.isPaired && !shelf.isEmpty {
                gameShelf
            }
            if let report {
                LastStreamLine(report: report)
            }
        }
        .padding(Self.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .top) {
                Rectangle().fill(.background.secondary)
                if let featured {
                    BoxArtView(game: featured, cornerRadius: 0)
                        .frame(height: 140)
                        .blur(radius: 40)
                        .opacity(host.status == .online ? 0.5 : 0.25)
                        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                        .accessibilityHidden(true)
                }
            }
            .clipShape(.rect(cornerRadius: 20, style: .continuous))
        }
        .overlay {
            if running != nil {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.moonlightAccent.opacity(0.5), lineWidth: 1)
            }
        }
    }

    // MARK: Header

    /// Stacks the action under the name at accessibility text sizes.
    private var layout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 14))
    }

    private var header: some View {
        layout {
            NavigationLink(value: PCRoute(hostID: host.id)) {
                HStack(spacing: 14) {
                    Image(systemName: running != nil ? "play.display" : "desktopcomputer")
                        .font(.title2)
                        .foregroundStyle(host.status == .online && host.isPaired ? Color.moonlightAccent : .secondary)
                        .frame(width: Self.iconSize, height: Self.iconSize)
                        .background(.ultraThinMaterial, in: .rect(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(host.name)
                            .font(.headline)
                            .lineLimit(1)
                        statusLine
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .rowButtonStyle()

            action
        }
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(statusText)
                .lineLimit(2)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private var statusText: String {
        switch host.status {
        case .unknown:
            return String(localized: "Checking…")
        case .offline:
            return host.canWake ? String(localized: "Asleep") : String(localized: "Offline")
        case .online:
            if !host.isPaired { return String(localized: "Ready to Pair") }
            if let running { return String(localized: "Playing \(running.name)") }
            return host.gameCount > 0 ? String(localized: "Online · \(host.gameCount) games") : String(localized: "Online")
        }
    }

    private var statusColor: Color {
        switch host.status {
        case .online: host.isPaired ? (running != nil ? Color.moonlightAccent : .green) : .orange
        case .offline: .secondary
        case .unknown: .secondary.opacity(0.5)
        }
    }

    /// The one thing this PC most likely needs next.
    @ViewBuilder
    private var action: some View {
        if let running {
            Button {
                hosts.play(running)
            } label: {
                Label("Resume", systemImage: "play.fill")
            }
            .prominentButtonStyle()
            .controlSize(.small)
        } else if host.status == .offline && host.canWake {
            Button {
                hosts.wakeAndWait(host.id)
            } label: {
                Label("Wake", systemImage: "power")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else if host.status == .online && !host.isPaired {
            Button("Pair") {
                router.homePath.append(PCRoute(hostID: host.id))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: Games

    /// Slots of equal width, so every card's shelf lines up. The last one says how many more games there are.
    private var gameShelf: some View {
        let more = max(host.gameCount - (running == nil ? 0 : 1) - shelf.count, 0)
        let shown = more > 0 ? Array(shelf.prefix(Self.thumbCount - 1)) : shelf
        let extra = more + (shelf.count - shown.count)
        return HStack(spacing: 8) {
            ForEach(shown) { game in
                Button {
                    hosts.open(game)
                } label: {
                    BoxArtView(game: game, cornerRadius: 8)
                        .aspectRatio(3 / 4, contentMode: .fit)
                        .opacity(host.status == .online ? 1 : 0.6)
                }
                .tileButtonStyle()
                .frame(maxWidth: .infinity)
                .contextMenu { GameMenu(game: game) }
                .accessibilityLabel(game.name)
            }
            if extra > 0 {
                NavigationLink(value: PCRoute(hostID: host.id)) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.quaternary.opacity(0.6))
                        .aspectRatio(3 / 4, contentMode: .fit)
                        .overlay {
                            Text("+\(extra)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                }
                .tileButtonStyle()
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text("All \(host.gameCount) games"))
            }
            ForEach(0..<max(Self.thumbCount - shown.count - (extra > 0 ? 1 : 0), 0), id: \.self) { _ in
                Color.clear
                    .aspectRatio(3 / 4, contentMode: .fit)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

/// How the last stream from a PC went, in one line.
private struct LastStreamLine: View {
    let report: StreamReport

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: report.hadTrouble ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(report.hadTrouble ? .orange : .green)
                .accessibilityHidden(true)
            Text(summary)
                .lineLimit(2)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        let when = report.date.formatted(.relative(presentation: .named))
        if report.hadTrouble {
            let cause = report.cause.flatMap(StreamProblemCause.init) ?? .network
            return "\(report.gameName) · \(cause.summary(for: duration(report.poorDuration))) · \(when)"
        }
        return String(localized: "\(report.gameName) played smoothly · \(when)")
    }

    private func duration(_ interval: TimeInterval) -> String {
        Duration.seconds(max(interval, 1)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
    }
}
