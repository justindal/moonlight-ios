import AppIntents
import SwiftUI
import WidgetKit

/// A Control Center control that plays the game picked when adding it.
struct PlayGameControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "PlayGame", intent: PlayGameControlConfiguration.self) { configuration in
            ControlWidgetButton(action: PlayControlGameIntent(game: configuration.game)) {
                Label(configuration.game?.name ?? String(localized: "Moonlight"), systemImage: "gamecontroller.fill")
            }
        }
        .displayName("Play Game")
        .description("Starts a game from one of your PCs.")
        .promptsForUserConfiguration()
    }
}

struct PlayGameControlConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Choose a Game"

    @Parameter(title: "Game")
    var game: GameEntity?
}
