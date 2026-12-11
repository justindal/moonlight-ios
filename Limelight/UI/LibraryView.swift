import SwiftUI
import TipKit

/// Every game on every paired PC, with search, a PC filter and sorting.
struct LibraryView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case recent, name
        var id: String { rawValue }
    }

    @Environment(HostStore.self) private var hosts
    @Environment(AppRouter.self) private var router
    @AppStorage("librarySort") private var sort = Sort.recent
    @AppStorage("libraryShowsHidden") private var showsHidden = false
    @State private var hostFilter: String?
    @State private var query = ""

    #if os(tvOS)
    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 48, alignment: .top)]
    #else
    @ScaledMetric private var tileWidth: CGFloat = 104
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: tileWidth, maximum: max(170, tileWidth * 1.6)), spacing: 16, alignment: .top)]
    }
    #endif

    var body: some View {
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
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(visibleGames) { game in
                        Button {
                            hosts.play(game)
                        } label: {
                            GameTile(game: game, showsHost: hostFilter == nil && hosts.hosts.count > 1)
                        }
                        .tileButtonStyle()
                        .contextMenu { GameMenu(game: game) }
                    }
                }
                .padding()
            }
        }
        .tabRootTitle("Library")
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Games and PCs")
        #else
        .searchable(text: $query, prompt: "Games and PCs")
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                filterMenu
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
        if sort == .recent {
            // Stable: played games first, newest first, then the rest by name
            result = result.enumerated().sorted { a, b in
                let da = hosts.lastPlayed(a.element), db = hosts.lastPlayed(b.element)
                switch (da, db) {
                case let (x?, y?): return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                default: return a.offset < b.offset
                }
            }.map(\.element)
        }
        return result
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
                Text("Recently Played").tag(Sort.recent)
                Text("Name").tag(Sort.name)
            }

            Toggle("Show Hidden Games", isOn: $showsHidden)
        } label: {
            Label("Filter", systemImage: hostFilter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
    }
}
