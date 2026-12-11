import AppIntents
#if os(iOS)
import CoreSpotlight
import UniformTypeIdentifiers
#endif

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
        let games = GameCatalog.games()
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

/// The app's games, read from the saved PCs so this works before the UI has loaded.
enum GameCatalog {
    /// Visible games on paired PCs
    @MainActor
    static func games() -> [GameEntity] {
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

    @MainActor
    static func play(gameID: String) {
        if let hosts = HostStore.current {
            hosts.playWhenReady(gameID: gameID)
        } else {
            // The app is still launching: the root view picks this up when it appears
            HostStore.launchGameID = gameID
        }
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
