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

private struct LaunchView: View {
    let session: StreamSession

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            BoxArtBackdrop(url: session.info.boxArtURL)

            HStack(spacing: 32) {
                BoxArtImage(url: session.info.boxArtURL, name: session.info.gameName)
                    .frame(width: 150, height: 200)
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 10)

                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.info.gameName)
                            .font(.title.weight(.bold))
                            .lineLimit(2)
                        Text("on \(session.info.hostName)")
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        if session.stages.isEmpty {
                            StageRow(title: String(localized: "Contacting the PC"), isComplete: false)
                        }
                        ForEach(session.stages) { stage in
                            StageRow(title: stage.id.capitalizedFirst, isComplete: stage.isComplete)
                        }
                        if session.phase == .streaming {
                            StageRow(title: String(localized: "Waiting for video"), isComplete: false)
                        }
                    }
                    .font(.subheadline)
                    .animation(.default, value: session.stages)

                    Button("Cancel") { session.disconnect() }
                        .buttonStyle(.bordered)
                        .padding(.top, 4)

                    TipView(StreamMenuTip())
                        .tipBackground(.ultraThinMaterial)
                }
                .frame(maxWidth: 340, alignment: .leading)
            }
            .padding(32)
        }
    }
}

private struct StageRow: View {
    let title: String
    let isComplete: Bool

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if isComplete {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.moonlightAccent)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(width: 18)
            Text(title)
                .foregroundStyle(isComplete ? .secondary : .primary)
        }
    }
}

private struct LaunchFailedView: View {
    let session: StreamSession
    let title: String
    let message: String

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            BoxArtBackdrop(url: session.info.boxArtURL)

            ScrollView {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.title2.weight(.bold))
                    Text(message)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 10) {
                        Button("Done") { session.disconnect() }
                            .prominentButtonStyle()
                        if session.info.canWake {
                            Button("Wake PC") { session.wakePC() }
                                .buttonStyle(.bordered)
                        }
                        Link("Troubleshooting", destination: URL(string: "https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting")!)
                            .buttonStyle(.bordered)
                    }
                    .controlSize(.large)
                    .padding(.top, 6)
                }
                .frame(maxWidth: 460)
                .padding(32)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// The game's art blurred behind the launch screen.
private struct BoxArtBackdrop: View {
    let url: URL?

    var body: some View {
        BoxArtImage(url: url, name: nil, cornerRadius: 0)
            .blur(radius: 50)
            .opacity(0.45)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// Box art loaded straight from a file, for the stream where the host store isn't in the environment.
private struct BoxArtImage: View {
    let url: URL?
    let name: String?
    var cornerRadius: CGFloat = 14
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

            HStack(spacing: 10) {
                MenuTile("Disconnect", systemImage: "rectangle.portrait.and.arrow.right", tint: .primary) { session.disconnect() }
                MenuTile("Quit Game", systemImage: "power", tint: .red) { session.quitGame() }
                MenuTile("Keyboard", systemImage: "keyboard", tint: .primary) { session.showKeyboard() }
                MenuTile("Paste", systemImage: "doc.on.clipboard", tint: .primary) { session.pasteClipboard() }
                if session.canCopyFromPC {
                    MenuTile("Copy from PC", systemImage: "doc.on.doc", tint: .primary) { session.copyFromPC() }
                }
            }

            options

            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
        .padding(18)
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
                Label("Resume", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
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
            MenuOptionRow("Special Keys", systemImage: "command") {
                Menu {
                    ForEach(SpecialKey.allCases) { key in
                        Button(key.title) { session.send(key) }
                    }
                } label: {
                    #if targetEnvironment(macCatalyst)
                    Text("Send")
                    #else
                    HStack(spacing: 6) {
                        Text("Send")
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    #endif
                }
                .buttonStyle(.bordered)
                .fixedSize()
            }

            MenuOptionRow("Stats", systemImage: "chart.bar.xaxis") {
                Picker("Stats", selection: $session.statsMode) {
                    Text("Off").tag(StreamSession.StatsMode.off)
                    Text("Compact").tag(StreamSession.StatsMode.compact)
                    Text("Detailed").tag(StreamSession.StatsMode.detailed)
                }
            }

            MenuOptionRow("Video", systemImage: "aspectratio") {
                Picker("Video", selection: $session.fillsScreen) {
                    Text("Fit").tag(false)
                    Text("Fill").tag(true)
                }
            }

            #if os(iOS) && !targetEnvironment(macCatalyst)
            MenuOptionRow("Touch", systemImage: "hand.tap") {
                Picker("Touch", selection: $session.touchMode) {
                    Text("Trackpad").tag(0)
                    Text("Direct").tag(1)
                    Text("Multitouch").tag(2)
                }
            }
            #endif

            if !GCController.controllers().isEmpty {
                MenuOptionRow("Gamepad", systemImage: "gamecontroller") {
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
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                }
            }

            if session.controlsMode != nil {
                MenuOptionRow("On-Screen Controls", systemImage: "dpad") {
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
        .padding(.vertical, 4)
        .background(.white.opacity(0.06), in: .rect(cornerRadius: 16, style: .continuous))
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
        return "\(session.info.hostName) · \(session.info.profileName) · \(session.info.resolution) \(session.info.frameRate) fps · \(mbps) Mbps"
    }
}

private struct MenuTile: View {
    let title: LocalizedStringKey
    let systemImage: String
    let tint: Color
    let action: () -> Void

    init(_ title: LocalizedStringKey, systemImage: String, tint: Color, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .frame(height: 24)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(.white.opacity(0.08), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A setting in the menu: its name on the leading side, its control on the trailing side.
private struct MenuOptionRow<Control: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    @ViewBuilder let control: Control

    init(_ title: LocalizedStringKey, systemImage: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.systemImage = systemImage
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            Label {
                Text(title)
                    .lineLimit(1)
            } icon: {
                Image(systemName: systemImage)
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            control
                .labelsHidden()
                .frame(width: 280, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 42)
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
                        Circle()
                            .fill(session.isConnectionPoor ? Color.orange : Color.green)
                            .frame(width: 7, height: 7)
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
            return "\(fps) fps · \(latency) ms"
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
