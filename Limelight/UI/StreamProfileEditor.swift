import SwiftUI

struct StreamProfileEditor: View {
    @ObservedObject var profile: StreamProfile
    let store: SettingsStore
    let device: DeviceCapabilities

    @Environment(\.dismiss) private var dismiss
    @State private var customWidth = 0
    @State private var customHeight = 0
    @State private var showsCustomResolution = false
    @State private var customFrameRate = 60
    @State private var showsCustomFrameRate = false
    @State private var confirmingDelete = false
    @State private var audioRoute = AudioRoute()

    var body: some View {
        Form {
            Section {
                TextField("Name", text: name)
                    .submitLabel(.done)
            }

            videoSection
            bitrateSection
            audioSection

            Section {
                Toggle("Optimize Game Settings", isOn: $profile.optimizeGames)
            } header: {
                Text("Session")
            } footer: {
                Text("Lets the PC change the game's graphics settings to suit the stream.")
            }

            Section {
                Toggle("Frame Pacing", isOn: $profile.useFramePacing)
            } header: {
                Text("Advanced")
            } footer: {
                Text("Smoother video for a little more latency.")
            }

            pcsSection

            if store.canDeleteProfiles {
                Section {
                    Button("Delete Profile", role: .destructive) {
                        confirmingDelete = true
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .formTint()
        .navigationTitle(profile.name ?? "")
        .inlineNavigationTitle()
        .modifier(NavigationSubtitle(text: subtitle))
        .confirmationDialog("Delete \(profile.name ?? "")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Profile", role: .destructive) {
                dismiss()
                store.delete(profile)
            }
        } message: {
            Text("PCs that use this profile will switch to the default profile.")
        }
        .onAppear {
            customWidth = Int(profile.width)
            customHeight = Int(profile.height)
            showsCustomResolution = preset == .custom
            customFrameRate = Int(profile.framerate)
            showsCustomFrameRate = !Self.standardFrameRates.contains(profile.framerate)
        }
        .onDisappear { store.save() }
    }

    // MARK: Video

    private var preset: ResolutionPreset {
        ResolutionPreset.matching(width: Int(profile.width), height: Int(profile.height), on: device)
    }

    private var presetBinding: Binding<ResolutionPreset> {
        Binding {
            showsCustomResolution ? .custom : preset
        } set: { newValue in
            if let size = newValue.size(on: device) {
                showsCustomResolution = false
                setResolution(width: size.width, height: size.height)
            } else {
                showsCustomResolution = true
                customWidth = Int(profile.width)
                customHeight = Int(profile.height)
            }
        }
    }

    private var videoSection: some View {
        Section {
            Picker("Resolution", selection: presetBinding) {
                ForEach(ResolutionPreset.allCases, id: \.self) { option in
                    Text(label(for: option)).tag(option)
                        .selectionDisabled(option == .p2160 && !device.supportsHEVC)
                }
            }
            .pickerStyle(.navigationLink)

            if showsCustomResolution {
                LabeledContent("Width") {
                    TextField("Width", value: $customWidth, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .onSubmit(applyCustomResolution)
                }
                LabeledContent("Height") {
                    TextField("Height", value: $customHeight, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .onSubmit(applyCustomResolution)
                }
                Button("Use \(customWidth)×\(customHeight)", action: applyCustomResolution)
                    .disabled(customWidth == profile.width && customHeight == profile.height)
            }

            Picker("Frame Rate", selection: framerate) {
                ForEach(frameRates, id: \.self) { fps in
                    Text("\(fps) fps").tag(fps)
                }
                Text("Custom").tag(Self.customFrameRateTag)
            }
            .pickerStyle(.navigationLink)

            if showsCustomFrameRate {
                LabeledContent("Frames per Second") {
                    TextField("FPS", value: $customFrameRate, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .onSubmit(applyCustomFrameRate)
                }
                Button("Use \(customFrameRate) fps", action: applyCustomFrameRate)
                    .disabled(customFrameRate == profile.framerate)
            }

            Picker("Video Codec", selection: codec) {
                ForEach(CodecPreference.allCases.filter { $0.isSupported(on: device) }) { codec in
                    Text(codec.title).tag(codec)
                }
            }
            .pickerStyle(.navigationLink)

            Toggle("HDR", isOn: $profile.enableHdr)
                .disabled(!device.supportsHDR)
        } header: {
            Text("Video")
        } footer: {
            if showsCustomFrameRate {
                Text("From 10 up to this screen's \(max(60, device.maximumFramesPerSecond)) Hz. Some PCs and games don't support every rate.")
            } else if showsCustomResolution {
                Text("The PC won't switch to a custom resolution by itself; set it on the PC while in game. [Learn more](https://moonlight-stream.org/custom-resolution)")
            } else if profile.preferredCodec == CodecPreference.pyroWave.rawValue {
                Text("PyroWave needs a Vibeshine PC and a wired network with hundreds of Mbps to spare. Other PCs use HEVC or H.264. It streams in SDR.")
            } else if !device.supportsHDR {
                Text("This device can't play HDR video.")
            }
        }
    }

    private func label(for option: ResolutionPreset) -> String {
        guard option == .matchDisplay, let size = option.size(on: device) else { return option.title }
        return "\(option.title) (\(size.width)×\(size.height))"
    }

    private static let standardFrameRates: [Int32] = [30, 60, 120]
    private static let customFrameRateTag: Int32 = -1

    private var frameRates: [Int32] {
        Self.standardFrameRates.filter { $0 <= 60 || device.maximumFramesPerSecond > 62 }
    }

    private var framerate: Binding<Int32> {
        Binding {
            showsCustomFrameRate ? Self.customFrameRateTag : profile.framerate
        } set: { fps in
            if fps == Self.customFrameRateTag {
                showsCustomFrameRate = true
                customFrameRate = Int(profile.framerate)
            } else {
                showsCustomFrameRate = false
                setFrameRate(fps)
            }
        }
    }

    /// Any whole rate from 10 up to what the screen can show, such as 40 or 90
    private func applyCustomFrameRate() {
        let limit = max(60, device.maximumFramesPerSecond)
        customFrameRate = min(max(customFrameRate, 10), limit)
        setFrameRate(Int32(customFrameRate))
    }

    private func setFrameRate(_ fps: Int32) {
        profile.framerate = fps
        profile.bitrate = recommendedBitrate
    }

    private var codec: Binding<CodecPreference> {
        Binding {
            CodecPreference(rawValue: profile.preferredCodec) ?? .automatic
        } set: {
            let wasPyroWave = profile.preferredCodec == CodecPreference.pyroWave.rawValue
            profile.preferredCodec = $0.rawValue
            if wasPyroWave != ($0 == .pyroWave) {
                // PyroWave's bitrates are out of the other codecs' range, and theirs are too low for it
                profile.bitrate = recommendedBitrate
            }
        }
    }

    private func setResolution(width: Int, height: Int) {
        profile.width = Int32(width)
        profile.height = Int32(height)
        profile.bitrate = recommendedBitrate
    }

    private func applyCustomResolution() {
        let limit = device.maximumResolutionDimension
        customWidth = min(max(customWidth, 256), limit)
        customHeight = min(max(customHeight, 256), limit)
        setResolution(width: customWidth, height: customHeight)
    }

    // MARK: Bitrate

    private var recommendedBitrate: Int32 {
        Bitrate.recommended(width: Int(profile.width), height: Int(profile.height), fps: Int(profile.framerate),
                            codec: CodecPreference(rawValue: profile.preferredCodec) ?? .automatic)
    }

    private var bitrateSteps: [Int32] {
        Bitrate.steps(for: CodecPreference(rawValue: profile.preferredCodec) ?? .automatic)
    }

    private var bitrateStep: Binding<Double> {
        Binding {
            Double(Bitrate.stepIndex(for: profile.bitrate, in: bitrateSteps))
        } set: {
            profile.bitrate = bitrateSteps[Int($0.rounded())]
        }
    }

    private var bitrateSection: some View {
        Section {
            #if os(tvOS)
            // tvOS has no slider, and a row can hold only one focusable control
            Picker("Bitrate", selection: $profile.bitrate) {
                ForEach(bitrateSteps, id: \.self) { step in
                    Text("\(Bitrate.formatted(step)) Mbps").tag(step)
                }
            }
            .pickerStyle(.navigationLink)
            if profile.bitrate != recommendedBitrate {
                Button("Use Recommended: \(Bitrate.formatted(recommendedBitrate)) Mbps") {
                    profile.bitrate = recommendedBitrate
                }
            }
            #else
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Bitrate.formatted(profile.bitrate))
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("Mbps")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if profile.bitrate != recommendedBitrate {
                        Button("Recommended: \(Bitrate.formatted(recommendedBitrate))") {
                            withAnimation(.snappy) { profile.bitrate = recommendedBitrate }
                        }
                        .font(.footnote)
                        .buttonStyle(.borderless)
                    } else {
                        Text("Recommended")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .animation(.snappy, value: profile.bitrate)

                Slider(value: bitrateStep, in: 0...Double(bitrateSteps.count - 1)) {
                    Text("Bitrate")
                } minimumValueLabel: {
                    Text(Bitrate.formatted(bitrateSteps[0]))
                } maximumValueLabel: {
                    Text(Bitrate.formatted(bitrateSteps[bitrateSteps.count - 1]))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityValue("\(Bitrate.formatted(profile.bitrate)) megabits per second")
            }
            .padding(.vertical, 4)
            #endif
        } header: {
            Text("Bitrate")
        } footer: {
            Text("Higher bitrates look sharper but need a faster network.")
        }
    }

    // MARK: Audio

    private var channels: Binding<AudioChannels> {
        Binding {
            AudioChannels(rawValue: profile.audioConfig) ?? .stereo
        } set: {
            profile.audioConfig = $0.rawValue
        }
    }

    private var audioSection: some View {
        Section {
            Picker("Channels", selection: channels) {
                ForEach(AudioChannels.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.navigationLink)
            Toggle("Play Audio on PC", isOn: $profile.playAudioOnPC)
        } header: {
            Text("Audio")
        } footer: {
            if let summary = audioRoute.summary(for: channels.wrappedValue) {
                Text(summary)
            }
        }
    }

    // MARK: PCs

    private var pcsSection: some View {
        Section {
            Toggle("Default Profile", isOn: Binding {
                store.isDefault(profile)
            } set: { isOn in
                if isOn { store.makeDefault(profile) }
            })
            .disabled(store.isDefault(profile))

            ForEach(store.hosts, id: \.objectID) { host in
                Button {
                    store.toggle(host, for: profile)
                } label: {
                    HStack {
                        Text(verbatim: host.name ?? "")
                        Spacer()
                        if store.effectiveProfile(for: host) == profile {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.moonlightAccent)
                        }
                    }
                }
                .tint(.primary)
                .accessibilityAddTraits(store.effectiveProfile(for: host) == profile ? .isSelected : [])
            }
        } header: {
            Text("PCs")
        } footer: {
            Text("PCs you haven't picked a profile for use the default profile.")
        }
    }

    private var subtitle: String? {
        let names = store.hosts(using: profile).compactMap(\.name)
        if names.isEmpty {
            return store.isDefault(profile) ? String(localized: "Default profile") : nil
        }
        return String(localized: "Used by \(names.formatted(.list(type: .and)))")
    }

    private var name: Binding<String> {
        Binding {
            profile.name ?? ""
        } set: {
            profile.name = $0
        }
    }
}

private struct NavigationSubtitle: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        // Keep one branch even when there's no subtitle, so the form isn't rebuilt when it changes
        #if os(iOS)
        if #available(iOS 26, *) {
            content.navigationSubtitle(text ?? "")
        } else {
            content
        }
        #else
        content
        #endif
    }
}
