import Foundation

/// The games the app saved to the app group, since the extension can't open the app's database.
enum GameCatalog {
    static func games() -> [GameEntity] {
        (WidgetSnapshot.load()?.catalog ?? []).map { game in
            GameEntity(id: game.id, name: game.name, pcName: game.pcName)
        }
    }

    /// PlayGameIntent opens the app and runs there, so the extension never plays anything itself
    static func play(gameID: String) {}
}

/// The stream lives in the app, which runs DisconnectStreamIntent, so there's nothing to do here
enum StreamActivityControl {
    static func disconnect() {}
}
