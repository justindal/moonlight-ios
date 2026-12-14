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

    var body: some View {
        if let host = hosts.host(hostID) {
            content(host)
        } else {
            ContentUnavailableView("PC Removed", systemImage: "desktopcomputer")
        }
    }

    private func content(_ host: HostItem) -> some View {
        Form {
            Section {
                header(host)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }

            let games = hosts.games(on: hostID).filter { !$0.isHidden }
            if host.isPaired && !games.isEmpty {
                Section("Games") {
                    LazyVGrid(columns: columns, spacing: 16) {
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
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }
            }

            profileSection
            lastStreamSection

            Section("Connection") {
                if let address = host.activeAddress {
                    LabeledContent("Address", value: address)
                }
                if let local = host.localAddress, local != host.activeAddress {
                    LabeledContent("Local", value: local)
                }
                if let external = host.externalAddress, external != host.activeAddress {
                    LabeledContent("Remote", value: external)
                }
                if let ipv6 = host.ipv6Address, ipv6 != host.activeAddress {
                    LabeledContent("IPv6", value: ipv6)
                }
                if host.httpsPort != 0 {
                    LabeledContent("HTTPS Port", value: String(host.httpsPort))
                }
                if host.canWake, let mac = host.mac {
                    LabeledContent("MAC Address", value: mac)
                }
            }

            Section {
                if host.isPaired && host.status == .online {
                    Button {
                        testsConnection = true
                    } label: {
                        SettingsLabel("Test Connection Speed", systemImage: "speedometer")
                    }
                }
                Button {
                    Task {
                        isTesting = true
                        testResult = await hosts.testNetwork()
                        isTesting = false
                    }
                } label: {
                    HStack {
                        SettingsLabel("Test Network", systemImage: "network")
                        if isTesting {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isTesting)
            } footer: {
                Text("Checks whether this network lets streams through, and how fast this PC can stream to you.")
            }

            if host.status == .online {
                Section("About This PC") {
                    LabeledContent("Software", value: host.isNvidia ? "GeForce Experience" : "Sunshine")
                    LabeledContent("Codecs", value: codecs(host.codecSupport))
                    LabeledContent("HDR", value: host.codecSupport & Codec.tenBit != 0 ? String(localized: "Supported") : String(localized: "Not Supported"))
                }
            }

            Section {
                Button("Remove PC", role: .destructive) {
                    confirmsRemove = true
                }
            }
        }
        #if os(iOS)
        .formTint()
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

    // MARK: Header

    private func header(_ host: HostItem) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(host.status == .online ? Color.moonlightAccent : .secondary)
                .frame(width: 88, height: 88)
                .background(.background.secondary, in: .rect(cornerRadius: 22, style: .continuous))
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text(host.name)
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                HostStatusLabel(host: host)
                if let game = hosts.runningGame(on: hostID) {
                    Text("Playing \(game.name)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            primaryActions(host)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// How the last stream from this PC went, with advice when it had trouble.
    @ViewBuilder
    private var lastStreamSection: some View {
        let _ = hosts.lastStreamEnded
        if let report = StreamReport.load(hostID: hostID) {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label {
                        Text(report.hadTrouble ? problemSummary(report) : String(localized: "Played smoothly"))
                    } icon: {
                        Image(systemName: report.hadTrouble ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(report.hadTrouble ? .orange : .green)
                    }
                    Text("\(report.gameName) · \(duration(report.duration)) · \(report.date.formatted(.relative(presentation: .named)))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if report.hadTrouble, let cause = report.cause.flatMap(StreamProblemCause.init) {
                        Text(cause.advice)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            } header: {
                Text("Last Stream")
            }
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

    // MARK: Profile

    @ViewBuilder
    private var profileSection: some View {
        if let host = settings.host(withUUID: hostID) {
            // Reading through the store keeps the picker in step with changes
            let _ = settings.effectiveProfile(for: host)
            let profile = settings.effectiveProfile(for: host)
            Section {
                Picker(selection: profileBinding(host)) {
                    Text("Default (\(settings.defaultProfile?.name ?? ""))").tag(NSManagedObjectID?.none)
                    ForEach(settings.profiles, id: \.objectID) { profile in
                        Text(profile.name ?? "").tag(Optional(profile.objectID))
                    }
                } label: {
                    SettingsLabel("Stream Profile", systemImage: "bolt.fill")
                }
                if let profile {
                    Button {
                        editingProfile = profile
                    } label: {
                        SettingsLabel("Edit Stream Options", systemImage: "slider.horizontal.3")
                    }
                }
                if host.streamProfile == nil && settings.focusProfile == nil {
                    Button {
                        editingProfile = settings.addOwnProfile(for: host, named: host.name ?? String(localized: "PC"))
                    } label: {
                        SettingsLabel("Customize for This PC", systemImage: "plus.square.on.square")
                    }
                }
            } header: {
                Text("Streaming")
            } footer: {
                if let focus = settings.focusProfile {
                    Text("Your Focus is streaming every PC with \(focus.name ?? ""), so edits change that profile.")
                } else if let profile, settings.hosts(using: profile).count > 1 {
                    Text("\(profile.name ?? "") is shared with other PCs, so edits change them too.")
                } else {
                    Text("Resolution, frame rate, bitrate, codec and audio for streams from this PC.")
                }
            }
        }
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
