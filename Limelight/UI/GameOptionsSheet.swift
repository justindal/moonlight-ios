import SwiftUI

/// A game's options before it plays: which profile to stream with, favorite, hide and quit.
struct GameOptionsSheet: View {
    @Environment(HostStore.self) private var hosts
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss

    let initialGame: GameItem

    /// The picked profile's UUID, or nil for the one the game would use anyway.
    @State private var profileUUID: String?
    @State private var remembers = false
    @State private var isQuitting = false

    private let device = DeviceCapabilities.current

    init(game: GameItem) {
        initialGame = game
    }

    /// The latest copy, so running and favorite stay current while the sheet is open.
    private var game: GameItem {
        hosts.games.first { $0.id == initialGame.id } ?? initialGame
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    header
                }
                .listRowBackground(Color.clear)

                profileSection

                Section {
                    Toggle(isOn: Binding(get: { game.isFavorite }, set: { hosts.setFavorite($0, for: game) })) {
                        Label("Favorite", systemImage: "star")
                    }
                    Toggle(isOn: Binding(get: { game.isHidden }, set: { hosts.setHidden($0, for: game) })) {
                        Label("Hidden", systemImage: "eye.slash")
                    }
                    if game.isRunning {
                        Button(role: .destructive) {
                            Task { await quit() }
                        } label: {
                            Label(isQuitting ? "Quitting…" : "Quit Game", systemImage: "xmark.circle")
                        }
                        .disabled(isQuitting)
                    }
                }
            }
            .formTint()
            .navigationTitle(game.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                playButton
            }
        }
        .onAppear {
            let saved = settings.gameProfile(for: game.id)
            profileUUID = saved?.uuid
            remembers = saved != nil
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 16) {
            BoxArtView(game: game, cornerRadius: 8)
                .aspectRatio(3 / 4, contentMode: .fit)
                .frame(width: 72)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(game.name)
                    .font(.headline)
                    .lineLimit(2)
                Text(game.isRunning ? String(localized: "Running on \(game.hostName)") : game.hostName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var profileSection: some View {
        Section {
            Picker("Profile", selection: $profileUUID) {
                Text("Usual (\(usualProfile?.name ?? ""))").tag(String?.none)
                ForEach(settings.profiles, id: \.objectID) { profile in
                    Text(profile.name ?? "").tag(Optional(profile.uuid ?? ""))
                }
            }
            #if os(tvOS)
            .pickerStyle(.navigationLink)
            #endif
            if profileUUID != nil {
                Toggle("Always Use for This Game", isOn: $remembers)
            }
        } header: {
            Text("Stream With")
        } footer: {
            Text(footer)
        }
    }

    private var playButton: some View {
        Button {
            play()
        } label: {
            Label(game.isRunning ? "Resume" : "Play", systemImage: "play.fill")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .prominentButtonStyle()
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    // MARK: Profiles

    /// The profile the game uses when nothing is picked here: the Focus's, or its PC's.
    private var usualProfile: StreamProfile? {
        if let focus = settings.focusProfile { return focus }
        if let host = settings.host(withUUID: game.hostID) {
            return settings.effectiveProfile(for: host)
        }
        return settings.defaultProfile
    }

    private var chosenProfile: StreamProfile? {
        profileUUID.flatMap { uuid in settings.profiles.first { $0.uuid == uuid } } ?? usualProfile
    }

    private var footer: String {
        guard let profile = chosenProfile else { return "" }
        let resolution = ResolutionPreset.shortTitle(width: Int(profile.width), height: Int(profile.height), on: device)
        let summary = "\(resolution) · \(profile.framerate) fps · \(Bitrate.formatted(profile.bitrate)) Mbps"
        if profileUUID != nil && !remembers && settings.focusProfile == nil {
            return String(localized: "\(summary). Just for this launch.")
        }
        if profileUUID != nil && settings.focusProfile != nil {
            return String(localized: "\(summary). Your Focus's profile is used while it's on.")
        }
        if profileUUID == nil && settings.focusProfile != nil {
            return String(localized: "\(summary). Set by your Focus.")
        }
        return summary
    }

    // MARK: Actions

    private func play() {
        if remembers, let profileUUID {
            settings.setGameProfile(settings.profiles.first { $0.uuid == profileUUID }, for: game.id)
        } else {
            settings.setGameProfile(nil, for: game.id)
        }
        let launchProfile = remembers ? nil : profileUUID
        let game = self.game
        dismiss()
        // Present the stream once the sheet is gone
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            hosts.play(game, profileUUID: launchProfile)
        }
    }

    private func quit() async {
        isQuitting = true
        if !(await hosts.quit(on: game.hostID)) {
            hosts.alert = AlertMessage(
                title: String(localized: "Couldn't Quit"),
                message: String(localized: "The game was started on another device, or the PC didn't respond. Quit it on the PC.")
            )
        }
        isQuitting = false
    }
}
