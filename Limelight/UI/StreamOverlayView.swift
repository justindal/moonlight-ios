import SwiftUI
import GameController
import TipKit

/// Everything drawn over the stream: launch progress, errors, the handle, the stream menu and the stats HUD.
struct StreamOverlayView: View {
    let session: StreamSession

    var body: some View {
        ZStack {
            switch session.phase {
            case .launching:
                LaunchView(session: session)
                    .transition(.opacity)
            case .failed(let title, let message):
                LaunchFailedView(session: session, title: title, message: message)
                    .transition(.opacity)
            case .streaming:
                if !session.hasVideo {
                    LaunchView(session: session)
                        .transition(.opacity)
                }
                streamChrome
            }
        }
        .animation(.easeInOut(duration: 0.3), value: session.phase)
        .animation(.easeInOut(duration: 0.4), value: session.hasVideo)
        .preferredColorScheme(.dark)
        .tint(.moonlightAccent)
        .controllerInputGoesToStream()
    }

    @ViewBuilder
    private var streamChrome: some View {
        ZStack(alignment: .top) {
            if session.isMenuOpen {
                // Tapping outside the menu closes it
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture { session.closeMenu() }
                    .transition(.opacity)
            }

            // The handle and menu live on the leading edge, away from the top edge where
            // Notification Center and Control Center pull down
            if session.isMenuOpen {
                StreamMenu(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            } else if session.isHandleVisible {
                StreamHandle(session: session)
                    .padding(.leading, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            StatsHUD(session: session)
                .opacity(session.isMenuOpen ? 0 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(12)
                .allowsHitTesting(false)

            ConnectionProblemBanner(session: session)
                .opacity(session.isMenuOpen ? 0 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(12)

            if let note = session.isReconnecting ? String(localized: "Reconnecting…") : session.clipboardNote {
                HStack(spacing: 8) {
                    if session.isReconnecting {
                        ProgressView().controlSize(.small)
                    }
                    Text(note)
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .streamGlass(cornerRadius: 20)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }
}

// MARK: - Connection problems

/// Says what's making the stream poor, and after it keeps happening on the network, offers a lower bitrate next time.
private struct ConnectionProblemBanner: View {
    let session: StreamSession

    private var adapted: Bool { session.bitrateKbps < session.info.bitrateKbps }

    private var offersLowerBitrate: Bool {
        guard session.onLowerBitrate != nil else { return false }
        // After the stream lowered its own bitrate, offer to keep that one
        return adapted || (session.problemCause == .network && session.poorCount >= 3 && session.info.bitrateKbps > 2000)
    }

    var body: some View {
        if session.isConnectionPoor || session.bitrateJustChanged {
            VStack(alignment: .leading, spacing: 8) {
                if session.isConnectionPoor {
                    Label(session.problemCause.problem, systemImage: icon)
                        .font(.caption.weight(.semibold))
                }
                if session.bitrateJustChanged {
                    Label("Now streaming at \(Bitrate.formatted(Int32(session.bitrateKbps))) Mbps", systemImage: "gauge.with.dots.needle.33percent")
                        .font(.caption.weight(.semibold))
                }
                if let kbps = session.loweredBitrateKbps {
                    Text("Next time, \(session.info.gameName) streams at \(Bitrate.formatted(Int32(kbps))) Mbps.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                } else if offersLowerBitrate {
                    Button(adapted ? "Keep for This Game" : "Lower Bitrate for This Game") {
                        session.lowerBitrateNextTime()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.moonlightAccent)
                    .foregroundStyle(.black)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: 260, alignment: .leading)
            .streamGlass(cornerRadius: 14)
            .foregroundStyle(.white)
            .transition(.opacity)
        }
    }

    private var icon: String {
        switch session.problemCause {
        case .computer: "desktopcomputer.trianglebadge.exclamationmark"
        case .device: "exclamationmark.triangle"
        default: "wifi.exclamationmark"
        }
    }
}

// MARK: - Glass

private extension View {
    /// Liquid Glass on iOS 26, a thin material before it.
    @ViewBuilder
    func streamGlass(cornerRadius: CGFloat) -> some View {
        if #available(iOS 26.0, tvOS 26.0, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius, style: .continuous))
        } else {
            background(.ultraThinMaterial, in: .rect(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

// MARK: - Launch

/// The game that's starting, and the step it's on.
private struct LaunchView: View {
    let session: StreamSession

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            HStack(spacing: 32) {
                BoxArtImage(url: session.info.boxArtURL, name: session.info.gameName)
                    .frame(width: 150, height: 200)

                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.info.gameName)
                            .font(.title.weight(.bold))
                            .lineLimit(2)
                        Text(session.info.hostName)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        ProgressView()
                        Text(step)
                            .foregroundStyle(.secondary)
                            .contentTransition(.opacity)
                    }
                    .animation(.default, value: step)
                    .accessibilityElement(children: .combine)

                    Button("Cancel") { session.disconnect() }
                        .buttonStyle(.bordered)
                        .tint(.primary)

                    TipView(StreamMenuTip())
                        .tipBackground(.ultraThinMaterial)
                }
                .frame(maxWidth: 340, alignment: .leading)
            }
            .padding(32)
        }
    }

    /// The step under way, or the last one done while the next hasn't been reported yet.
    private var step: String {
        if session.phase == .streaming { return String(localized: "Waiting for video") }
        guard let stage = session.stages.last(where: { !$0.isComplete }) ?? session.stages.last else {
            return String(localized: "Contacting the PC")
        }
        return stage.id.capitalizedFirst
    }
}

private struct LaunchFailedView: View {
    let session: StreamSession
    let title: String
    let message: String

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(title)
                        .font(.title.weight(.bold))
                    Text(message)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 12) {
                        Button("Done") { session.disconnect() }
                            .prominentButtonStyle()
                        if session.info.canWake {
                            Button("Wake PC") { session.wakePC() }
                                .buttonStyle(.bordered)
                        }
                        Link("Troubleshooting", destination: URL(string: "https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting")!)
                            .buttonStyle(.bordered)
                    }
                    .tint(.primary)
                    .controlSize(.large)
                    .padding(.top, 12)
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(32)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Box art loaded straight from a file, for the stream where the host store isn't in the environment.
private struct BoxArtImage: View {
    let url: URL?
    let name: String?
    var cornerRadius = Metrics.posterRadius
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if let name {
                    Text(name)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .task {
                guard let url else { return }
                image = await Task.detached { UIImage(contentsOfFile: url.path) }.value
            }
    }
}

// MARK: - Handle and menu

private struct StreamHandle: View {
    let session: StreamSession

    var body: some View {
        Button {
            session.openMenu()
        } label: {
            Image(systemName: "chevron.compact.right")
                .font(.system(size: 22, weight: .semibold))
                .frame(width: 30, height: 72)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .streamGlass(cornerRadius: 15)
        .accessibilityLabel("Stream Menu")
    }
}

private struct StreamMenu: View {
    @Bindable var session: StreamSession
    @State private var isEditingControls = false

    var body: some View {
        // Scrolls only when the screen is too short for it, like an iPhone in landscape
        ViewThatFits(in: .vertical) {
            content
                .streamGlass(cornerRadius: 28)
            ScrollView { content }
                .scrollBounceBehavior(.basedOnSize)
                .streamGlass(cornerRadius: 28)
        }
        .frame(maxWidth: 540)
        .padding(16)
        #if os(iOS)
        .fullScreenCover(isPresented: $isEditingControls) {
            OnScreenControlsEditor {
                session.actions?.reloadOnScreenControlsLayout()
            }
        }
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            HStack(spacing: 8) {
                MenuButton("Keyboard") { session.showKeyboard() }
                Menu {
                    ForEach(SpecialKey.allCases) { key in
                        Button(key.title) { session.send(key) }
                    }
                } label: {
                    MenuButtonLabel(title: "Special Keys")
                }
                .buttonStyle(.plain)
                MenuButton("Paste") { session.pasteClipboard() }
                if session.canCopyFromPC {
                    MenuButton("Copy from PC") { session.copyFromPC() }
                }
            }

            options

            // Leaving is apart from the rest, and says what happens to the game
            HStack(spacing: 8) {
                MenuButton("Disconnect", detail: "Leaves the game running") { session.disconnect() }
                MenuButton("Quit Game", detail: "Closes it on the PC", role: .destructive) { session.quitGame() }
            }

            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.info.gameName)
                    .font(.headline)
                    .lineLimit(1)
                Text(qualityLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                session.closeMenu()
            } label: {
                Text("Resume")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 44)
                    .background(Color.moonlightAccent, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            #if os(iOS)
            .keyboardShortcut(.cancelAction)
            #endif
        }
    }

    /// One row per setting, each with the same kind of control, in a single grouped panel.
    private var options: some View {
        VStack(spacing: 0) {
            MenuOptionRow("Stats") {
                Picker("Stats", selection: $session.statsMode) {
                    Text("Off").tag(StreamSession.StatsMode.off)
                    Text("Compact").tag(StreamSession.StatsMode.compact)
                    Text("Detailed").tag(StreamSession.StatsMode.detailed)
                }
            }

            MenuOptionRow("Video") {
                Picker("Video", selection: $session.fillsScreen) {
                    Text("Fit").tag(false)
                    Text("Fill").tag(true)
                }
            }

            #if os(iOS) && !targetEnvironment(macCatalyst)
            MenuOptionRow("Touch") {
                Picker("Touch", selection: $session.touchMode) {
                    Text("Trackpad").tag(0)
                    Text("Direct").tag(1)
                    Text("Multitouch").tag(2)
                }
            }
            #endif

            if !GCController.controllers().isEmpty {
                MenuOptionRow("Gamepad") {
                    Picker("Gamepad", selection: $session.controllerMouseMode) {
                        Text("Game").tag(false)
                        Text("Mouse").tag(true)
                    }
                }
                if session.controllerMouseMode {
                    Text("Left stick moves, right stick scrolls, A clicks and B right-clicks.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.bottom, 8)
                }
            }

            if session.controlsMode != nil {
                MenuOptionRow("On-Screen Controls") {
                    HStack(spacing: 8) {
                        Picker("On-Screen Controls", selection: $session.controlsMode) {
                            Text("Off").tag(StreamSession.ControlsMode?.some(.off))
                            if session.controlsMode == .auto {
                                Text("Auto").tag(StreamSession.ControlsMode?.some(.auto))
                            }
                            Text("Simple").tag(StreamSession.ControlsMode?.some(.simple))
                            Text("Full").tag(StreamSession.ControlsMode?.some(.full))
                        }
                        #if os(iOS)
                        Button {
                            isEditingControls = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                        .accessibilityLabel("Edit Layout")
                        #endif
                    }
                }
            }
        }
        .pickerStyle(.segmented)
        .tint(.white)
        .animation(.default, value: session.controllerMouseMode)
    }

    /// How to bring the menu back, for the ways this device has. The Mac lists its shortcuts in the menu bar.
    private var hint: LocalizedStringKey? {
        #if targetEnvironment(macCatalyst)
        nil
        #elseif os(iOS)
        "Swipe from the left edge or hold Start, Select, L1 and R1 to open this menu. Tap with three fingers for the keyboard."
        #else
        "Hold Start, Select, L1 and R1 to open this menu."
        #endif
    }

    private var qualityLine: String {
        let mbps = (Double(session.info.bitrateKbps) / 1000).formatted(.number.precision(.fractionLength(0...1)))
        return String(localized: "\(session.info.hostName), \(session.info.resolution) at \(session.info.frameRate) fps, \(mbps) Mbps")
    }
}

/// A command in the menu, with a line saying what it does where the name alone isn't clear.
private struct MenuButton: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var role: ButtonRole?
    let action: () -> Void

    init(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            MenuButtonLabel(title: title, detail: detail, isDestructive: role == .destructive)
        }
        .buttonStyle(.plain)
    }
}

private struct MenuButtonLabel: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var isDestructive = false

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isDestructive ? Color.red : .primary)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: detail == nil ? 44 : 56)
        .background(.white.opacity(0.1), in: .rect(cornerRadius: Metrics.panelRadius))
        .contentShape(.rect)
    }
}

/// A setting in the menu: its name on the leading side, its control on the trailing side.
private struct MenuOptionRow<Control: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let control: Control

    init(_ title: LocalizedStringKey, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            control
                .labelsHidden()
                .frame(width: 280, alignment: .trailing)
        }
        .frame(minHeight: 44)
    }
}

#Preview("Stream menu", traits: .landscapeLeft) {
    let session = StreamSession(
        info: .init(gameName: "Desktop", hostName: "joos-pc", hostID: "", boxArtURL: nil, profileName: "Standard",
                    resolution: "1280×720", frameRate: 60, bitrateKbps: 10_000, canWake: false),
        showsStats: false
    )
    ZStack {
        LinearGradient(colors: [.indigo, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        Color.black.opacity(0.35).ignoresSafeArea()
        StreamMenu(session: session)
    }
    .preferredColorScheme(.dark)
    .tint(.moonlightAccent)
}

// MARK: - Stats

private struct StatsHUD: View {
    let session: StreamSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch session.statsMode {
            case .off:
                EmptyView()
            case .compact:
                if let stats = CompactStats(session.statsText) {
                    HStack(spacing: 8) {
                        if session.isConnectionPoor {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundStyle(.orange)
                                .accessibilityLabel("Poor connection")
                        }
                        Text(stats.summary)
                            .monospacedDigit()
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .streamGlass(cornerRadius: 14)
                }
            case .detailed:
                if let text = session.statsText {
                    Text(text)
                        .font(.caption2.monospacedDigit())
                        .padding(10)
                        .streamGlass(cornerRadius: 14)
                }
            }

        }
        .foregroundStyle(.white)
    }
}

/// Frame rate and latency read from the stats text StreamManager makes.
private struct CompactStats {
    let fps: String
    let latency: String?

    init?(_ text: String?) {
        guard let text,
              let fpsMatch = text.firstMatch(of: /([0-9.]+) FPS/) else { return nil }
        fps = String(Int((Double(fpsMatch.1) ?? 0).rounded()))
        latency = text.firstMatch(of: /latency: ([0-9]+) ms/).map { String($0.1) }
    }

    var summary: String {
        if let latency {
            return "\(fps) fps, \(latency) ms"
        }
        return "\(fps) fps"
    }
}

private extension String {
    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}

private extension View {
    /// Since iOS 26 a controller also drives SwiftUI focus. The overlay sits above the stream view, so
    /// without this its host takes the controller and ControllerSupport's handlers get nothing.
    /// Send it to the Game Controller framework, like the stream view does.
    func controllerInputGoesToStream() -> some View {
        #if os(iOS)
        handlesGameControllerEvents(matching: .gamepad)
        #else
        self
        #endif
    }
}
