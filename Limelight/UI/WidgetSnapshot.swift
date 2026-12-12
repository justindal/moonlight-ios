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

    /// A secret only the app and its widgets share, so a link from a web page or another app
    /// can't start a stream.
    private static var linkKey: String {
        let defaults = UserDefaults(suiteName: appGroup) ?? .standard
        if let key = defaults.string(forKey: "linkKey") { return key }
        let key = UUID().uuidString
        defaults.set(key, forKey: "linkKey")
        return key
    }

    /// moonlight://play?game=<host uuid>/<app id>&key=<link key>
    static func playURL(gameID: String) -> URL {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "play"
        components.queryItems = [URLQueryItem(name: "game", value: gameID), URLQueryItem(name: "key", value: linkKey)]
        return components.url!
    }

    /// The game in a link the app's own widgets made, or nil.
    static func gameID(from url: URL) -> String? {
        guard url.scheme == urlScheme, url.host == "play",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.first(where: { $0.name == "key" })?.value == linkKey else { return nil }
        return items.first { $0.name == "game" }?.value
    }
}
