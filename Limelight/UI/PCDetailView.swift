import SwiftUI

/// One PC: what it's running, how it streams and its games. Everything else is a push away in PCInfoView.
struct PCDetailView: View {
    let hostID: String

    @Environment(HostStore.self) private var hosts
    @Environment(SettingsStore.self) private var settings
    @State private var editingProfile: StreamProfile?

    #if os(tvOS)
    private static let maxWidth: CGFloat = 1400
    #else
    private static let maxWidth: CGFloat = 960
    #endif

    var body: some View {
        if let host = hosts.host(hostID) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        PCHeader(host: host)
                        if let game = hosts.runningGame(on: hostID) {
                            RunningGameRow(game: game)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            PCRows(host: host, editingProfile: $editingProfile)
                            LastStreamNote(hostID: hostID)
                        }
                        PCGames(host: host)
                    }
                    .padding(.bottom, 16)
                    #if os(tvOS)
                    .padding(.top, 16)
                    #endif
                    .frame(maxWidth: Self.maxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollsToControllerFocus(proxy)
            }
            .tint(.moonlightAccent)
            #if os(iOS)
            .navigationTitle(host.name)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .navigationDestination(item: $editingProfile) { profile in
                StreamProfileEditor(profile: profile, store: settings, device: .current)
            }
            .onAppear { settings.refresh() }
        } else {
            ContentUnavailableView("PC Removed", systemImage: "desktopcomputer")
        }
    }
}

// MARK: - Header

/// The PC's status and what it needs before it can stream.
private struct PCHeader: View {
    @Environment(HostStore.self) private var hosts
    let host: HostItem

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                #if os(tvOS)
                // tvOS shows no title for the page
                Text(host.name)
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                #endif
                Text(status)
                    .foregroundStyle(.secondary)
            }

            if host.status == .offline && host.canWake {
                Button("Wake PC") { hosts.wakeAndWait(host.id) }
                    .prominentButtonStyle()
                    .controlSize(.large)
            } else if host.status == .online && !host.isPaired {
                Button("Pair") { hosts.pair(host.id) }
                    .prominentButtonStyle()
                    .controlSize(.large)
            }
        }
        .padding(.horizontal)
    }

    private var status: String {
        if host.status == .offline && !host.canWake {
            return String(localized: "Offline. Turn it on to play.")
        }
        if host.status == .online && !host.isPaired {
            return String(localized: "Pair with this PC to see its games.")
        }
        return host.statusText
    }
}

// MARK: - Streaming

/// The profile this PC streams with, and the way to its details.
private struct PCRows: View {
    @Environment(SettingsStore.self) private var settings
    let host: HostItem
    @Binding var editingProfile: StreamProfile?

    var body: some View {
        VStack(spacing: 0) {
            if let saved = settings.host(withUUID: host.id), let profile = settings.effectiveProfile(for: saved) {
                ProfileMenu(host: saved, profile: profile, editingProfile: $editingProfile)
                #if os(iOS)
                Divider().padding(.leading, 16)
                #endif
            }
            NavigationLink {
                PCInfoView(hostID: host.id)
            } label: {
                HStack {
                    Text("Connection and Details")
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .panelRow()
            }
            .rowButtonStyle()
        }
        #if os(iOS)
        .background(.background.secondary, in: .rect(cornerRadius: Metrics.panelRadius))
        #endif
        .padding(.horizontal)
    }
}

/// Shows the PC's profile and what it sends. Opens a menu to edit it, pick another or make one for this PC.
private struct ProfileMenu: View {
    @Environment(SettingsStore.self) private var settings
    let host: Host
    @ObservedObject var profile: StreamProfile
    @Binding var editingProfile: StreamProfile?

    var body: some View {
        Menu {
            Button("Edit \(profile.name ?? "")", systemImage: "slider.horizontal.3") {
                editingProfile = profile
            }
            if settings.focusProfile == nil {
                if host.streamProfile == nil {
                    Button("Customize for This PC", systemImage: "plus.square.on.square") {
                        editingProfile = settings.addOwnProfile(for: host, named: host.name ?? String(localized: "PC"))
                    }
                }
                Picker("Stream Profile", selection: selection) {
                    Text("Default (\(settings.defaultProfile?.name ?? ""))").tag(NSManagedObjectID?.none)
                    ForEach(settings.profiles, id: \.objectID) { profile in
                        Text(profile.name ?? "").tag(Optional(profile.objectID))
                    }
                }
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Streams with \(profile.name ?? "")")
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if let note {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .panelRow()
        }
        .menuOrder(.fixed)
        .rowButtonStyle()
        .foregroundStyle(.primary)
    }

    private var summary: String {
        let resolution = ResolutionPreset.shortTitle(width: Int(profile.width), height: Int(profile.height), on: .current)
        return String(localized: "\(resolution) at \(profile.framerate) fps, \(Bitrate.formatted(profile.bitrate)) Mbps")
    }

    /// Says when a Focus picked the profile, or when edits reach further than this PC.
    private var note: String? {
        if settings.focusProfile != nil {
            return String(localized: "Set by your Focus for every PC")
        }
        let others = settings.hosts(using: profile).count - 1
        return others > 0 ? String(localized: "Also used by \(others) other PCs") : nil
    }

    private var selection: Binding<NSManagedObjectID?> {
        Binding {
            host.streamProfile?.objectID
        } set: { id in
            settings.setProfile(settings.profiles.first { $0.objectID == id }, for: host)
        }
    }
}

/// What went wrong in the last stream and what to do about it. Nothing when it went well.
private struct LastStreamNote: View {
    @Environment(HostStore.self) private var hosts
    let hostID: String

    var body: some View {
        // Read, so the note refreshes when a stream ends
        let _ = hosts.lastStreamEnded
        if let report = StreamReport.load(hostID: hostID), report.hadTrouble {
            let cause = report.cause.flatMap(StreamProblemCause.init) ?? .network
            VStack(alignment: .leading, spacing: 4) {
                Text("Last stream: \(cause.summary(for: report.poorDurationText))")
                    .foregroundStyle(.primary)
                Text(cause.advice)
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            .padding(.horizontal, 32)
            .accessibilityElement(children: .combine)
        }
    }
}

private extension StreamReport {
    var poorDurationText: String { Self.text(for: poorDuration) }
    var durationText: String { Self.text(for: duration) }

    private static func text(for interval: TimeInterval) -> String {
        Duration.seconds(max(interval, 1)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1))
    }
}

// MARK: - Games

private struct PCGames: View {
    @Environment(HostStore.self) private var hosts
    let host: HostItem

    #if os(tvOS)
    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 48, alignment: .top)]
    #else
    @ScaledMetric private var tileWidth: CGFloat = 104
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: tileWidth, maximum: max(170, tileWidth * 1.6)), spacing: 16, alignment: .top)]
    }
    #endif

    var body: some View {
        // The running game has its own row above
        let games = hosts.games(on: host.id).filter { !$0.isHidden && !$0.isRunning }
        if host.isPaired && !games.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("Games")
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(games) { game in
                        GameButton(game: game, showsHost: false)
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

// MARK: - Details

/// The PC's addresses, what it supports, connection tests and removing it.
private struct PCInfoView: View {
    let hostID: String

    @Environment(HostStore.self) private var hosts
    @Environment(\.dismiss) private var dismiss
    @State private var isTesting = false
    @State private var testResult: AlertMessage?
    @State private var testsConnection = false
    @State private var confirmsRemove = false

    var body: some View {
        Form {
            if let host = hosts.host(hostID) {
                testsSection(host)
                addressesSection(host)
                if host.status == .online {
                    supportSection(host)
                }
                lastStreamSection
                Section {
                    Button("Remove PC", role: .destructive) { confirmsRemove = true }
                        .confirmationDialog("Remove \(host.name)?", isPresented: $confirmsRemove, titleVisibility: .visible) {
                            Button("Remove PC", role: .destructive) {
                                dismiss()
                                hosts.remove(hostID)
                            }
                        } message: {
                            Text("You'll need to pair with it again to stream.")
                        }
                }
            }
        }
        .formTint()
        .navigationTitle("Connection and Details")
        .inlineNavigationTitle()
        .sheet(isPresented: $testsConnection) {
            ConnectionTestView(hostID: hostID)
        }
        .alert(item: $testResult) { result in
            Alert(title: Text(result.title), message: Text(result.message))
        }
    }

    private func testsSection(_ host: HostItem) -> some View {
        Section {
            if host.isPaired && host.status == .online {
                Button("Test Connection to This PC") { testsConnection = true }
            }
            Button {
                Task {
                    isTesting = true
                    testResult = await hosts.testNetwork()
                    isTesting = false
                }
            } label: {
                HStack {
                    Text("Check Network for Blocked Ports")
                    if isTesting {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isTesting)
        } footer: {
            Text("The connection test measures latency and suggests a bitrate. The network check helps when a PC can't be reached away from home.")
        }
    }

    private func addressesSection(_ host: HostItem) -> some View {
        Section("Addresses") {
            if let address = host.activeAddress {
                DetailRow("In Use", value: address)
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
        }
    }

    private func supportSection(_ host: HostItem) -> some View {
        Section("PC") {
            DetailRow("Software", value: host.isNvidia ? "GeForce Experience" : "Sunshine")
            DetailRow("Codecs", value: Codec.names(in: host.codecSupport))
            DetailRow("HDR", value: host.codecSupport & Codec.tenBit != 0 ? String(localized: "Supported") : String(localized: "Not Supported"))
        }
    }

    @ViewBuilder
    private var lastStreamSection: some View {
        if let report = StreamReport.load(hostID: hostID) {
            Section("Last Stream") {
                DetailRow("Game", value: report.gameName)
                DetailRow("When", value: report.date.formatted(.relative(presentation: .named)))
                DetailRow("Length", value: report.durationText)
                DetailRow("Connection Trouble", value: report.hadTrouble ? report.poorDurationText : String(localized: "None"))
            }
        }
    }
}

/// The host's codec support bits.
private enum Codec {
    static let h264: Int32 = 0x1
    static let hevc: Int32 = 0x100
    static let hevcMain10: Int32 = 0x200
    static let av1: Int32 = 0x10000
    static let av1Main10: Int32 = 0x20000
    static let tenBit = hevcMain10 | av1Main10

    static func names(in support: Int32) -> String {
        var names: [String] = []
        if support & h264 != 0 { names.append("H.264") }
        if support & (hevc | hevcMain10) != 0 { names.append("HEVC") }
        if support & (av1 | av1Main10) != 0 { names.append("AV1") }
        return names.isEmpty ? "H.264" : names.formatted(.list(type: .and, width: .narrow))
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
        LabeledContent(label) {
            Text(value)
                .multilineTextAlignment(.trailing)
                #if !os(tvOS)
                .textSelection(.enabled)
                #endif
        }
    }
}

private extension View {
    /// The inside of a row in a panel.
    func panelRow() -> some View {
        #if os(tvOS)
        padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        #else
        padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        #endif
    }
}
