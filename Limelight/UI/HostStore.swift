import Observation
import SwiftUI
import UIKit
import os
#if os(iOS)
import WidgetKit
#else
import TVServices
#endif

/// A PC as the views see it: a snapshot of a TemporaryHost.
struct HostItem: Identifiable, Hashable {
    enum Status { case unknown, offline, online }

    let id: String
    let name: String
    let status: Status
    let isPaired: Bool
    let runningAppID: String?
    let localAddress: String?
    let externalAddress: String?
    let ipv6Address: String?
    let activeAddress: String?
    let mac: String?
    let httpsPort: UInt16
    let isNvidia: Bool
    let codecSupport: Int32
    let gameCount: Int

    var canWake: Bool { mac != nil && mac != "00:00:00:00:00:00" }
}

/// A game on a PC.
struct GameItem: Identifiable, Hashable {
    let id: String
    let appID: String
    let hostID: String
    let hostName: String
    let name: String
    let isHidden: Bool
    let isRunning: Bool
    let isFavorite: Bool
}

/// A PC being woken, and the game to play once it's up.
struct WakeProgress: Equatable {
    let hostID: String
    let hostName: String
    let game: GameItem?
    let profileUUID: String?
    let started: Date
}

/// The state of a pairing attempt, shown by the pairing sheet.
struct PairingSession: Identifiable, Equatable {
    enum Phase: Equatable {
        case connecting
        case waitingForPIN(String)
        case paired
        case failed(String)
    }

    var id: String { hostID }
    let hostID: String
    let hostName: String
    var phase: Phase
}

/// PCs and their games. Wraps discovery, pairing, app lists and box art from the Objective-C core.
@MainActor
@Observable
final class HostStore: NSObject {
    private(set) var hosts: [HostItem] = []
    private(set) var games: [GameItem] = []
    private(set) var isDiscovering = false
    var pairing: PairingSession?
    /// A problem to show the user, such as a failed app list request.
    var alert: AlertMessage?
    /// A message shown briefly at the top, such as why a stream ended.
    var banner: AlertMessage?
    /// The name of the stream profile a PC uses, for the stream menu.
    @ObservationIgnored var profileName: ((GameItem) -> String?)?
    /// Lowers the bitrate a game streams with, for next time. Returns the new bitrate in kbps.
    /// Lowers one game's bitrate for next time, to the kbps given or about 70%, and returns the new one.
    @ObservationIgnored var lowerBitrate: ((GameItem, Int?) -> Int?)?
    /// Bumped when a stream ends, so its PC's page shows how it went.
    private(set) var lastStreamEnded = Date.distantPast
    /// A game whose options sheet is showing.
    var optionsGame: GameItem?
    /// A PC that's being woken, shown as a card until it's online.
    private(set) var waking: WakeProgress?
    @ObservationIgnored private var wakeTask: Task<Void, Never>?

    /// Set while a stream starts with a profile picked for that launch only.
    static let launchProfileKey = "launchProfileUUID"

    /// Bumped for a game when its box art arrives.
    private(set) var artRevision: [String: Int] = [:]
    @ObservationIgnored private var recents: [String: Date] = [:]
    @ObservationIgnored private var favorites: Set<String> = []
    @ObservationIgnored private var playCounts: [String: Int] = [:]
    @ObservationIgnored private var firstSeen: [String: Date] = [:]

    @ObservationIgnored private var temporaryHosts: [String: TemporaryHost] = [:]
    @ObservationIgnored private var discovery: DiscoveryManager!
    @ObservationIgnored private var assets: AppAssetManager!
    @ObservationIgnored private let operations = OperationQueue()
    @ObservationIgnored private var clientCert: Data?
    @ObservationIgnored private var fetchedAppLists: Set<String> = []
    @ObservationIgnored private(set) var isStreaming = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    private static let recentsKey = "recentGames"
    private static let favoritesKey = "favoriteGames"
    private static let playCountsKey = "gamePlayCounts"
    private static let firstSeenKey = "gameFirstSeen"
    private let log = Logger(subsystem: "com.moonlight-stream.Moonlight", category: "Hosts")

    override init() {
        super.init()
        StreamSession.endLeftoverActivities()

        CryptoManager.generateKeyPairUsingSSL()
        _ = IdManager.getUniqueId()
        clientCert = CryptoManager.readCertFromFile()

        if let saved = UserDefaults.standard.dictionary(forKey: Self.recentsKey) as? [String: Date] {
            recents = saved
        }
        favorites = Set(UserDefaults.standard.stringArray(forKey: Self.favoritesKey) ?? [])
        playCounts = UserDefaults.standard.dictionary(forKey: Self.playCountsKey) as? [String: Int] ?? [:]
        firstSeen = UserDefaults.standard.dictionary(forKey: Self.firstSeenKey) as? [String: Date] ?? [:]

        let saved = (DataManager().getHosts() as? [TemporaryHost]) ?? []
        for host in saved {
            host.activeAddress = host.activeAddress ?? host.localAddress ?? host.externalAddress ?? host.address ?? host.ipv6Address
            temporaryHosts[host.uuid] = host
        }

        assets = AppAssetManager(callback: self)
        discovery = DiscoveryManager(hosts: saved, andCallback: self)
        publish()
        loadSamplesIfAsked()
    }

    // MARK: Sample data

    @ObservationIgnored private var showsSamples = false

    /// Debug builds launched with `-MoonlightSampleData YES` show made-up PCs and games, for checking layouts without a paired PC.
    private func loadSamplesIfAsked() {
        guard _isDebugAssertConfiguration(), UserDefaults.standard.bool(forKey: "MoonlightSampleData") else { return }
        showsSamples = true
        func host(_ id: String, _ name: String, _ status: HostItem.Status, paired: Bool = true, running: String? = nil, games: Int) -> HostItem {
            HostItem(id: id, name: name, status: status, isPaired: paired, runningAppID: running, localAddress: "192.168.1.20",
                     externalAddress: nil, ipv6Address: nil, activeAddress: "192.168.1.20", mac: "aa:bb:cc:dd:ee:ff",
                     httpsPort: 47984, isNvidia: false, codecSupport: 0, gameCount: games)
        }
        hosts = [
            host("desk", "Desktop", .online, running: "2", games: 9),
            host("den", "Living Room PC", .online, games: 6),
            host("lan", "LAN Box", .offline, games: 3),
            host("new", "Office PC", .online, paired: false, games: 0),
        ]
        let names = ["desk": ["Steam Big Picture", "Elden Ring", "Cyberpunk 2077", "Forza Horizon 5", "Hades II", "Balatro", "Desktop", "Hollow Knight", "Celeste"],
                     "den": ["Rocket League", "It Takes Two", "Overcooked! 2", "Desktop", "Steam Big Picture", "Stardew Valley"],
                     "lan": ["Counter-Strike 2", "Dota 2", "Desktop"]]
        games = names.flatMap { hostID, list in
            list.enumerated().map { index, name in
                GameItem(id: "\(hostID)/\(index + 1)", appID: "\(index + 1)", hostID: hostID, hostName: hosts.first { $0.id == hostID }!.name,
                         name: name, isHidden: false, isRunning: hostID == "desk" && index == 1, isFavorite: false)
            }
        }
        StreamReport(date: .now.addingTimeInterval(-7200), gameName: "Cyberpunk 2077", duration: 5400, poorDuration: 0, poorCount: 0, cause: nil).save(hostID: "desk")
        StreamReport(date: .now.addingTimeInterval(-3 * 86400), gameName: "Rocket League", duration: 1800, poorDuration: 120, poorCount: 4, cause: 0).save(hostID: "den")
        recents = ["desk/3": .now.addingTimeInterval(-7200), "desk/5": .now.addingTimeInterval(-86400), "den/1": .now.addingTimeInterval(-3 * 86400), "lan/1": .now.addingTimeInterval(-9 * 86400)]
    }

    // MARK: Lifecycle

    /// The store the app's root view made, for Siri and Shortcuts actions.
    static weak var current: HostStore?

    /// A game Siri or Shortcuts asked to play before the store existed.
    static var launchGameID: String?

    /// False during first run until the user has read why Moonlight needs the local network,
    /// since discovery is what makes iOS ask for that permission.
    var isDiscoveryAllowed = true

    func startDiscovery() {
        guard isDiscoveryAllowed, !isStreaming, !isDiscovering else { return }
        discovery.resetDiscoveryState()
        discovery.startDiscovery()
        isDiscovering = true
        fetchedAppLists.removeAll()
        for host in temporaryHosts.values {
            refreshAppListIfNeeded(host)
        }

        // Discovery workers change hosts in place without a callback, so check on them
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                for host in self.temporaryHosts.values {
                    self.refreshAppListIfNeeded(host)
                }
                self.publish()
            }
        }
    }

    func stopDiscovery() {
        // Box art may have arrived since the games were listed
        updateWidgets()
        pollTask?.cancel()
        pollTask = nil
        discovery.stopDiscovery()
        assets.stopRetrieving()
        isDiscovering = false
    }

    // MARK: Lookups

    func host(_ id: String) -> HostItem? {
        hosts.first { $0.id == id }
    }

    func games(on hostID: String) -> [GameItem] {
        games.filter { $0.hostID == hostID }
    }

    func runningGame(on hostID: String) -> GameItem? {
        games.first { $0.hostID == hostID && $0.isRunning }
    }

    var runningGames: [GameItem] {
        games.filter(\.isRunning)
    }

    func lastPlayed(_ game: GameItem) -> Date? {
        recents[game.id]
    }

    func playCount(_ game: GameItem) -> Int {
        playCounts[game.id, default: 0]
    }

    /// When Moonlight first saw the game on its PC.
    func dateAdded(_ game: GameItem) -> Date {
        firstSeen[game.id] ?? .distantPast
    }

    var favoriteGames: [GameItem] {
        games.filter { $0.isFavorite && !$0.isHidden }
    }

    /// Favorites, then recently played, then the rest by name: the order for the widget, Spotlight and the Play control.
    var gamesByPreference: [GameItem] {
        games.filter { !$0.isHidden }.enumerated().sorted { a, b in
            if a.element.isFavorite != b.element.isFavorite { return a.element.isFavorite }
            switch (recents[a.element.id], recents[b.element.id]) {
            case let (x?, y?): return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    var recentGames: [GameItem] {
        games
            .filter { recents[$0.id] != nil && !$0.isHidden }
            .sorted { recents[$0.id]! > recents[$1.id]! }
    }

    func boxArtURL(for game: GameItem) -> URL? {
        guard let app = temporaryApp(game) else { return nil }
        return URL(fileURLWithPath: AppAssetManager.boxArtPath(for: app))
    }

    private func temporaryApp(_ game: GameItem) -> TemporaryApp? {
        let apps = temporaryHosts[game.hostID]?.appList as? Set<TemporaryApp>
        return apps?.first { $0.id == game.appID }
    }

    // MARK: Publishing snapshots

    private func publish() {
        if showsSamples { return }
        let sorted = temporaryHosts.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let newHosts = sorted.map { host in
            let status: HostItem.Status = switch host.state {
            case .online: .online
            case .offline: .offline
            default: .unknown
            }
            return HostItem(
                id: host.uuid,
                name: host.name,
                status: status,
                isPaired: host.pairState == .paired,
                runningAppID: host.currentGame.flatMap { $0 == "0" ? nil : $0 },
                localAddress: host.localAddress,
                externalAddress: host.externalAddress,
                ipv6Address: host.ipv6Address,
                activeAddress: host.activeAddress,
                mac: host.mac,
                httpsPort: host.httpsPort,
                isNvidia: host.isNvidiaServerSoftware,
                codecSupport: host.serverCodecModeSupport,
                gameCount: host.appList.count
            )
        }

        let newGames = sorted.flatMap { host -> [GameItem] in
            let apps = (host.appList as? Set<TemporaryApp>) ?? []
            let running = host.state == .online ? host.currentGame : nil
            return apps.compactMap { app in
                guard let appID = app.id else { return nil }
                return GameItem(
                    id: "\(host.uuid)/\(appID)",
                    appID: appID,
                    hostID: host.uuid,
                    hostName: host.name,
                    name: app.name ?? "",
                    isHidden: app.hidden,
                    isRunning: running == appID,
                    isFavorite: favorites.contains("\(host.uuid)/\(appID)")
                )
            }
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        // Assign only on change, so polling doesn't redraw every view
        if newHosts != hosts { hosts = newHosts }
        if newGames != games {
            games = newGames
            let unseen = newGames.filter { firstSeen[$0.id] == nil }
            if !unseen.isEmpty {
                for game in unseen { firstSeen[game.id] = .now }
                UserDefaults.standard.set(firstSeen, forKey: Self.firstSeenKey)
            }
            updateShortcuts()
            MoonlightShortcuts.updateAppShortcutParameters()
            updateWidgets()
            #if os(iOS)
            GameEntity.updateSpotlight()
            #endif
        }
        playPendingGame()
    }

    // MARK: Widgets

    @ObservationIgnored private var artRefreshTask: Task<Void, Never>?

    /// New box art: drops the widget's old copy, then refreshes the widgets and Spotlight once the burst of downloads settles.
    private func artArrived(for gameID: String) {
        if let container = WidgetSnapshot.containerURL {
            let file = "art-\(gameID.replacingOccurrences(of: "/", with: "-")).jpg"
            try? FileManager.default.removeItem(at: container.appendingPathComponent(file))
        }
        artRefreshTask?.cancel()
        artRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            updateWidgets(force: true)
            #if os(iOS)
            GameEntity.updateSpotlight()
            #endif
        }
    }

    /// Writes the most recent games, or the first few when none were played, for the widget
    /// on iOS and the Top Shelf on Apple TV.
    func updateWidgets(force: Bool = false) {
        guard let container = WidgetSnapshot.containerURL else { return }
        let visible = gamesByPreference
        #if os(iOS)
        let picked = Array(visible.prefix(4))
        let artSize = CGSize(width: 300, height: 400)
        #else
        let picked = Array(visible.prefix(10))
        let artSize = CGSize(width: 404, height: 608)
        #endif

        let snapshot = WidgetSnapshot(games: picked.map { game in
            let file = "art-\(game.id.replacingOccurrences(of: "/", with: "-")).jpg"
            let target = container.appendingPathComponent(file)
            var hasArt = FileManager.default.fileExists(atPath: target.path)
            if !hasArt, let source = boxArtURL(for: game), let image = UIImage(contentsOfFile: source.path),
               let data = image.preparingThumbnail(of: artSize)?.jpegData(compressionQuality: 0.8) {
                hasArt = (try? data.write(to: target, options: .atomic)) != nil
            }
            return WidgetSnapshot.Game(id: game.id, name: game.name, pcName: game.hostName, artFile: hasArt ? file : nil)
        }, catalog: visible
            .filter { host($0.hostID)?.isPaired == true }
            .map { WidgetSnapshot.Game(id: $0.id, name: $0.name, pcName: $0.hostName, artFile: nil) })
        let saved = WidgetSnapshot.load()
        guard force || snapshot.games != saved?.games || snapshot.catalog != saved?.catalog else { return }
        snapshot.save()
        #if os(iOS)
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
        #else
        TVTopShelfContentProvider.topShelfContentDidChange()
        #endif
    }

    /// Plays the game in a moonlight://play link from the widget or the Top Shelf.
    @discardableResult @objc static func handleOpenURL(_ url: URL) -> Bool {
        guard let gameID = WidgetSnapshot.gameID(from: url) else { return false }
        if let current {
            current.playWhenReady(gameID: gameID)
        } else {
            launchGameID = gameID
        }
        return true
    }

    // MARK: Siri and Shortcuts

    /// A game that Siri or Shortcuts asked to play, waiting for its PC to come online.
    private var pendingGame: (id: String, deadline: Date)?

    /// Plays a game once its PC is online, giving up after 30 seconds.
    func playWhenReady(gameID: String) {
        pendingGame = (gameID, .now.addingTimeInterval(30))
        playPendingGame()
    }

    private func playPendingGame() {
        guard let pending = pendingGame, !isStreaming else { return }
        guard pending.deadline > .now else {
            pendingGame = nil
            banner = AlertMessage(title: String(localized: "Couldn't Start the Game"), message: String(localized: "The PC didn't come online in time."))
            return
        }
        guard let game = games.first(where: { $0.id == pending.id }),
              UIApplication.shared.applicationState == .active else { return }
        if let host = host(game.hostID), host.status == .offline, host.canWake {
            pendingGame = nil
            wakeAndWait(game.hostID, thenPlay: game)
            return
        }
        guard host(game.hostID)?.status == .online else { return }
        pendingGame = nil
        play(game)
    }

    private func updateShortcuts() {
        #if os(iOS)
        UIApplication.shared.shortcutItems = temporaryHosts.values
            .filter { $0.appList.count > 0 }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { host in
                UIApplicationShortcutItem(
                    type: "PC",
                    localizedTitle: host.name,
                    localizedSubtitle: nil,
                    icon: UIApplicationShortcutIcon(type: .play),
                    userInfo: ["UUID": host.uuid as NSString]
                )
            }
        #endif
    }

    // MARK: App lists and box art

    private func refreshAppListIfNeeded(_ host: TemporaryHost) {
        guard host.state == .online, host.pairState == .paired, !fetchedAppLists.contains(host.uuid) else { return }
        fetchedAppLists.insert(host.uuid)
        refreshAppList(host)
    }

    private func refreshAppList(_ host: TemporaryHost, reportErrors: Bool = false) {
        let discovery = discovery!
        Task.detached {
            discovery.pauseDiscovery(for: host)
            let response = ConnectionHelper.getAppList(for: host)
            discovery.resumeDiscovery(for: host)

            await MainActor.run {
                guard let response, response.isStatusOk(), let list = response.getAppList() as? Set<TemporaryApp> else {
                    self.fetchedAppLists.remove(host.uuid)
                    if reportErrors {
                        self.alert = AlertMessage(title: String(localized: "Connection Interrupted"), message: response?.statusMessage ?? "")
                    }
                    return
                }
                self.merge(list, into: host)
                self.assets.retrieveAssets(from: host)
                self.publish()
            }
        }
    }

    /// Merges a fresh app list into a host, keeping the local hidden flags.
    private func merge(_ newList: Set<TemporaryApp>, into host: TemporaryHost) {
        let database = DataManager()
        var merged = (host.appList as? Set<TemporaryApp>) ?? []

        for app in newList {
            if let saved = merged.first(where: { $0.id == app.id }) {
                saved.name = app.name
                saved.hdrSupported = app.hdrSupported
            } else {
                app.host = host
                merged.insert(app)
            }
        }

        let newIDs = Set(newList.compactMap(\.id))
        for app in merged where !newIDs.contains(app.id ?? "") {
            merged.remove(app)
            // Remove the record too, or appList would violate its constraint
            database.remove(app)
        }

        host.appList = merged
        database.updateApps(forExisting: host)
    }

    func setFavorite(_ favorite: Bool, for game: GameItem) {
        if favorite {
            favorites.insert(game.id)
        } else {
            favorites.remove(game.id)
        }
        UserDefaults.standard.set(Array(favorites), forKey: Self.favoritesKey)
        publish()
    }

    func setHidden(_ hidden: Bool, for game: GameItem) {
        guard let host = temporaryHosts[game.hostID], let app = temporaryApp(game) else { return }
        app.hidden = hidden
        DataManager().updateApps(forExisting: host)
        publish()
    }

    // MARK: Actions

    func wake(_ hostID: String) {
        guard let host = temporaryHosts[hostID] else { return }
        Task.detached { WakeOnLanManager.wake(host) }
    }

    /// Wakes a PC and waits for it, sending the packet again every 10 seconds, then plays the game if there is one.
    func wakeAndWait(_ hostID: String, thenPlay game: GameItem? = nil, profileUUID: String? = nil) {
        guard let host = host(hostID) else { return }
        waking = WakeProgress(hostID: hostID, hostName: host.name, game: game, profileUUID: profileUUID, started: .now)
        startDiscovery()

        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            var lastSent = Date.distantPast
            while !Task.isCancelled {
                guard let self, let progress = self.waking else { return }
                if self.host(hostID)?.status == .online {
                    self.waking = nil
                    if let game = progress.game {
                        // Wait for the app list, which can lag the PC coming online
                        for _ in 0..<10 where self.temporaryApp(game) == nil {
                            try? await Task.sleep(for: .seconds(1))
                        }
                        if UIApplication.shared.applicationState == .active {
                            self.play(self.games.first { $0.id == game.id } ?? game, profileUUID: progress.profileUUID)
                        }
                    }
                    return
                }
                if Date.now.timeIntervalSince(progress.started) > 90 {
                    self.waking = nil
                    self.banner = AlertMessage(
                        title: String(localized: "\(progress.hostName) Didn't Wake Up"),
                        message: String(localized: "Check that the PC is plugged in and has Wake-on-LAN turned on in its BIOS and network adapter settings.")
                    )
                    return
                }
                if Date.now.timeIntervalSince(lastSent) >= 10 {
                    self.wake(hostID)
                    lastSent = .now
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func cancelWake() {
        wakeTask?.cancel()
        wakeTask = nil
        waking = nil
    }

    func remove(_ hostID: String) {
        guard let host = temporaryHosts[hostID] else { return }
        discovery.removeHost(fromDiscovery: host)
        DataManager().remove(host)
        temporaryHosts[hostID] = nil
        publish()
    }

    /// Adds a PC by address. Returns an error message when it can't be reached.
    func addHost(address: String) async -> String? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // DiscoveryManager guards its own state, so it can be used off the main actor
        nonisolated(unsafe) let discovery = discovery!
        let (host, error): (TemporaryHost?, String?) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                discovery.discoverHost(address) { host, error in
                    continuation.resume(returning: (host, error))
                }
            }
        }

        if let host {
            temporaryHosts[host.uuid] = host
            publish()
            return nil
        }

        var message = error ?? String(localized: "Could not connect to the PC.")
        if await Task.detached(operation: { MoonlightNetworkTest.isBlockingHostPorts() }).value {
            message += "\n\n" + String(localized: "This network is blocking Moonlight. Streaming may not work while you're connected to it.")
        }
        return message
    }

    /// Quits the running game. Returns false when the PC refused.
    func quit(on hostID: String) async -> Bool {
        guard let host = temporaryHosts[hostID] else { return false }
        let discovery = discovery!
        let succeeded = await Task.detached { () -> Bool in
            let http = HttpManager(host: host)!
            let quitResponse = HttpResponse()
            discovery.pauseDiscovery(for: host)
            defer { discovery.resumeDiscovery(for: host) }

            http.executeRequestSynchronously(HttpRequest(for: quitResponse, with: http.newQuitAppRequest()))
            guard quitResponse.statusCode == 200 else { return false }

            // Newer GeForce Experience versions report success even when the game keeps running
            let serverInfo = ServerInfoResponse()
            http.executeRequestSynchronously(HttpRequest(for: serverInfo, with: http.newServerInfoRequest(false), fallbackError: 401, fallbackRequest: http.newHttpServerInfoRequest()))
            guard serverInfo.isStatusOk(), !(serverInfo.getStringTag("state")?.hasSuffix("_SERVER_BUSY") ?? false) else { return false }
            serverInfo.populateHost(host)
            return true
        }.value

        if succeeded {
            host.currentGame = "0"
        }
        publish()
        return succeeded
    }

    /// Measures latency, jitter and, where the PC offers it, speed. Nil when the PC can't be reached.
    func measureConnection(_ hostID: String) async -> ConnectionMeasurement? {
        guard let host = temporaryHosts[hostID] else { return nil }
        return await ConnectionTest.run(host: host, discovery: discovery)
    }

    func testNetwork() async -> AlertMessage {
        let (result, ports) = await Task.detached { () -> (NetworkTestResult, String?) in
            var ports: NSString?
            let result = MoonlightNetworkTest.testAllPorts(withBlockedPorts: &ports)
            return (result, ports as String?)
        }.value

        let message: String
        switch result {
        case .passed:
            message = String(localized: "This network doesn't appear to block Moonlight. If you still can't connect, check your PC's firewall.")
        case .inconclusive:
            message = String(localized: "None of Moonlight's test servers could be reached. Check your internet connection or try again later.")
        default:
            message = String(localized: "This network seems to block Moonlight, so streaming may not work on it. Blocked ports:") + "\n" + (ports ?? "")
        }
        return AlertMessage(title: String(localized: "Network Test"), message: message)
    }

    // MARK: Pairing

    func pair(_ hostID: String) {
        guard let host = temporaryHosts[hostID], let clientCert else { return }
        pairing = PairingSession(hostID: hostID, hostName: host.name, phase: .connecting)

        let discovery = discovery!
        let operations = operations
        Task.detached {
            // Wait briefly for the PC's status to be known
            for _ in 0..<10 where host.state == .unknown {
                try? await Task.sleep(for: .seconds(1))
            }
            guard host.state != .offline else {
                await self.failPairing(String(localized: "The PC is offline. Wake it and try again."))
                return
            }

            let http = HttpManager(host: host)!
            let serverInfo = ServerInfoResponse()
            discovery.pauseDiscovery(for: host)
            http.executeRequestSynchronously(HttpRequest(for: serverInfo, with: http.newServerInfoRequest(false), fallbackError: 401, fallbackRequest: http.newHttpServerInfoRequest()))
            discovery.resumeDiscovery(for: host)

            guard serverInfo.isStatusOk() else {
                await self.failPairing(serverInfo.statusMessage ?? String(localized: "Couldn't reach the PC."))
                return
            }
            serverInfo.populateHost(host)
            http.setUseTrueUid(!host.isNvidiaServerSoftware)

            if host.pairState == .paired {
                await self.finishPairing()
            } else {
                // Polling the PC while pairing confuses it
                discovery.stopDiscoveryBlocking()
                operations.addOperation(PairManager(manager: http, clientCert: clientCert, callback: self))
            }
        }
    }

    func cancelPairing() {
        pairing = nil
        discovery.startDiscovery()
    }

    private func failPairing(_ message: String) {
        guard pairing != nil else { return }
        pairing?.phase = .failed(message)
        discovery.startDiscovery()
    }

    private func finishPairing() {
        guard let hostID = pairing?.hostID, let host = temporaryHosts[hostID] else { return }
        host.pairState = .paired
        pairing?.phase = .paired
        fetchedAppLists.insert(host.uuid)
        refreshAppList(host, reportErrors: true)
        publish()
    }

    // MARK: Streaming

    /// What tapping a game does: plays it, or shows its options first.
    func open(_ game: GameItem) {
        if TapAction.current == .showsOptions {
            optionsGame = game
        } else {
            play(game)
        }
    }

    /// Plays a game. A profile given here is used for this launch only.
    func play(_ game: GameItem, profileUUID: String? = nil) {
        if let host = host(game.hostID), host.status == .offline, host.canWake {
            wakeAndWait(game.hostID, thenPlay: game, profileUUID: profileUUID)
            return
        }
        guard let app = temporaryApp(game) else { return }
        if let profileUUID {
            UserDefaults.standard.set(profileUUID, forKey: Self.launchProfileKey)
        }
        defer { UserDefaults.standard.removeObject(forKey: Self.launchProfileKey) }

        recents[game.id] = .now
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
        playCounts[game.id, default: 0] += 1
        UserDefaults.standard.set(playCounts, forKey: Self.playCountsKey)
        updateWidgets()

        guard let presenter = Self.topViewController() else { return }
        let config = StreamConfigurationBuilder.configuration(for: app, screen: presenter.view.window?.windowScene?.screen)

        isStreaming = true
        stopDiscovery()

        let host = self.host(game.hostID)
        let session = StreamSession(
            info: StreamSession.Info(
                gameName: game.name,
                hostName: game.hostName,
                hostID: game.hostID,
                boxArtURL: boxArtURL(for: game),
                profileName: profileName?(game) ?? "",
                resolution: "\(config.width)×\(config.height)",
                frameRate: Int(config.frameRate),
                bitrateKbps: Int(config.bitRate),
                canWake: host?.canWake ?? false
            ),
            showsStats: DataManager().getSettings().statsOverlay
        )
        session.onQuitGame = { [weak self] in
            Task { _ = await self?.quit(on: game.hostID) }
        }
        session.onWake = { [weak self] in
            self?.wake(game.hostID)
        }
        session.onLowerBitrate = { [weak self] kbps in
            self?.lowerBitrate?(game, kbps)
        }
        session.onEndedWithError = { [weak self] title, message in
            self?.banner = AlertMessage(title: title, message: message)
        }

        let stream = StreamConfigurationBuilder.streamViewController(with: config, overlay: session) { [weak self] in
            session.streamEnded()
            guard let self else { return }
            session.report.save(hostID: game.hostID)
            self.lastStreamEnded = .now
            self.isStreaming = false
            self.startDiscovery()
        }
        #if os(iOS)
        let container = MainNavigationController(rootViewController: stream)
        #else
        let container = UINavigationController(rootViewController: stream)
        #endif
        container.isNavigationBarHidden = true
        container.modalPresentationStyle = .fullScreen
        presenter.present(container, animated: true)
        publish()
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

struct AlertMessage: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// MARK: - Callbacks from the Objective-C core

extension HostStore: DiscoveryCallback {
    nonisolated func updateAllHosts(_ hosts: [Any]!) {
        // Handed over to the main actor, nothing else touches them after this
        nonisolated(unsafe) let updated = (hosts as? [TemporaryHost]) ?? []
        DispatchQueue.main.async {
            for host in updated {
                self.temporaryHosts[host.uuid] = host
                self.refreshAppListIfNeeded(host)
            }
            self.publish()
        }
    }
}

extension HostStore: AppAssetCallback {
    nonisolated func receivedAsset(for app: TemporaryApp!) {
        guard let hostID = app.host?.uuid, let appID = app.id else { return }
        let id = "\(hostID)/\(appID)"
        DispatchQueue.main.async {
            self.artRevision[id, default: 0] += 1
            self.artArrived(for: id)
        }
    }
}

extension HostStore: PairCallback {
    nonisolated func startPairing(_ PIN: String!) {
        // Synchronous, so the PIN is showing before any failure can arrive
        DispatchQueue.main.sync {
            self.pairing?.phase = .waitingForPIN(PIN)
        }
    }

    nonisolated func pairSuccessful(_ serverCert: Data!) {
        DispatchQueue.main.async {
            guard let hostID = self.pairing?.hostID, let host = self.temporaryHosts[hostID] else { return }
            host.serverCert = serverCert
            DataManager().update(host)
            self.discovery.startDiscovery()
            self.finishPairing()
        }
    }

    nonisolated func pairFailed(_ message: String!) {
        DispatchQueue.main.async {
            self.failPairing(message)
        }
    }

    nonisolated func alreadyPaired() {
        DispatchQueue.main.async {
            self.discovery.startDiscovery()
            self.finishPairing()
        }
    }
}
