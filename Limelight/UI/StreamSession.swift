#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif
import Observation
import SwiftUI
import TipKit
import UIKit

/// One stream: its launch stages, errors, stats and the stream menu.
/// StreamFrameViewController reports to it, and its views drive the stream through `actions`.
@MainActor
@Observable
final class StreamSession: NSObject, @preconcurrency StreamOverlay {
    enum Phase: Equatable {
        case launching
        case streaming
        case failed(title: String, message: String)
    }

    enum StatsMode: Int {
        case off, compact, detailed
    }

    /// On-screen controls, using OnScreenControlsLevel's values.
    enum ControlsMode: Int {
        case off = 0, auto = 1, simple = 2, full = 3
    }

    struct Stage: Identifiable, Equatable {
        let id: String
        var isComplete: Bool
    }

    /// What the stream shows, for the launch screen and the menu.
    struct Info {
        let gameName: String
        let hostName: String
        let hostID: String
        let boxArtURL: URL?
        let profileName: String
        let resolution: String
        let frameRate: Int
        let bitrateKbps: Int
        let canWake: Bool
    }

    let info: Info
    private(set) var phase = Phase.launching
    private(set) var stages: [Stage] = []
    /// False until the first frame is on screen.
    private(set) var hasVideo = false
    private(set) var statsText: String?
    private(set) var isConnectionPoor = false
    /// Where the trouble most likely is, while the connection is poor.
    private(set) var problemCause = StreamProblemCause.network
    /// How many times the connection turned poor this stream.
    private(set) var poorCount = 0
    /// The bitrate the next stream will use, once the user lowered it from the banner.
    private(set) var loweredBitrateKbps: Int?
    /// Lowers this game's bitrate for next time, to the kbps given or about 70%, and returns the new one.
    @ObservationIgnored var onLowerBitrate: ((Int?) -> Int?)?
    /// The bitrate in use now, in kbps. Lower than the profile's after the stream adapted to the network.
    private(set) var bitrateKbps: Int
    /// True for a few seconds after the bitrate changed, so the banner can say so.
    private(set) var bitrateJustChanged = false
    @ObservationIgnored private var bitrateNoticeTask: Task<Void, Never>?
    /// The stream dropped and is starting again.
    private(set) var isReconnecting = false
    /// Whether the host lets this device read its clipboard.
    private(set) var canCopyFromPC = false
    /// A short note after copying from the PC.
    private(set) var clipboardNote: String?
    @ObservationIgnored private var clipboardNoteTask: Task<Void, Never>?
    @ObservationIgnored private var poorSince: Date?
    @ObservationIgnored private var poorDuration: TimeInterval = 0
    @ObservationIgnored private var causeCounts: [StreamProblemCause: Int] = [:]
    var statsMode: StatsMode {
        didSet {
            actions?.setStatsVisible(statsMode != .off)
            if statsMode == .off { statsText = nil }
        }
    }

    var isMenuOpen = false {
        didSet {
            if isMenuOpen != oldValue { actions?.setInputPaused(isMenuOpen) }
        }
    }

    /// Crops the video to fill the screen. Remembered for the next stream.
    var fillsScreen = UserDefaults.standard.bool(forKey: "streamFillsScreen") {
        didSet {
            UserDefaults.standard.set(fillsScreen, forKey: "streamFillsScreen")
            actions?.setFillsScreen(fillsScreen)
        }
    }

    /// The gamepad drives the mouse. Off at the start of each stream.
    var controllerMouseMode = false {
        didSet { actions?.setControllerMouseMode(controllerMouseMode) }
    }

    /// How touches reach the PC, for this stream only. Uses SettingsStore.TouchMode's values.
    var touchMode = 0 {
        didSet {
            guard touchMode != oldValue, let actions else { return }
            actions.setTouchMode(touchMode)
            refreshControlsMode()
        }
    }

    /// Nil when on-screen controls aren't available, such as in absolute touch mode.
    var controlsMode: ControlsMode? {
        didSet {
            if let controlsMode, controlsMode != oldValue, controlsMode != .auto {
                actions?.setOnScreenControlsLevel(controlsMode.rawValue)
            }
        }
    }
    /// The handle shows for a few seconds after the stream starts and when the leading edge is touched.
    private(set) var isHandleVisible = false
    @ObservationIgnored private var hideHandleTask: Task<Void, Never>?

    @ObservationIgnored weak var actions: (any StreamOverlayActions)?

    /// Called after the stream is gone, to quit the game on the PC.
    @ObservationIgnored var onQuitGame: (() -> Void)?
    @ObservationIgnored var onWake: (() -> Void)?
    /// Called with a message when a running stream ends with an error.
    @ObservationIgnored var onEndedWithError: ((String, String) -> Void)?

    init(info: Info, showsStats: Bool) {
        self.info = info
        self.bitrateKbps = info.bitrateKbps
        self.statsMode = showsStats ? .compact : .off
        super.init()
    }

    // MARK: StreamOverlay

    var wantsStats: Bool { statsMode != .off }

    func makeViewController() -> UIViewController {
        StreamOverlayController(session: self)
    }

    func stageStarting(_ stage: String) {
        if !stages.contains(where: { $0.id == stage }) {
            stages.append(Stage(id: stage, isComplete: false))
        }
    }

    func stageComplete(_ stage: String) {
        if let index = stages.firstIndex(where: { $0.id == stage }) {
            stages[index].isComplete = true
        }
    }

    func connectionStarted() {
        // Also called after reconnecting
        guard phase != .streaming else { return }
        phase = .streaming
        streamStart = .now
        startActivity()
        if fillsScreen { actions?.setFillsScreen(true) }
        revealHandle()
    }

    func videoContentShown() {
        hasVideo = true
    }

    func launchFailed(withTitle title: String, message: String) {
        phase = .failed(title: title, message: message)
    }

    func connectionEnded(withTitle title: String, message: String) {
        onEndedWithError?(title, message)
    }

    func updateStats(_ text: String?) {
        guard statsMode != .off else { return }
        statsText = text
    }

    func reconnectingChanged(_ reconnecting: Bool) {
        withAnimation { isReconnecting = reconnecting }
        if reconnecting { closeMenu() }
    }

    func bitrateChanged(_ kbps: Int32) {
        withAnimation { bitrateKbps = Int(kbps) }
        withAnimation { bitrateJustChanged = true }
        bitrateNoticeTask?.cancel()
        bitrateNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation { self?.bitrateJustChanged = false }
        }
    }

    func hostClipboardCopied(_ copied: Bool) {
        withAnimation { clipboardNote = copied ? String(localized: "Copied from PC") : String(localized: "The PC's clipboard has no text") }
        clipboardNoteTask?.cancel()
        clipboardNoteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation { self?.clipboardNote = nil }
        }
    }

    func connectionQualityChanged(_ poor: Bool, cause: StreamProblemCause) {
        if poor, !isConnectionPoor {
            poorCount += 1
            poorSince = .now
            causeCounts[cause, default: 0] += 1
        } else if !poor, let poorSince {
            poorDuration += Date.now.timeIntervalSince(poorSince)
            self.poorSince = nil
        }
        if poor { problemCause = cause }
        withAnimation { isConnectionPoor = poor }
    }

    func lowerBitrateNextTime() {
        // Keep what the stream settled on, when it already adapted
        let adapted = bitrateKbps < info.bitrateKbps ? bitrateKbps : nil
        guard let kbps = onLowerBitrate?(adapted) else { return }
        withAnimation { loweredBitrateKbps = kbps }
    }

    /// How the stream went, saved for the PC's page when it ends.
    var report: StreamReport {
        let now = Date.now
        let poor = poorDuration + (poorSince.map { now.timeIntervalSince($0) } ?? 0)
        return StreamReport(
            date: now,
            gameName: info.gameName,
            duration: phase == .streaming ? now.timeIntervalSince(streamStart) : 0,
            poorDuration: poor,
            poorCount: poorCount,
            cause: causeCounts.max { $0.value < $1.value }?.key.rawValue
        )
    }

    private func refreshControlsMode() {
        if let actions, actions.supportsOnScreenControls() {
            // Levels above Full are the automatic ones chosen for a connected controller
            controlsMode = ControlsMode(rawValue: actions.onScreenControlsLevel()) ?? .auto
        } else {
            controlsMode = nil
        }
    }

    func openMenu() {
        guard phase == .streaming, !isReconnecting else { return }
        StreamMenuTip().invalidate(reason: .actionPerformed)
        if let actions {
            touchMode = actions.touchMode()
            canCopyFromPC = actions.canCopyHostClipboard()
        }
        refreshControlsMode()
        withAnimation(.spring(duration: 0.35)) { isMenuOpen = true }
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    // MARK: Menu actions

    func closeMenu() {
        withAnimation(.spring(duration: 0.3)) { isMenuOpen = false }
    }

    func toggleStats() {
        guard phase == .streaming else { return }
        statsMode = statsMode == .off ? .compact : .off
    }

    func revealHandle() {
        guard phase == .streaming else { return }
        if !isHandleVisible {
            withAnimation(.easeOut(duration: 0.2)) { isHandleVisible = true }
        }
        hideHandleTask?.cancel()
        hideHandleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.3)) { self?.isHandleVisible = false }
        }
    }

    // MARK: Live Activity

    @ObservationIgnored private var streamStart = Date.now
    #if os(iOS) && !targetEnvironment(macCatalyst)
    @ObservationIgnored private var activity: Activity<StreamActivityAttributes>?
    #endif

    /// The stream the Live Activity's Disconnect button ends.
    static weak var current: StreamSession?

    /// Shows the game on the Lock Screen and in the Dynamic Island while the app is away, such as in
    /// Picture in Picture. ActivityKit only takes requests from the foreground, so it starts with the stream.
    private func startActivity() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        Self.current = self
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = StreamActivityAttributes(gameName: info.gameName, pcName: info.hostName)
        let state = StreamActivityAttributes.ContentState(startDate: streamStart)
        do {
            activity = try Activity.request(attributes: attributes, content: .init(state: state, staleDate: nil))
        } catch {
            print("Live Activity request failed: \(error)")
        }
        #endif
    }

    /// Ends the Live Activity. Called when the stream goes away.
    func streamEnded() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if let activity {
            self.activity = nil
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        #endif
    }

    /// Ends activities left from a stream the app didn't get to close, such as when it was killed in Picture in Picture.
    static func endLeftoverActivities() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        for activity in Activity<StreamActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        #endif
    }

    func disconnect() {
        isMenuOpen = false
        actions?.disconnectFromStream()
    }

    func quitGame() {
        isMenuOpen = false
        let quit = onQuitGame
        actions?.disconnectFromStream()
        quit?()
    }

    func wakePC() {
        onWake?()
        actions?.disconnectFromStream()
    }

    func showKeyboard() {
        closeMenu()
        actions?.toggleKeyboard()
    }

    func pasteClipboard() {
        closeMenu()
        actions?.pasteClipboard()
    }

    func copyFromPC() {
        closeMenu()
        actions?.copyHostClipboard()
    }

    func send(_ key: SpecialKey) {
        closeMenu()
        actions?.sendKeyCombo(key.keyCodes.map { NSNumber(value: $0) })
    }
}

/// Key combinations the stream menu can send. Codes are Windows virtual keys.
enum SpecialKey: CaseIterable, Identifiable {
    case escape, windows, altTab, ctrlAltDelete, altF4, ctrlShiftEscape

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .escape: "Esc"
        case .windows: "Windows"
        case .altTab: "Alt-Tab"
        case .ctrlAltDelete: "Ctrl-Alt-Delete"
        case .altF4: "Alt-F4"
        case .ctrlShiftEscape: "Task Manager"
        }
    }

    var keyCodes: [Int16] {
        switch self {
        case .escape: [0x1B]
        case .windows: [0x5B]
        case .altTab: [0xA4, 0x09]
        case .ctrlAltDelete: [0xA2, 0xA4, 0x2E]
        case .altF4: [0xA4, 0x73]
        case .ctrlShiftEscape: [0xA2, 0xA0, 0x1B]
        }
    }
}

// MARK: - Hosting

/// Hosts the overlay above the stream. Touches go through to the stream except where the overlay needs them.
final class StreamOverlayController: UIViewController {
    private let session: StreamSession
    private let hosting: UIHostingController<StreamOverlayView>

    init(session: StreamSession) {
        self.session = session
        hosting = UIHostingController(rootView: StreamOverlayView(session: session))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = PassthroughView()
        container.session = session
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        hosting.view.backgroundColor = .clear
        hosting.view.frame = view.bounds
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.didMove(toParent: self)
        (view as? PassthroughView)?.hostingView = hosting.view
    }
}

private final class PassthroughView: UIView {
    weak var session: StreamSession?
    weak var hostingView: UIView?

    /// The leading strip that reveals the handle
    static let edgeWidth: CGFloat = 36
    /// The handle's own hit area, a little larger than it's drawn (see StreamHandle)
    static let handleHitWidth: CGFloat = 6 + 30 + 10
    static let handleHitHeight: CGFloat = 72 + 20

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let session, let hit = super.hitTest(point, with: event) else { return nil }

        // The launch screen, errors and the open menu take every touch
        if session.phase != .streaming || session.isMenuOpen {
            return hit
        }

        let onHandle = point.x < safeAreaInsets.left + Self.handleHitWidth && abs(point.y - bounds.midY) < Self.handleHitHeight / 2
        if session.isHandleVisible && onHandle {
            return hit
        }
        // With on-screen controls, the D-pad sits near this edge, so only the edge swipe opens the menu there
        let controlsShown = session.controlsMode != nil && session.controlsMode != .off
        if point.x < safeAreaInsets.left + Self.edgeWidth && !controlsShown {
            // Show the handle, but let this touch reach the game
            DispatchQueue.main.async { session.revealHandle() }
        }
        return nil
    }
}

#if os(iOS)
/// What the Live Activity's Disconnect button does, in the app.
enum StreamActivityControl {
    @MainActor
    static func disconnect() {
        StreamSession.current?.disconnect()
    }
}
#endif

/// How a PC's last stream went, shown on its page.
struct StreamReport: Codable {
    let date: Date
    let gameName: String
    let duration: TimeInterval
    let poorDuration: TimeInterval
    let poorCount: Int
    /// A StreamProblemCause, when the connection was poor.
    let cause: Int?

    var hadTrouble: Bool { poorCount > 0 && poorDuration >= 5 }

    private static func key(_ hostID: String) -> String { "lastStream.\(hostID)" }

    static func load(hostID: String) -> StreamReport? {
        UserDefaults.standard.data(forKey: key(hostID)).flatMap { try? JSONDecoder().decode(StreamReport.self, from: $0) }
    }

    func save(hostID: String) {
        // Streams that never got going say nothing about the connection
        guard duration >= 10 else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(hostID))
    }
}

extension StreamProblemCause {
    /// What's wrong, said for the person playing.
    var problem: String {
        switch self {
        case .computer: String(localized: "The PC is struggling to keep up")
        case .device: String(localized: "This device is struggling to keep up")
        default: String(localized: "Your network is dropping frames")
        }
    }

    /// How long it lasted, for the PC's page.
    func summary(for duration: String) -> String {
        switch self {
        case .computer: String(localized: "The PC couldn't keep up for \(duration)")
        case .device: String(localized: "This device couldn't keep up for \(duration)")
        default: String(localized: "Network trouble for \(duration)")
        }
    }

    /// What to change to help.
    var advice: String {
        switch self {
        case .computer: String(localized: "Close other apps on the PC, or lower the resolution or frame rate.")
        case .device: String(localized: "Lower the resolution or frame rate, or turn off the Metal renderer.")
        default: String(localized: "Move closer to the router, use 5 GHz Wi-Fi or Ethernet, or lower the bitrate.")
        }
    }
}
