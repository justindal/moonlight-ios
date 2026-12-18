import SwiftUI

/// One PC: its status, games, stream profile and connection details.
struct PCDetailView: View {
    let hostID: String

    @Environment(HostStore.self) private var hosts
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var isQuitting = false
    @State private var isTesting = false
    @State private var confirmsRemove = false
    @State private var testResult: AlertMessage?
    @State private var testsConnection = false
    @State private var editingProfile: StreamProfile?

    #if os(tvOS)
    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 48, alignment: .top)]
    #else
    @ScaledMetric private var tileWidth: CGFloat = 96
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: tileWidth, maximum: max(150, tileWidth * 1.6)), spacing: 14, alignment: .top)]
    }
    #endif

    #if os(tvOS)
    private static let maxWidth: CGFloat = 1400
    private static let iconSize: CGFloat = 96
    #else
    private static let maxWidth: CGFloat = 960
    private static let iconSize: CGFloat = 64
    #endif

    var body: some View {
        if let host = hosts.host(hostID) {
            content(host)
        } else {
            ContentUnavailableView("PC Removed", systemImage: "desktopcomputer")
        }
    }

    private func content(_ host: HostItem) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    header(host)
                    gamesSection(host)
                    streamingSection
                    detailsSection(host)
                    Button("Remove PC", role: .destructive) {
                        confirmsRemove = true
                    }
                    .secondaryButtonStyle()
                    .padding(.horizontal)
                }
                .padding(.vertical, 16)
                .frame(maxWidth: Self.maxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollsToControllerFocus(proxy)
        }
        .background(alignment: .top) { backdrop }
        .tint(.moonlightAccent)
        #if os(iOS)
        .navigationTitle(host.name)
        #endif
        .inlineNavigationTitle()
        .navigationDestination(item: $editingProfile) { profile in
            StreamProfileEditor(profile: profile, store: settings, device: .current)
        }
        .sheet(isPresented: $testsConnection) {
            ConnectionTestView(hostID: hostID)
        }
        .alert(item: $testResult) { result in
            Alert(title: Text(result.title), message: Text(result.message))
        }
        .confirmationDialog("Remove \(host.name)?", isPresented: $confirmsRemove, titleVisibility: .visible) {
            Button("Remove PC", role: .destructive) {
                hosts.remove(hostID)
                dismiss()
            }
        } message: {
            Text("You'll need to pair with it again to stream.")
        }
        .onAppear { settings.refresh() }
    }

    /// The running game's art, or the last one played here, washed behind the top of the page.
    @ViewBuilder
    private var backdrop: some View {
        if let game = hosts.runningGame(on: hostID) ?? hosts.recentGames.first(where: { $0.hostID == hostID }) {
            BoxArtView(game: game, cornerRadius: 0)
                .frame(height: 320)
                .blur(radius: 60)
                .opacity(0.4)
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Games

    @ViewBuilder
    private func gamesSection(_ host: HostItem) -> some View {
        let games = hosts.games(on: hostID).filter { !$0.isHidden }
        if host.isPaired && !games.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Games", detail: Text(games.count, format: .number))
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(games) { game in
                        Button {
                            hosts.open(game)
                        } label: {
                            GameTile(game: game, showsHost: false)
                        }
                        .tileButtonStyle()
                        .contextMenu { GameMenu(game: game) }
                        .controllerFocusable(id: game.id) {
                            hosts.open(game)
                        } secondaryAction: {
                            hosts.optionsGame = game
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    // MARK: Details

    private func detailsSection(_ host: HostItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Connection")
            Panel {
                VStack(spacing: 0) {
                    if let address = host.activeAddress {
                        DetailRow("Address", value: address)
                    }
                    if let local = host.localAddress, local != host.activeAddress {
                        DetailRow("Local", value: local)
                    }
                    if let external = host.externalAddress, external != host.activeAddress {
                        DetailRow("Remote", value: external)
                    }
                    if let ipv6 = host.ipv6Address, ipv6 != host.activeAddress {
                        DetailRow("IPv6", value: ipv6)
                    }
                    if host.httpsPort != 0 {
                        DetailRow("HTTPS Port", value: String(host.httpsPort))
                    }
                    if host.canWake, let mac = host.mac {
                        DetailRow("MAC Address", value: mac)
                    }
                    if host.status == .online {
                        DetailRow("Software", value: host.isNvidia ? "GeForce Experience" : "Sunshine")
                        DetailRow("Codecs", value: codecs(host.codecSupport))
                        DetailRow("HDR", value: host.codecSupport & Codec.tenBit != 0 ? String(localized: "Supported") : String(localized: "Not Supported"))
                    }
                }
            }
            HStack(spacing: 12) {
                if host.isPaired && host.status == .online {
                    Button {
                        testsConnection = true
                    } label: {
                        Label("Test Speed", systemImage: "speedometer")
                    }
                }
                Button {
                    Task {
                        isTesting = true
                        testResult = await hosts.testNetwork()
                        isTesting = false
                    }
                } label: {
                    if isTesting {
                        ProgressView()
                    } else {
                        Label("Test Network", systemImage: "network")
                    }
                }
                .disabled(isTesting)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal)
        }
    }

    // MARK: Header

    /// Who the PC is, how it's doing, and the one thing it most likely needs next.
    private func header(_ host: HostItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Image(systemName: hosts.runningGame(on: hostID) != nil ? "play.display" : "desktopcomputer")
                    .font(.system(size: Self.iconSize * 0.45, weight: .regular))
                    .foregroundStyle(host.status == .online && host.isPaired ? Color.moonlightAccent : .secondary)
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .background(.ultraThinMaterial, in: .rect(cornerRadius: Self.iconSize * 0.27, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(host.name)
                        .font(.largeTitle.weight(.bold))
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        HostStatusLabel(host: host)
                        if let game = hosts.runningGame(on: hostID) {
                            Text("· \(game.name)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            lastStream
            primaryActions(host)
        }
        .padding(.horizontal)
    }

    /// How the last stream from this PC went, with advice when it had trouble.
    @ViewBuilder
    private var lastStream: some View {
        let _ = hosts.lastStreamEnded
        if let report = StreamReport.load(hostID: hostID) {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    let when = report.date.formatted(.relative(presentation: .named))
                    if report.hadTrouble {
                        Text("\(report.gameName) · \(problemSummary(report)) · \(when)")
                    } else {
                        Text("\(report.gameName) played smoothly for \(duration(report.duration)) · \(when)")
                    }
                } icon: {
                    Image(systemName: report.hadTrouble ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(report.hadTrouble ? .orange : .green)
                }
                if report.hadTrouble, let cause = report.cause.flatMap(StreamProblemCause.init) {
                    Text(cause.advice)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }

    private func problemSummary(_ report: StreamReport) -> String {
        let cause = report.cause.flatMap(StreamProblemCause.init) ?? .network
        return cause.summary(for: duration(report.poorDuration))
    }

    private func duration(_ interval: TimeInterval) -> String {
        Duration.seconds(max(interval, 1)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
    }

    @ViewBuilder
    private func primaryActions(_ host: HostItem) -> some View {
        HStack(spacing: 10) {
            switch host.status {
            case .offline:
                if host.canWake {
                    Button {
                        hosts.wakeAndWait(hostID)
                    } label: {
                        Label("Wake PC", systemImage: "power")
                            .frame(minWidth: 140)
                    }
                    .prominentButtonStyle()
                } else {
                    Text("Wake on LAN isn't available for this PC.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .online where !host.isPaired:
                Button {
                    hosts.pair(hostID)
                } label: {
                    Label("Pair", systemImage: "link")
                        .frame(minWidth: 140)
                }
                .prominentButtonStyle()
            case .online:
                if let game = hosts.runningGame(on: hostID) {
                    Button {
                        hosts.play(game)
                    } label: {
                        Label("Resume", systemImage: "play.fill")
                            .frame(minWidth: 110)
                    }
                    .prominentButtonStyle()

                    Button(role: .destructive) {
                        Task {
                            isQuitting = true
                            if !(await hosts.quit(on: hostID)) {
                                hosts.alert = AlertMessage(
                                    title: String(localized: "Couldn't Quit"),
                                    message: String(localized: "The game was started on another device, or the PC didn't respond. Quit it on the PC.")
                                )
                            }
                            isQuitting = false
                        }
                    } label: {
                        if isQuitting { ProgressView() } else { Text("Quit Game") }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isQuitting)
                }
            case .unknown:
                ProgressView()
            }
        }
        .controlSize(.large)
    }

    // MARK: Streaming

    /// The profile this PC streams with, what it sends, and ways to change it.
    @ViewBuilder
    private var streamingSection: some View {
        if let host = settings.host(withUUID: hostID), let profile = settings.effectiveProfile(for: host) {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Streaming")
                Panel {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Profile")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Picker(selection: profileBinding(host)) {
                                    Text("Default (\(settings.defaultProfile?.name ?? ""))").tag(NSManagedObjectID?.none)
                                    ForEach(settings.profiles, id: \.objectID) { profile in
                                        Text(profile.name ?? "").tag(Optional(profile.objectID))
                                    }
                                } label: {
                                    Text("Stream Profile")
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                                .disabled(settings.focusProfile != nil)

                                ProfileSummary(profile: profile)
                            }
                            Spacer(minLength: 0)
                            Button("Edit") {
                                editingProfile = profile
                            }
                            .buttonStyle(.bordered)
                        }

                        if let note = profileNote(host, profile: profile) {
                            Text(note)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        if host.streamProfile == nil && settings.focusProfile == nil {
                            Button {
                                editingProfile = settings.addOwnProfile(for: host, named: host.name ?? String(localized: "PC"))
                            } label: {
                                Label("Customize for This PC", systemImage: "plus.square.on.square")
                                    .font(.subheadline)
                            }
                            .secondaryButtonStyle()
                        }
                    }
                }
            }
        }
    }

    /// Says when edits reach further than this PC.
    private func profileNote(_ host: Host, profile: StreamProfile) -> String? {
        if let focus = settings.focusProfile {
            return String(localized: "Your Focus is streaming every PC with \(focus.name ?? "").")
        }
        let others = settings.hosts(using: profile).count - 1
        if others > 0 {
            return String(localized: "Shared with \(others) other PCs. Edits change them too.")
        }
        return nil
    }

    private func profileBinding(_ host: Host) -> Binding<NSManagedObjectID?> {
        Binding {
            host.streamProfile?.objectID
        } set: { id in
            settings.setProfile(settings.profiles.first { $0.objectID == id }, for: host)
        }
    }

    // MARK: Codecs

    private enum Codec {
        static let h264: Int32 = 0x1
        static let hevc: Int32 = 0x100
        static let hevcMain10: Int32 = 0x200
        static let av1: Int32 = 0x10000
        static let av1Main10: Int32 = 0x20000
        static let tenBit = hevcMain10 | av1Main10
    }

    private func codecs(_ support: Int32) -> String {
        var names: [String] = []
        if support & Codec.h264 != 0 { names.append("H.264") }
        if support & (Codec.hevc | Codec.hevcMain10) != 0 { names.append("HEVC") }
        if support & (Codec.av1 | Codec.av1Main10) != 0 { names.append("AV1") }
        return names.isEmpty ? "H.264" : names.formatted(.list(type: .and, width: .narrow))
    }
}

// MARK: - Parts

/// A section's name, with an optional count beside it.
private struct SectionTitle: View {
    let title: LocalizedStringKey
    var detail: Text?

    init(_ title: LocalizedStringKey, detail: Text? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            detail?
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }
}

/// A rounded surface, matching the PC cards on Home.
private struct Panel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: .rect(cornerRadius: 20, style: .continuous))
            .padding(.horizontal)
    }
}

/// One fact about the PC, its value selectable so an address can be copied.
private struct DetailRow: View {
    let label: LocalizedStringKey
    let value: String

    init(_ label: LocalizedStringKey, value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
            Spacer(minLength: 16)
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                #if !os(tvOS)
                .textSelection(.enabled)
                #endif
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// What a profile sends, in one line: resolution, frame rate and bitrate.
private struct ProfileSummary: View {
    @ObservedObject var profile: StreamProfile

    var body: some View {
        let resolution = ResolutionPreset.shortTitle(width: Int(profile.width), height: Int(profile.height), on: .current)
        let mbps = (Double(profile.bitrate) / 1000).formatted(.number.precision(.fractionLength(0...1)))
        Text("\(resolution) · \(profile.framerate) fps · \(mbps) Mbps")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }
}
