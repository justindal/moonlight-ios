import Foundation

/// The recent games the home screen widget shows. The app writes it to the shared app group,
/// and the widget reads it, since the widget can't open the app's database.
struct WidgetSnapshot: Codable {
    struct Game: Codable, Identifiable, Hashable {
        let id: String
        let name: String
        let pcName: String
        /// A small copy of the box art, in the app group's container.
        let artFile: String?
    }

    var games: [Game]
    /// Every visible game on a paired PC, to pick from when setting up the Control Center control.
    var catalog: [Game]?

    static let appGroup = "group.com.moonlight-stream.Moonlight"
    static let urlScheme = "moonlight"

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    private static var fileURL: URL? {
        containerURL?.appendingPathComponent("WidgetSnapshot.json")
    }

    static func load() -> WidgetSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    func save() {
        guard let url = Self.fileURL, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func artURL(_ file: String?) -> URL? {
        guard let file else { return nil }
        return containerURL?.appendingPathComponent(file)
    }

    /// moonlight://play?game=<host uuid>/<app id>
    static func playURL(gameID: String) -> URL {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "play"
        components.queryItems = [URLQueryItem(name: "game", value: gameID)]
        return components.url!
    }

    static func gameID(from url: URL) -> String? {
        guard url.scheme == urlScheme, url.host == "play" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "game" }?.value
    }
}
