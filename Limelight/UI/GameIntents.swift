import AppIntents

// Shared by the app and the widget extension. Each one supplies its own GameCatalog:
// the app reads its database, and the extension reads the list the app saves to the app group.

/// A game on a paired PC, for Siri, Shortcuts, Spotlight and Control Center.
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

struct GameQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [GameEntity] {
        let wanted = Set(identifiers)
        return GameCatalog.games().filter { wanted.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [GameEntity] {
        GameCatalog.games().filter { $0.name.localizedStandardContains(string) || $0.pcName.localizedStandardContains(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [GameEntity] {
        GameCatalog.games()
    }
}

/// Opens Moonlight and starts a game once its PC is online.
struct PlayGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Game"
    static let description = IntentDescription("Streams a game from one of your PCs.")
    static let openAppWhenRun = true

    @Parameter(title: "Game")
    var game: GameEntity

    init() {}

    init(game: GameEntity) {
        self.game = game
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$game)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        // Runs in the app, which openAppWhenRun brings up first
        GameCatalog.play(gameID: game.id)
        return .result()
    }
}

/// The Control Center control's action: plays its game, or only opens the app before one is picked.
struct PlayControlGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Game from Control Center"
    static let openAppWhenRun = true
    static let isDiscoverable = false

    @Parameter(title: "Game")
    var game: GameEntity?

    init() {}

    init(game: GameEntity?) {
        self.game = game
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let game {
            GameCatalog.play(gameID: game.id)
        }
        return .result()
    }
}
