import GameController
import notify
import SwiftUI

/// Lets a game controller move around the app on iPhone and iPad, which only Apple TV does on its own.
///
/// The D-pad or left stick moves between games and PCs, A opens, B goes back, X shows a game's options,
/// Y searches the library, and L1 and R1 switch tabs. Input is read by polling, so the stream's own
/// controller handlers are never replaced, and it pauses while a stream is playing.
@MainActor
@Observable
final class ControllerNavigator {
    struct Target {
        var frame: CGRect
        var action: () -> Void
        var secondaryAction: (() -> Void)?
    }

    static let shared = ControllerNavigator()

    /// The item with the focus ring, while a controller is in use.
    private(set) var focusedID: String?
    /// True once a controller has been used, so the ring only shows for controller users.
    private(set) var isActive = false

    @ObservationIgnored private var targets: [String: Target] = [:]
    @ObservationIgnored private weak var router: AppRouter?
    @ObservationIgnored private weak var hosts: HostStore?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var held: Set<Button> = []
    @ObservationIgnored private var repeatAt: Date = .distantFuture
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private enum Button: Hashable {
        case up, down, left, right, a, b, x, y, l1, r1
    }

    private init() {}

    func start(router: AppRouter, hosts: HostStore) {
        #if os(iOS)
        self.router = router
        self.hosts = hosts
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePolling() }
            })
        }
        updatePolling()
        // Debug builds only. The project doesn't define DEBUG for Swift.
        if _isDebugAssertConfiguration() {
            listenForTestPresses()
        }
        #endif
    }

    /// Simulates buttons for testing without a controller:
    /// `xcrun simctl spawn booted notifyutil -p com.moonlight-stream.nav.down` (up, down, left, right, a, b, x, y, l1, r1).
    private func listenForTestPresses() {
        let buttons: [String: Button] = ["up": .up, "down": .down, "left": .left, "right": .right, "a": .a, "b": .b, "x": .x, "y": .y, "l1": .l1, "r1": .r1]
        for (name, button) in buttons {
            var token: Int32 = 0
            notify_register_dispatch("com.moonlight-stream.nav.\(name)", &token, .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handle(button) }
            }
        }
    }

    // MARK: Targets

    func register(_ id: String, frame: CGRect, action: @escaping () -> Void, secondaryAction: (() -> Void)?) {
        targets[id] = Target(frame: frame, action: action, secondaryAction: secondaryAction)
    }

    func unregister(_ id: String) {
        targets[id] = nil
        if focusedID == id {
            focusedID = nil
        }
    }

    // MARK: Polling

    private var hasInput: Bool {
        return !GCController.controllers().filter { $0.extendedGamepad != nil }.isEmpty
    }

    private func updatePolling() {
        if hasInput, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
        } else if !hasInput {
            timer?.invalidate()
            timer = nil
            isActive = false
            focusedID = nil
        }
    }

    private func pressed() -> Set<Button> {
        var buttons: Set<Button> = []
        for controller in GCController.controllers() {
            guard let pad = controller.extendedGamepad else { continue }
            let stick = pad.leftThumbstick
            if pad.dpad.up.isPressed || stick.yAxis.value > 0.6 { buttons.insert(.up) }
            if pad.dpad.down.isPressed || stick.yAxis.value < -0.6 { buttons.insert(.down) }
            if pad.dpad.left.isPressed || stick.xAxis.value < -0.6 { buttons.insert(.left) }
            if pad.dpad.right.isPressed || stick.xAxis.value > 0.6 { buttons.insert(.right) }
            if pad.buttonA.isPressed { buttons.insert(.a) }
            if pad.buttonB.isPressed { buttons.insert(.b) }
            if pad.buttonX.isPressed { buttons.insert(.x) }
            if pad.buttonY.isPressed { buttons.insert(.y) }
            if pad.leftShoulder.isPressed { buttons.insert(.l1) }
            if pad.rightShoulder.isPressed { buttons.insert(.r1) }
        }
        return buttons
    }

    private func poll() {
        // The stream reads the controller itself
        guard hosts?.isStreaming != true, UIApplication.shared.applicationState == .active else {
            held = []
            return
        }

        let now = pressed()
        let newlyPressed = now.subtracting(held)
        let directions: [Button] = [.up, .down, .left, .right]

        for button in newlyPressed {
            handle(button)
            if directions.contains(button) {
                repeatAt = .now.addingTimeInterval(0.4)
            }
        }
        // Holding a direction keeps moving
        if newlyPressed.isEmpty, let direction = directions.first(where: now.contains), Date.now >= repeatAt {
            handle(direction)
            repeatAt = .now.addingTimeInterval(0.12)
        }
        held = now
    }

    private func handle(_ button: Button) {
        let wasActive = isActive
        isActive = true

        switch button {
        case .up, .down, .left, .right:
            // The first press only shows where the focus is
            if !wasActive || focusedID == nil || targets[focusedID!] == nil {
                focusFirst()
            } else {
                move(button)
            }
        case .a:
            if let id = focusedID, let target = targets[id] {
                target.action()
            } else {
                focusFirst()
            }
        case .x:
            if let id = focusedID {
                targets[id]?.secondaryAction?()
            }
        case .b:
            goBack()
        case .y:
            router?.tab = .library
            router?.isSearchRequested = true
        case .l1:
            switchTab(by: -1)
        case .r1:
            switchTab(by: 1)
        }
    }

    // MARK: Moving

    private var visibleTargets: [(id: String, frame: CGRect)] {
        let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds ?? .infinite
        return targets
            .filter { $0.value.frame.intersects(screen.insetBy(dx: -400, dy: -400)) }
            .map { ($0.key, $0.value.frame) }
    }

    private func focusFirst() {
        focusedID = visibleTargets
            .filter { $0.frame.maxY > 0 }
            .min { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }?
            .id
    }

    /// Picks the nearest item in that direction, preferring ones in line with the current one.
    private func move(_ direction: Button) {
        guard let id = focusedID, let from = targets[id]?.frame else { return }
        let origin = CGPoint(x: from.midX, y: from.midY)

        let best = visibleTargets
            .filter { $0.id != id }
            .compactMap { candidate -> (id: String, score: CGFloat)? in
                let to = CGPoint(x: candidate.frame.midX, y: candidate.frame.midY)
                let dx = to.x - origin.x, dy = to.y - origin.y
                let (along, across): (CGFloat, CGFloat) = switch direction {
                case .up: (-dy, abs(dx))
                case .down: (dy, abs(dx))
                case .left: (-dx, abs(dy))
                default: (dx, abs(dy))
                }
                guard along > 4 else { return nil }
                return (candidate.id, along + across * 2)
            }
            .min { $0.score < $1.score }

        if let best {
            focusedID = best.id
            #if os(iOS)
            UISelectionFeedbackGenerator().selectionChanged()
            #endif
        }
    }

    private func goBack() {
        guard let router else { return }
        if let hosts, hosts.optionsGame != nil {
            hosts.optionsGame = nil
        } else if router.isAddingPC {
            router.isAddingPC = false
        } else if router.tab == .home, !router.homePath.isEmpty {
            router.homePath.removeLast()
        } else if router.tab == .library, !router.libraryPath.isEmpty {
            router.libraryPath.removeLast()
        }
        focusedID = nil
    }

    private func switchTab(by offset: Int) {
        guard let router else { return }
        let tabs: [AppTab] = [.home, .library, .settings]
        let index = tabs.firstIndex(of: router.tab) ?? 0
        router.tab = tabs[(index + offset + tabs.count) % tabs.count]
        focusedID = nil
    }
}

private struct ControllerFocusable: ViewModifier {
    let id: String
    let action: () -> Void
    let secondaryAction: (() -> Void)?

    @State private var frame: CGRect = .zero
    private var navigator: ControllerNavigator { .shared }

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                self.frame = frame
                navigator.register(id, frame: frame, action: action, secondaryAction: secondaryAction)
            }
            .onAppear {
                navigator.register(id, frame: frame, action: action, secondaryAction: secondaryAction)
            }
            .onDisappear {
                navigator.unregister(id)
            }
            .overlay {
                if navigator.isActive && navigator.focusedID == id {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.moonlightAccent, lineWidth: 3)
                        .padding(-5)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(navigator.isActive && navigator.focusedID == id ? 1.04 : 1)
            .animation(.snappy(duration: 0.15), value: navigator.focusedID == id)
        #else
        content
        #endif
    }
}

extension View {
    /// Since iOS 26 a controller also arrives as UIKit presses, which would move SwiftUI's own focus
    /// alongside the navigator. Send it only to the Game Controller framework, which the navigator reads.
    func controllerInputGoesToNavigator() -> some View {
        #if os(iOS)
        handlesGameControllerEvents(matching: .gamepad)
        #else
        self
        #endif
    }

    /// Makes this reachable with a controller's D-pad on iPhone and iPad. Apple TV has its own focus.
    func controllerFocusable(id: String, action: @escaping () -> Void, secondaryAction: (() -> Void)? = nil) -> some View {
        modifier(ControllerFocusable(id: id, action: action, secondaryAction: secondaryAction))
    }

    /// Scrolls to keep the controller's focus on screen.
    func scrollsToControllerFocus(_ proxy: ScrollViewProxy) -> some View {
        #if os(iOS)
        onChange(of: ControllerNavigator.shared.focusedID) { _, id in
            guard let id else { return }
            withAnimation(.snappy) { proxy.scrollTo(id) }
        }
        #else
        self
        #endif
    }
}
