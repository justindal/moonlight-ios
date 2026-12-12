#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import AppIntents

// Shared by the app and the widget extension: the Live Activity shown while a stream is in Picture in Picture.

struct StreamActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// When the stream started, for the elapsed time.
        var startDate: Date
    }

    let gameName: String
    let pcName: String
}

/// The Live Activity's Disconnect button. It runs in the app, which owns the stream.
struct DisconnectStreamIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Disconnect"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        StreamActivityControl.disconnect()
        return .result()
    }
}
#endif
