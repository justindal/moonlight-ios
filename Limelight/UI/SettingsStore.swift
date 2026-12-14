import CoreData
import Observation
import os
import SwiftUI

enum StartScreen: Int, CaseIterable, Identifiable {
    case games = 0, computers = 1

    static let storageKey = "startScreen"
    /// PCs come first until someone picks otherwise.
    static let defaultValue = StartScreen.computers

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .games: String(localized: "Games")
        case .computers: String(localized: "Computers")
        }
    }
}

/// What tapping a game in the app does. Siri, widgets and Spotlight always play right away.
enum TapAction: String, CaseIterable, Identifiable {
    case plays, showsOptions

    static let storageKey = "tapAction"

    static var current: TapAction {
        UserDefaults.standard.string(forKey: storageKey).flatMap(TapAction.init) ?? .plays
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plays: String(localized: "Plays the Game")
        case .showsOptions: String(localized: "Shows Options First")
        }
    }
}

/// App settings and stream profiles, read and written through Core Data on the main queue.
@MainActor
@Observable
final class SettingsStore {
    private let context: NSManagedObjectContext
    private let settings: Settings

    private(set) var profiles: [StreamProfile] = []
    private(set) var hosts: [Host] = []

    /// Bumped on every change so views reading managed object values through the store refresh.
    private var revision = 0

    init() {
        // The settings row and its first profile are only saved once the unique ID exists,
        // so make it first. Then this store finds both instead of inserting its own.
        _ = IdManager.getUniqueId()
        DataManager().ensureStreamProfiles()

        let appDelegate = UIApplication.shared.delegate as! AppDelegate
        context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.parent = appDelegate.managedObjectContext

        let existing = (try? context.fetch(NSFetchRequest<Settings>(entityName: "Settings")))?.first
        settings = existing ?? Settings(context: context)
        reload()
    }

    /// Fetches again, to pick up PCs added since the store was made.
    func refresh() {
        reload()
    }

    private func reload() {
        // Pick up values other contexts saved, such as a stream's own reads and writes
        if !context.hasChanges {
            context.refreshAllObjects()
        }
        let profileRequest = NSFetchRequest<StreamProfile>(entityName: "StreamProfile")
        profileRequest.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
        profiles = (try? context.fetch(profileRequest)) ?? []

        let hostRequest = NSFetchRequest<Host>(entityName: "Host")
        hostRequest.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true, selector: #selector(NSString.localizedStandardCompare(_:)))]
        hosts = (try? context.fetch(hostRequest)) ?? []

        revision += 1
    }

    func save() {
        guard context.hasChanges else { return }
        do {
            try context.save()
            (UIApplication.shared.delegate as? AppDelegate)?.saveContext()
        } catch {
            Logger(subsystem: "com.moonlight-stream.Moonlight", category: "Settings").error("Unable to save settings: \(error)")
        }
    }

    private func update(_ change: () -> Void) {
        change()
        revision += 1
        save()
    }

    // MARK: Input and display

    var absoluteTouchMode: Bool {
        get { _ = revision; return settings.absoluteTouchMode }
        set { update { settings.absoluteTouchMode = newValue } }
    }

    enum TouchMode: Hashable {
        case trackpad, direct, multitouch
    }

    /// Multitouch is direct touch with every finger sent to the PC, so it shares that setting
    var touchMode: TouchMode {
        get {
            _ = revision
            guard settings.absoluteTouchMode else { return .trackpad }
            return UserDefaults.standard.bool(forKey: "multitouchPassthrough") ? .multitouch : .direct
        }
        set {
            update {
                settings.absoluteTouchMode = newValue != .trackpad
                UserDefaults.standard.set(newValue == .multitouch, forKey: "multitouchPassthrough")
            }
        }
    }

    var onScreenControls: OnScreenControlsMode {
        get { _ = revision; return OnScreenControlsMode(rawValue: settings.onscreenControls?.intValue ?? 1) ?? .automatic }
        set { update { settings.onscreenControls = NSNumber(value: newValue.rawValue) } }
    }

    var multiController: Bool {
        get { _ = revision; return settings.multiController }
        set { update { settings.multiController = newValue } }
    }

    var swapABXYButtons: Bool {
        get { _ = revision; return settings.swapABXYButtons }
        set { update { settings.swapABXYButtons = newValue } }
    }

    var btMouseSupport: Bool {
        get { _ = revision; return settings.btMouseSupport }
        set { update { settings.btMouseSupport = newValue } }
    }

    /// Asks the PC for full color resolution. Kept on the device, not in a profile.
    enum VirtualDisplay: Int, CaseIterable, Identifiable {
        case pcDefault = 0, on = 1, off = 2

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .pcDefault: String(localized: "PC Default")
            case .on: String(localized: "On")
            case .off: String(localized: "Off")
            }
        }
    }

    /// Whether Apollo and Vibeshine stream from a virtual display made for this device.
    var virtualDisplay: VirtualDisplay {
        get { _ = revision; return VirtualDisplay(rawValue: UserDefaults.standard.integer(forKey: "virtualDisplay")) ?? .pcDefault }
        set { update { UserDefaults.standard.set(newValue.rawValue, forKey: "virtualDisplay") } }
    }

    static let renderScales = [50, 75, 100, 125, 150, 200]

    /// The resolution Apollo and Vibeshine render at, as a percentage of the stream's
    var renderScale: Int {
        get {
            _ = revision
            let scale = UserDefaults.standard.integer(forKey: "renderScale")
            return scale > 0 ? scale : 100
        }
        set { update { UserDefaults.standard.set(newValue, forKey: "renderScale") } }
    }

    var fullChroma: Bool {
        get { _ = revision; return UserDefaults.standard.bool(forKey: "enableYUV444") }
        set { update { UserDefaults.standard.set(newValue, forKey: "enableYUV444") } }
    }

    /// Decodes with VideoToolbox and draws with Metal instead of the system video layer
    var metalRenderer: Bool {
        get { _ = revision; return UserDefaults.standard.bool(forKey: "metalRenderer") }
        set { update { UserDefaults.standard.set(newValue, forKey: "metalRenderer") } }
    }

    enum Upscaling: CaseIterable, Identifiable {
        /// MetalFX spatial upscaling, iOS only
        case off, metalFX
        /// VideoToolbox's ML super resolution, for low-resolution streams. iOS and tvOS 26.
        case superResolution

        var id: Self { self }

        var title: String {
            switch self {
            case .off: String(localized: "Off")
            case .metalFX: "MetalFX"
            case .superResolution: String(localized: "Super Resolution")
            }
        }

        static var available: [Upscaling] {
            var options: [Upscaling] = [.off]
            #if os(iOS)
            options.append(.metalFX)
            #endif
            if #available(iOS 26.0, tvOS 26.0, *) {
                options.append(.superResolution)
            }
            return options
        }
    }

    /// How the Metal renderer fills a screen bigger than the stream. One upscaler at a time,
    /// stored as the renderer's "superResolution" and "metalUpscaling" keys.
    var upscaling: Upscaling {
        get {
            _ = revision
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: "superResolution") { return .superResolution }
            return defaults.bool(forKey: "metalUpscaling") ? .metalFX : .off
        }
        set {
            update {
                UserDefaults.standard.set(newValue == .superResolution, forKey: "superResolution")
                UserDefaults.standard.set(newValue == .metalFX, forKey: "metalUpscaling")
            }
        }
    }

    /// Keeps the stream in a floating window when leaving the app. On unless turned off.
    var pictureInPicture: Bool {
        get { _ = revision; return !UserDefaults.standard.bool(forKey: "disablePictureInPicture") }
        set { update { UserDefaults.standard.set(!newValue, forKey: "disablePictureInPicture") } }
    }

    /// Shows the video on a connected TV or monitor. On unless turned off.
    var externalDisplay: Bool {
        get { _ = revision; return !UserDefaults.standard.bool(forKey: "disableExternalDisplay") }
        set { update { UserDefaults.standard.set(!newValue, forKey: "disableExternalDisplay") } }
    }

    /// Streams at 60 FPS in Low Power Mode and lowers the bitrate when the device is hot. On unless turned off.
    var powerAdaptation: Bool {
        get { _ = revision; return !UserDefaults.standard.bool(forKey: "disablePowerAdaptation") }
        set { update { UserDefaults.standard.set(!newValue, forKey: "disablePowerAdaptation") } }
    }

    var statsOverlay: Bool {
        get { _ = revision; return settings.statsOverlay }
        set { update { settings.statsOverlay = newValue } }
    }

    // MARK: Profiles

    var defaultProfile: StreamProfile? {
        _ = revision
        return settings.defaultProfile ?? profiles.first
    }

    func isDefault(_ profile: StreamProfile) -> Bool {
        defaultProfile == profile
    }

    func makeDefault(_ profile: StreamProfile) {
        update { settings.defaultProfile = profile }
    }

    /// The profile a Focus filter picked for every PC, while that Focus is on.
    var focusProfile: StreamProfile? {
        _ = revision
        guard let uuid = UserDefaults.standard.string(forKey: "focusProfileUUID") else { return nil }
        return profiles.first { $0.uuid == uuid }
    }

    /// The profile a PC streams with: the Focus's, its own, or the default.
    func effectiveProfile(for host: Host) -> StreamProfile? {
        _ = revision
        return focusProfile ?? host.streamProfile ?? defaultProfile
    }

    /// The profile saved for one game, which it uses instead of its PC's.
    func gameProfile(for gameID: String) -> StreamProfile? {
        _ = revision
        guard let uuid = (UserDefaults.standard.dictionary(forKey: Self.gameProfilesKey) as? [String: String])?[gameID] else { return nil }
        return profiles.first { $0.uuid == uuid }
    }

    func setGameProfile(_ profile: StreamProfile?, for gameID: String) {
        var saved = UserDefaults.standard.dictionary(forKey: Self.gameProfilesKey) as? [String: String] ?? [:]
        saved[gameID] = profile?.uuid
        UserDefaults.standard.set(saved, forKey: Self.gameProfilesKey)
        revision += 1
    }

    /// The profile a game streams with, in the order DataManager picks it.
    func streamingProfile(hostID: String, gameID: String) -> StreamProfile? {
        _ = revision
        if let uuid = UserDefaults.standard.string(forKey: HostStore.launchProfileKey),
           let launch = profiles.first(where: { $0.uuid == uuid }) {
            return launch
        }
        if let focusProfile { return focusProfile }
        if let game = gameProfile(for: gameID) { return game }
        return host(withUUID: hostID)?.streamProfile ?? defaultProfile
    }

    private static let gameProfilesKey = "gameProfiles"

    /// Lowers the bitrate one game streams with, and returns the new bitrate in kbps. Other games
    /// and PCs keep theirs: a game without a profile of its own gets a copy of the one it used.
    /// - Parameter kbps: The bitrate to use, such as one the stream already settled on. About 70% when nil.
    func lowerBitrate(hostID: String, gameID: String, gameName: String, to kbps: Int?) -> Int? {
        refresh()
        guard let current = streamingProfile(hostID: hostID, gameID: gameID) else { return nil }
        let target = kbps.map { Int32($0) } ?? Int32(Double(current.bitrate) * 0.7)
        let lowered = Bitrate.allSteps.last { $0 <= target } ?? Bitrate.steps[0]
        guard lowered < current.bitrate else { return nil }

        if let own = gameProfile(for: gameID) {
            update { own.bitrate = lowered }
        } else {
            let copy = addProfile(copying: current, named: gameName)
            update { copy.bitrate = lowered }
            setGameProfile(copy, for: gameID)
        }
        return Int(lowered)
    }

    /// Sets the bitrate a PC streams with and returns the name of the profile that changed. A PC
    /// on the default profile gets a copy named after it, so other PCs keep theirs.
    func setBitrate(_ kbps: Int, hostID: String, hostName: String) -> String? {
        refresh()
        guard let host = host(withUUID: hostID), let current = host.streamProfile ?? defaultProfile else { return nil }
        if let own = host.streamProfile {
            update { own.bitrate = Int32(kbps) }
            return own.name
        }
        let copy = addProfile(copying: current, named: hostName)
        update {
            copy.bitrate = Int32(kbps)
            host.streamProfile = copy
        }
        return copy.name
    }

    func host(withUUID uuid: String) -> Host? {
        hosts.first { $0.uuid == uuid }
    }

    /// Sets the profile a PC streams with. Nil means the default profile.
    func setProfile(_ profile: StreamProfile?, for host: Host) {
        update { host.streamProfile = profile }
    }

    /// Gives a PC a profile of its own, a copy of the one it streams with now, named after it.
    func addOwnProfile(for host: Host, named name: String) -> StreamProfile {
        let copy = addProfile(copying: host.streamProfile ?? defaultProfile, named: name)
        update { host.streamProfile = copy }
        return copy
    }

    func hosts(using profile: StreamProfile) -> [Host] {
        hosts.filter { effectiveProfile(for: $0) == profile }
    }

    /// Makes a PC stream with this profile, or with the default profile again when it already did.
    func toggle(_ host: Host, for profile: StreamProfile) {
        update {
            if host.streamProfile == profile {
                host.streamProfile = nil
            } else if host.streamProfile == nil && isDefault(profile) {
                // Already uses this profile as the default
                return
            } else {
                host.streamProfile = profile
            }
        }
    }

    /// Adds a profile that starts as a copy of the default one.
    func addProfile() -> StreamProfile {
        addProfile(copying: defaultProfile, named: String(localized: "New Profile"))
    }

    private func addProfile(copying source: StreamProfile?, named name: String) -> StreamProfile {
        let profile = StreamProfile(context: context)
        profile.uuid = UUID().uuidString
        profile.name = uniqueName(name)
        profile.sortOrder = (profiles.map(\.sortOrder).max() ?? 0) + 1

        if let source {
            profile.width = source.width
            profile.height = source.height
            profile.framerate = source.framerate
            profile.bitrate = source.bitrate
            profile.preferredCodec = source.preferredCodec
            profile.enableHdr = source.enableHdr
            profile.audioConfig = source.audioConfig
            profile.playAudioOnPC = source.playAudioOnPC
            profile.optimizeGames = source.optimizeGames
            profile.useFramePacing = source.useFramePacing
        }

        save()
        reload()
        return profile
    }

    var canDeleteProfiles: Bool { profiles.count > 1 }

    func delete(_ profile: StreamProfile) {
        guard canDeleteProfiles else { return }
        let wasDefault = isDefault(profile)
        context.delete(profile)
        profiles.removeAll { $0 == profile }
        if wasDefault {
            settings.defaultProfile = profiles.first
        }
        save()
        reload()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var reordered = profiles
        reordered.move(fromOffsets: source, toOffset: destination)
        for (index, profile) in reordered.enumerated() {
            profile.sortOrder = Int32(index)
        }
        profiles = reordered
        update {}
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(profiles.compactMap(\.name))
        guard names.contains(base) else { return base }
        var number = 2
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }
}
