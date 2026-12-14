import GameController
import SwiftUI

struct SettingsView: View {
    @State private var store: SettingsStore
    @State private var path: [NSManagedObjectID] = []
    /// False when shown as a tab rather than a sheet.
    private let showsDoneButton: Bool
    @AppStorage(StartScreen.storageKey) private var startScreen = StartScreen.defaultValue.rawValue
    @AppStorage(TapAction.storageKey) private var tapAction = TapAction.plays
    @AppStorage("disableAutoFullScreen") private var disableAutoFullScreen = false
    @Environment(\.scenePhase) private var scenePhase

    private let device = DeviceCapabilities.current

    init(store: SettingsStore, showsDoneButton: Bool = true) {
        _store = State(initialValue: store)
        self.showsDoneButton = showsDoneButton
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    Picker(selection: $startScreen) {
                        ForEach(StartScreen.allCases) { screen in
                            Text(screen.title).tag(screen.rawValue)
                        }
                    } label: {
                        SettingsLabel("Start Screen", systemImage: "house")
                    }
                    .pickerStyle(.navigationLink)
                    Picker(selection: $tapAction) {
                        ForEach(TapAction.allCases) { action in
                            Text(action.title).tag(action)
                        }
                    } label: {
                        SettingsLabel("Choosing a Game", systemImage: "hand.tap")
                    }
                    .pickerStyle(.navigationLink)
                } footer: {
                    if tapAction == .showsOptions {
                        Text("Pick a profile for one launch or save one for the game, then play.")
                    } else {
                        Text("Touch and hold a game for its options.")
                    }
                }

                profilesSection
                inputSection

                Section {
                    Toggle(isOn: $store.statsOverlay) {
                        SettingsLabel("Performance Stats", systemImage: "chart.bar.xaxis")
                    }
                    Toggle(isOn: $store.fullChroma) {
                        SettingsLabel("4:4:4 Color", systemImage: "paintpalette")
                    }
                    Picker(selection: $store.metalRenderer) {
                        Text("System").tag(false)
                        Text("Metal").tag(true)
                    } label: {
                        SettingsLabel("Renderer", systemImage: "cpu")
                    }
                    if store.metalRenderer, SettingsStore.Upscaling.available.count > 1 {
                        Picker(selection: $store.upscaling) {
                            ForEach(SettingsStore.Upscaling.available) { option in
                                Text(option.title).tag(option)
                            }
                        } label: {
                            SettingsLabel("Upscaling", systemImage: "arrow.up.backward.and.arrow.down.forward")
                        }
                    }
                    #if targetEnvironment(macCatalyst)
                    Toggle(isOn: Binding(get: { !disableAutoFullScreen }, set: { disableAutoFullScreen = !$0 })) {
                        SettingsLabel("Auto Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    #endif
                    #if os(iOS)
                    Toggle(isOn: $store.pictureInPicture) {
                        SettingsLabel("Picture in Picture", systemImage: "pip")
                    }
                    Toggle(isOn: $store.externalDisplay) {
                        SettingsLabel("Use External Display", systemImage: "tv")
                    }
                    #endif
                } header: {
                    Text("Display")
                } footer: {
                    #if os(iOS)
                    Text("4:4:4 color keeps small text sharp, but needs HEVC, a recent Sunshine and more bandwidth. The Metal renderer can cut latency, and can upscale a stream that's smaller than the screen. Both are experimental. MetalFX is the lighter upscaler. Super Resolution sharpens low-resolution streams, like 720p on a slow connection, and works best below 1080p. Picture in Picture needs the System renderer. With an external display, the video plays there and this screen keeps touch and controls.")
                    #else
                    Text("4:4:4 color keeps small text sharp, but needs HEVC, a recent Sunshine and more bandwidth. The Metal renderer can cut latency. Both are experimental. Super Resolution sharpens low-resolution streams, like 720p on a slow connection, and works best below 1080p.")
                    #endif
                }

                Section {
                    Picker(selection: $store.virtualDisplay) {
                        ForEach(SettingsStore.VirtualDisplay.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    } label: {
                        SettingsLabel("Virtual Display", systemImage: "display")
                    }
                    Picker(selection: $store.renderScale) {
                        ForEach(SettingsStore.renderScales, id: \.self) { scale in
                            Text("\(scale)%").tag(scale)
                        }
                    } label: {
                        SettingsLabel("PC Render Scale", systemImage: "square.resize")
                    }
                } header: {
                    Text("PC Display")
                } footer: {
                    Text("Apollo and Vibeshine can make a virtual display on the PC at your stream's resolution, so with Match Display the picture fits this screen without black bars. Render scale draws the game larger or smaller than the stream, sharpening it or saving the PC work. Other PCs ignore both.")
                }

                Section {
                    Toggle(isOn: $store.powerAdaptation) {
                        SettingsLabel("Adapt to Heat and Battery", systemImage: "thermometer.medium")
                    }
                } header: {
                    Text("Performance")
                } footer: {
                    Text("When a stream starts in Low Power Mode, it runs at 60 FPS. When the device is hot, the bitrate is lowered by a quarter.")
                }

                Section("App") {
                    NavigationLink {
                        AboutView()
                    } label: {
                        SettingsLabel("About Moonlight", systemImage: "info")
                    }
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

            Button {
                path.append(store.addProfile().objectID)
            } label: {
                SettingsLabel("New Profile", systemImage: "plus")
            }
        } header: {
            Text("Stream Profiles")
        } footer: {
            Text("Each PC streams with the default profile unless you pick another one for it.")
        }
    }

    private var inputSection: some View {
        Section("Input") {
            #if os(iOS)
            Picker(selection: $store.touchMode) {
                Text("Trackpad").tag(SettingsStore.TouchMode.trackpad)
                Text("Direct Touch").tag(SettingsStore.TouchMode.direct)
                Text("Multitouch").tag(SettingsStore.TouchMode.multitouch)
            } label: {
                SettingsLabel("Touch Mode", systemImage: "hand.tap")
            }
            .pickerStyle(.navigationLink)

            if UIDevice.current.userInterfaceIdiom == .pad {
                NavigationLink {
                    PencilSettingsView()
                } label: {
                    SettingsLabel("Apple Pencil", systemImage: "applepencil")
                }
            }
            #endif

            NavigationLink {
                ControllersView(store: store)
            } label: {
                LabeledContent {
                    Text(controllerSummary)
                } label: {
                    SettingsLabel("Controllers", systemImage: "gamecontroller")
                }
            }

            #if os(iOS)
            NavigationLink {
                OnScreenControlsSettingsView(store: store)
            } label: {
                LabeledContent {
                    Text(store.onScreenControls.title)
                } label: {
                    SettingsLabel("On-Screen Controls", systemImage: "circle.grid.3x3")
                }
            }
            .disabled(store.absoluteTouchMode)
            #endif

            NavigationLink {
                KeyboardMouseView(store: store)
            } label: {
                SettingsLabel("Keyboard & Mouse", systemImage: "keyboard")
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
        LabeledContent {
            Text(summary)
        } label: {
            SettingsLabel(verbatim: profile.name ?? "", systemImage: "bolt.fill", subtitle: isDefault ? Text("Default") : nil)
        }
    }

    private var summary: String {
        let resolution = ResolutionPreset.shortTitle(width: Int(profile.width), height: Int(profile.height), on: device)
        return "\(resolution) · \(profile.framerate) fps"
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
            Section {
                Toggle("Citrix X1 Mouse Support", isOn: $store.btMouseSupport)
            } footer: {
                Text("Use a Citrix X1 Bluetooth mouse as a mouse on the PC.")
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

