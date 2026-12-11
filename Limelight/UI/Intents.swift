import AppIntents
#if os(iOS)
import CoreSpotlight
import UniformTypeIdentifiers
#endif

/// A game on a paired PC, for Siri, Shortcuts and Spotlight.
struct GameEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Game"
    static let defaultQuery = GameQuery()

    let id: String
    let name: String
    let pcName: String
    var artURL: URL?

    var hostID: String { String(id.split(separator: "/").first ?? "") }

    var displayRepresentation: DisplayRepresentation {
        if let artURL {
            DisplayRepresentation(title: "\(name)", subtitle: "\(pcName)", image: .init(url: artURL))
        } else {
            DisplayRepresentation(title: "\(name)", subtitle: "\(pcName)")
        }
    }
}

#if os(iOS)
/// Games show up in Spotlight with their box art
extension GameEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.displayName = name
        attributes.contentDescription = String(localized: "Game on \(pcName)")
        attributes.thumbnailURL = artURL
        attributes.keywords = [pcName, "Moonlight"]
        return attributes
    }

    /// Replaces what Spotlight has with the visible games on paired PCs
    @MainActor
    static func updateSpotlight() {
        let games = GameQuery.allGames()
        Task.detached(priority: .utility) {
            let index = CSSearchableIndex.default()
            do {
                try await index.deleteAppEntities(ofType: GameEntity.self)
                try await index.indexAppEntities(games)
            } catch {
                print("Spotlight indexing failed: \(error)")
            }
        }
    }
}

/// Opens a game's PC when it's picked in Spotlight. Playing it stays one tap away.
struct OpenGameIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Game"

    @Parameter(title: "Game")
    var target: GameEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
            appDelegate.pcUuidToLoad = target.hostID
        }
        NotificationCenter.default.post(name: .openPCRequested, object: nil)
        return .result()
    }
}

extension Notification.Name {
    static let openPCRequested = Notification.Name("MoonlightOpenPCRequested")
}
#endif

struct GameQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [GameEntity] {
        let wanted = Set(identifiers)
        return Self.allGames().filter { wanted.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [GameEntity] {
        Self.allGames().filter { $0.name.localizedStandardContains(string) || $0.pcName.localizedStandardContains(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [GameEntity] {
        Self.allGames()
    }

    /// Visible games from the saved PCs, so this works before the app's UI has loaded.
    @MainActor
    static func allGames() -> [GameEntity] {
        let hosts = (DataManager().getHosts() as? [TemporaryHost]) ?? []
        return hosts.flatMap { host -> [GameEntity] in
            let apps = (host.appList as? Set<TemporaryApp>) ?? []
            guard host.pairState == .paired else { return [] }
            return apps.compactMap { app in
                guard let appID = app.id, !app.hidden else { return nil }
                let art = AppAssetManager.boxArtPath(for: app).flatMap { path in
                    FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
                }
                return GameEntity(id: "\(host.uuid)/\(appID)", name: app.name ?? "", pcName: host.name, artURL: art)
            }
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Opens Moonlight and starts a game once its PC is online.
struct PlayGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Game"
    static let description = IntentDescription("Streams a game from one of your PCs.")
    static let openAppWhenRun = true

    @Parameter(title: "Game")
    var game: GameEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$game)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let hosts = HostStore.current {
            hosts.playWhenReady(gameID: game.id)
        } else {
            // The app is still launching: the root view picks this up when it appears
            HostStore.launchGameID = game.id
        }
        return .result()
    }
}

struct MoonlightShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayGameIntent(),
            phrases: [
                "Play \(\.$game) in \(.applicationName)",
                "Stream \(\.$game) with \(.applicationName)",
                "Play a game in \(.applicationName)",
            ],
            shortTitle: "Play Game",
            systemImageName: "gamecontroller"
        )
    }

    static let shortcutTileColor = ShortcutTileColor.orange
}
