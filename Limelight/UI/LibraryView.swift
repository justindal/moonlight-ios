import SwiftUI
import TipKit

/// Every game on every paired PC, with search, a PC filter and sorting.
struct LibraryView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case recent, name, mostPlayed, added
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .recent: "Recently Played"
            case .name: "Name"
            case .mostPlayed: "Most Played"
            case .added: "Recently Added"
            }
        }
    }

    @Environment(HostStore.self) private var hosts
    @Environment(AppRouter.self) private var router
    @AppStorage("librarySort") private var sort = Sort.recent
    @AppStorage("libraryShowsHidden") private var showsHidden = false
    @AppStorage("libraryGroupsByPC") private var groupsByPC = false
    @State private var hostFilter: String?
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool

    #if os(tvOS)
    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 48, alignment: .top)]
    #else
    @ScaledMetric private var tileWidth: CGFloat = 104
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: tileWidth, maximum: max(170, tileWidth * 1.6)), spacing: 16, alignment: .top)]
    }
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            content
                .scrollsToControllerFocus(proxy)
        }
        .tabRootTitle("Library")
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Games and PCs")
        .searchFocused($isSearchFocused)
        .onChange(of: router.isSearchRequested, initial: true) { _, requested in
            if requested {
                isSearchFocused = true
                router.isSearchRequested = false
            }
        }
        #else
        .searchable(text: $query, prompt: "Games and PCs")
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                filterMenu
            }
        }
    }

    private var content: some View {
        ScrollView {
            if !matchingHosts.isEmpty && !query.isEmpty {
                pcResults
            }

            if visibleGames.isEmpty {
                emptyState
            } else {
                TipView(GameMenuTip())
                    .padding(.horizontal)
                    .padding(.top, 8)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(sections, id: \.title) { section in
                        Section {
                            ForEach(section.games) { game in
                                Button {
                                    hosts.open(game)
                                } label: {
                                    GameTile(game: game, showsHost: section.showsHost)
                                }
                                .tileButtonStyle()
                                .contextMenu { GameMenu(game: game) }
                                .controllerFocusable(id: game.id) {
                                    hosts.open(game)
                                } secondaryAction: {
                                    hosts.optionsGame = game
                                }
                            }
                        } header: {
                            if !section.title.isEmpty {
                                Text(section.title)
                                    .font(.title3.weight(.semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                }
                .padding()
            }
        }
    }

    // MARK: Content

    private var visibleGames: [GameItem] {
        var result = hosts.games.filter { showsHidden || !$0.isHidden }
        if let hostFilter {
            result = result.filter { $0.hostID == hostFilter }
        }
        if !query.isEmpty {
            result = result.filter { $0.name.localizedStandardContains(query) || $0.hostName.localizedStandardContains(query) }
        }
        // Stable: favorites first, then by the chosen order, then by name
        return result.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.isFavorite != y.isFavorite { return x.isFavorite }
            switch sort {
            case .name:
                break
            case .recent:
                switch (hosts.lastPlayed(x), hosts.lastPlayed(y)) {
                case let (dx?, dy?) where dx != dy: return dx > dy
                case (.some, nil): return true
                case (nil, .some): return false
                default: break
                }
            case .mostPlayed:
                let cx = hosts.playCount(x), cy = hosts.playCount(y)
                if cx != cy { return cx > cy }
            case .added:
                let dx = hosts.dateAdded(x), dy = hosts.dateAdded(y)
                if dx != dy { return dx > dy }
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    private struct LibrarySection {
        let title: String
        let games: [GameItem]
        let showsHost: Bool
    }

    /// One untitled section, or a section for each PC.
    private var sections: [LibrarySection] {
        let games = visibleGames
        guard groupsByPC, hostFilter == nil, hosts.hosts.count > 1 else {
            return [LibrarySection(title: "", games: games, showsHost: hostFilter == nil && hosts.hosts.count > 1)]
        }
        return hosts.hosts.compactMap { host in
            let hostGames = games.filter { $0.hostID == host.id }
            return hostGames.isEmpty ? nil : LibrarySection(title: host.name, games: hostGames, showsHost: false)
        }
    }

    private var matchingHosts: [HostItem] {
        hosts.hosts.filter { $0.name.localizedStandardContains(query) }
    }

    private var pcResults: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(matchingHosts) { host in
                NavigationLink(value: PCRoute(hostID: host.id)) {
                    HStack {
                        Label(host.name, systemImage: "desktopcomputer")
                        Spacer()
                        HostStatusLabel(host: host)
                    }
                    .padding(.vertical, 10)
                    .contentShape(.rect)
                }
                .rowButtonStyle()
                Divider()
            }
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private var emptyState: some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if hosts.hosts.isEmpty {
            ContentUnavailableView {
                Label("No Games Yet", systemImage: "square.grid.2x2")
            } description: {
                Text("Add a PC to see its games here.")
            } actions: {
                Button("Add PC") { router.isAddingPC = true }
                    .prominentButtonStyle()
            }
        } else {
            ContentUnavailableView(
                "No Games Yet",
                systemImage: "square.grid.2x2",
                description: Text("Games show up once a PC is online and paired.")
            )
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("PC", selection: $hostFilter) {
                Text("All PCs").tag(String?.none)
                ForEach(hosts.hosts.filter(\.isPaired)) { host in
                    Text(host.name).tag(Optional(host.id))
                }
            }

            Picker("Sort By", selection: $sort) {
                ForEach(Sort.allCases) { option in
                    Text(option.title).tag(option)
                }
            }

            if hosts.hosts.count > 1 {
                Toggle("Group by PC", isOn: $groupsByPC)
            }

            Toggle("Show Hidden Games", isOn: $showsHidden)
        } label: {
            Label("Filter", systemImage: hostFilter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
    }
}
