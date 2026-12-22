import GameController
import SwiftUI

struct SettingsView: View {
    @State private var store: SettingsStore
    @State private var path: [NSManagedObjectID] = []
    /// False when shown as a tab rather than a sheet.
    private let showsDoneButton: Bool
    @AppStorage(StartScreen.storageKey) private var startScreen = StartScreen.defaultValue.rawValue
    @AppStorage(TapAction.storageKey) private var tapAction = TapAction.plays
    @Environment(\.scenePhase) private var scenePhase

    private let device = DeviceCapabilities.current

    init(store: SettingsStore, showsDoneButton: Bool = true) {
        _store = State(initialValue: store)
        self.showsDoneButton = showsDoneButton
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                profilesSection
                inputSection

                Section("Stream") {
                    NavigationLink("Video") { VideoSettingsView(store: store) }
                    NavigationLink("Displays") { DisplaySettingsView(store: store) }
                }

                Section {
                    Picker("Start Screen", selection: $startScreen) {
                        ForEach(StartScreen.allCases) { screen in
                            Text(screen.title).tag(screen.rawValue)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    Picker("Choosing a Game", selection: $tapAction) {
                        ForEach(TapAction.allCases) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Text("App")
                } footer: {
                    if tapAction == .showsOptions {
                        Text("Pick a profile for one launch or save one for the game, then play.")
                    } else {
                        Text("Touch and hold a game for its options.")
                    }
                }

                Section {
                    NavigationLink("About Moonlight") { AboutView() }
                }
            }
            .tabRootTitle("Settings")
            .navigationDestination(for: NSManagedObjectID.self) { id in
                if let profile = store.profiles.first(where: { $0.objectID == id }) {
                    StreamProfileEditor(profile: profile, store: store, device: device)
                }
            }
            .toolbar {
                if showsDoneButton {
                    ToolbarItem(placement: .confirmationAction) {
                        DoneButton()
                    }
                }
            }
            .onAppear { store.refresh() }
        }
        .formTint()
        .onDisappear { store.save() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { store.save() }
        }
    }

    private var profilesSection: some View {
        Section {
            ForEach(store.profiles, id: \.objectID) { profile in
                NavigationLink(value: profile.objectID) {
                    ProfileRow(profile: profile, isDefault: store.isDefault(profile), device: device)
                }
            }
            .onMove { store.move(fromOffsets: $0, toOffset: $1) }

            Button("New Profile") {
                path.append(store.addProfile().objectID)
            }
        } header: {
            Text("Stream Profiles")
        } footer: {
            Text("Each PC streams with the default profile unless you pick another one for it.")
        }
    }

    private var inputSection: some View {
        Section("Controls") {
            #if os(iOS)
            Picker(selection: $store.touchMode) {
                Text("Trackpad").tag(SettingsStore.TouchMode.trackpad)
                Text("Direct Touch").tag(SettingsStore.TouchMode.direct)
                Text("Multitouch").tag(SettingsStore.TouchMode.multitouch)
            } label: {
                Text("Touch Mode")
            }
            .pickerStyle(.navigationLink)

            if UIDevice.current.userInterfaceIdiom == .pad {
                NavigationLink {
                    PencilSettingsView()
                } label: {
                    Text("Apple Pencil")
                }
            }
            #endif

            NavigationLink {
                ControllersView(store: store)
            } label: {
                LabeledContent {
                    Text(controllerSummary)
                } label: {
                    Text("Controllers")
                }
            }

            #if os(iOS)
            NavigationLink {
                OnScreenControlsSettingsView(store: store)
            } label: {
                LabeledContent {
                    Text(store.onScreenControls.title)
                } label: {
                    Text("On-Screen Controls")
                }
            }
            .disabled(store.absoluteTouchMode)
            #endif

            NavigationLink {
                KeyboardMouseView(store: store)
            } label: {
                Text("Keyboard & Mouse")
            }
        }
    }

    private var controllerSummary: String {
        let count = GCController.controllers().count
        return count == 0 ? String(localized: "None") : String(localized: "\(count) connected")
    }
}

private struct ProfileRow: View {
    @ObservedObject var profile: StreamProfile
    let isDefault: Bool
    let device: DeviceCapabilities

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(profile.name ?? "")
                if isDefault {
                    Spacer(minLength: 12)
                    Text("Default")
                        .foregroundStyle(.secondary)
                }
            }
            Text(summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        let resolution = ResolutionPreset.shortTitle(width: Int(profile.width), height: Int(profile.height), on: device)
        return String(localized: "\(resolution) at \(profile.framerate) fps, \(Bitrate.formatted(profile.bitrate)) Mbps")
    }
}

/// How the stream is drawn. Each option says what it costs, right under it.
private struct VideoSettingsView: View {
    @Bindable var store: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("Performance Stats", isOn: $store.statsOverlay)
            } footer: {
                Text("Shows the frame rate and latency over the stream.")
            }
            Section {
                Toggle("Adapt to Heat and Battery", isOn: $store.powerAdaptation)
            } footer: {
                Text("When a stream starts in Low Power Mode, it runs at 60 fps. When the device is hot, the bitrate is lowered by a quarter.")
            }
            Section {
                Toggle("4:4:4 Color", isOn: $store.fullChroma)
            } header: {
                Text("Experimental")
            } footer: {
                Text("Keeps small text sharp, but needs HEVC, a recent Sunshine and more bandwidth.")
            }
            Section {
                Picker("Renderer", selection: $store.metalRenderer) {
                    Text("System").tag(false)
                    Text("Metal").tag(true)
                }
                if store.metalRenderer, SettingsStore.Upscaling.available.count > 1 {
                    Picker("Upscaling", selection: $store.upscaling) {
                        ForEach(SettingsStore.Upscaling.available) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }
            } footer: {
                if store.metalRenderer, SettingsStore.Upscaling.available.count > 1 {
                    Text("MetalFX is the lighter upscaler. Super Resolution sharpens low-resolution streams, like 720p on a slow connection, and works best below 1080p.")
                } else {
                    #if os(iOS)
                    Text("Metal can cut latency, and can upscale a stream that's smaller than the screen. Picture in Picture needs the System renderer.")
                    #else
                    Text("Metal can cut latency.")
                    #endif
                }
            }
        }
        .formTint()
        .navigationTitle("Video")
        .inlineNavigationTitle()
        .onDisappear { store.save() }
    }
}

/// Where the stream shows on this side, and the display the PC makes for it.
private struct DisplaySettingsView: View {
    @Bindable var store: SettingsStore
    @AppStorage("disableAutoFullScreen") private var disableAutoFullScreen = false

    var body: some View {
        Form {
            #if targetEnvironment(macCatalyst)
            Section {
                Toggle("Auto Full Screen", isOn: Binding(get: { !disableAutoFullScreen }, set: { disableAutoFullScreen = !$0 }))
            } footer: {
                Text("Fills the screen when a stream starts.")
            }
            #endif
            #if os(iOS)
            Section {
                Toggle("Picture in Picture", isOn: $store.pictureInPicture)
            } footer: {
                Text("Keeps the video in a small window when you leave the app.")
            }
            Section {
                Toggle("Use External Display", isOn: $store.externalDisplay)
            } footer: {
                Text("The video plays on the connected display, and this screen keeps touch and controls.")
            }
            #endif
            Section {
                Picker("Virtual Display", selection: $store.virtualDisplay) {
                    ForEach(SettingsStore.VirtualDisplay.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            } header: {
                Text("On the PC")
            } footer: {
                Text("Apollo and Vibeshine can make a display at your stream's resolution. With Match Display, the picture fits this screen without black bars.")
            }
            Section {
                Picker("Render Scale", selection: $store.renderScale) {
                    ForEach(SettingsStore.renderScales, id: \.self) { scale in
                        Text("\(scale)%").tag(scale)
                    }
                }
            } footer: {
                Text("Draws the game larger than the stream to sharpen it, or smaller to save the PC work. Also needs Apollo or Vibeshine.")
            }
        }
        .formTint()
        .navigationTitle("Displays")
        .inlineNavigationTitle()
        .onDisappear { store.save() }
    }
}

private struct ControllersView: View {
    @Bindable var store: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("Multiple Controllers", isOn: $store.multiController)
            } footer: {
                Text("When off, every controller acts as player 1.")
            }
            Section {
                Toggle("Swap A/B and X/Y Buttons", isOn: $store.swapABXYButtons)
            } footer: {
                Text("For controllers with a Nintendo-style button layout.")
            }
            Section {
                NavigationLink("Remap Buttons") {
                    ControllerButtonsView()
                }
            } footer: {
                Text("DualSense controllers also get adaptive triggers, the light bar and motion when a game uses them.")
            }
        }
        .formTint()
        .navigationTitle("Controllers")
        .inlineNavigationTitle()
    }
}

#if os(iOS)
private struct OnScreenControlsSettingsView: View {
    @Bindable var store: SettingsStore
    @State private var isEditing = false

    var body: some View {
        Form {
            Section {
                Picker("Show", selection: $store.onScreenControls) {
                    ForEach(OnScreenControlsMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section {
                Button("Edit Layout") {
                    isEditing = true
                }
            } footer: {
                Text("Move the buttons and sticks where your thumbs want them, and change their size and opacity. You can also do this from the menu while playing.")
            }
        }
        .formTint()
        .navigationTitle("On-Screen Controls")
        .inlineNavigationTitle()
        .fullScreenCover(isPresented: $isEditing) {
            OnScreenControlsEditor()
        }
    }
}
#endif

/// Reads `dismiss` on its own, so a push doesn't rebuild the whole settings list.
private struct DoneButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button("Done") { dismiss() }
    }
}

private struct KeyboardMouseView: View {
    @Bindable var store: SettingsStore
    @AppStorage("scrollSpeed") private var scrollSpeed = 1.0
    @AppStorage("reverseScroll") private var reverseScroll = false
    @AppStorage("swapCommandControl") private var swapCommandControl = false
    @AppStorage("captureSystemShortcuts") private var captureSystemShortcuts = false

    private static let scrollSpeeds: [Double] = [0.25, 0.5, 1, 1.5, 2, 3, 4]

    var body: some View {
        Form {
            Section {
                Picker("Scroll Speed", selection: $scrollSpeed) {
                    ForEach(Self.scrollSpeeds, id: \.self) { speed in
                        Text(speed == 1 ? String(localized: "Normal") : "\(speed.formatted())×").tag(speed)
                    }
                }
                .pickerStyle(.navigationLink)
                Toggle("Reverse Scrolling", isOn: $reverseScroll)
            } header: {
                Text("Scrolling")
            } footer: {
                #if os(iOS)
                Text("Applies to mice, trackpads and two-finger scrolling on the screen.")
                #else
                Text("Applies to mice and trackpads.")
                #endif
            }
            Section {
                Toggle("Swap Command and Control", isOn: $swapCommandControl)
                #if os(iOS)
                Toggle("Send System Shortcuts to the PC", isOn: $captureSystemShortcuts)
                #endif
            } header: {
                Text("Keyboard")
            } footer: {
                #if os(iOS)
                Text("Swapping makes Mac shortcuts like Command-C work on the PC. System shortcuts like Command-Space and Command-H go to the PC instead of leaving the stream. Command-Tab and the Globe key always stay with iPadOS.")
                #else
                Text("Swapping makes Mac shortcuts like Command-C work on the PC.")
                #endif
            }
        }
        .formTint()
        .navigationTitle("Keyboard & Mouse")
        .inlineNavigationTitle()
    }
}

#if os(iOS)
/// What an Apple Pencil double-tap or squeeze does. The stream reads the raw values, so keep them.
enum PencilAction: Int, CaseIterable, Identifiable {
    case none = 0, eraser = 1, rightClick = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .none: String(localized: "Nothing")
        case .eraser: String(localized: "Eraser")
        case .rightClick: String(localized: "Right Click")
        }
    }
}

private struct PencilSettingsView: View {
    @AppStorage("pencilTapAction") private var tapAction = PencilAction.eraser
    @AppStorage("pencilSqueezeAction") private var squeezeAction = PencilAction.rightClick
    @AppStorage("pencilIgnoresFingers") private var ignoresFingers = true

    var body: some View {
        Form {
            Section {
                Picker("Double-Tap", selection: $tapAction) {
                    ForEach(PencilAction.allCases) { Text($0.title).tag($0) }
                }
                Picker("Squeeze", selection: $squeezeAction) {
                    ForEach(PencilAction.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Double-tap switches between pen and eraser, or makes your next stroke a right click. Squeeze erases or right-clicks while you hold it. Works with PCs running Sunshine.")
            }
            Section {
                Toggle("Ignore Fingers While Drawing", isOn: $ignoresFingers)
            } footer: {
                Text("Touches that start while Apple Pencil is on or near the screen don't reach the PC, so a resting hand doesn't move the cursor.")
            }
        }
        .formTint()
        .navigationTitle("Apple Pencil")
        .inlineNavigationTitle()
    }
}
#endif

private struct AboutView: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: version)
            }
            Section {
                Link("Website", destination: URL(string: "https://moonlight-stream.org")!)
                Link("Setup Guide", destination: URL(string: "https://github.com/moonlight-stream/moonlight-docs/wiki/Setup-Guide")!)
                Link("Troubleshooting", destination: URL(string: "https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting")!)
            }
        }
        .formTint()
        .navigationTitle("About Moonlight")
        .inlineNavigationTitle()
    }
}

