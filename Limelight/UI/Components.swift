import SwiftUI
import UIKit

/// Box art loaded from disk off the main thread.
struct BoxArtView: View {
    @Environment(HostStore.self) private var hosts
    let game: GameItem
    var cornerRadius = Metrics.posterRadius

    @State private var image: UIImage?

    private static let cache = NSCache<NSString, UIImage>()

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    // The name is always next to the art, so a missing cover only needs an initial
                    Text(game.name.prefix(1))
                        .font(.largeTitle.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .task(id: "\(game.id)#\(hosts.artRevision[game.id, default: 0])") {
                await load()
            }
    }

    private func load() async {
        guard let url = hosts.boxArtURL(for: game) else { return }
        let key = "\(url.path)#\(hosts.artRevision[game.id, default: 0])" as NSString
        if let cached = Self.cache.object(forKey: key) {
            image = cached
            return
        }
        let loaded = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let image = UIImage(contentsOfFile: url.path) else { return nil }
            return await image.byPreparingForDisplay() ?? image
        }.value
        if let loaded {
            Self.cache.setObject(loaded, forKey: key)
            image = loaded
        }
    }
}

/// A game's poster, with its name below. The line under the name says it's running, or which PC it's on.
struct GameTile: View {
    let game: GameItem
    var showsHost = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BoxArtView(game: game)
                .aspectRatio(3 / 4, contentMode: .fit)
                .opacity(game.isHidden ? 0.4 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(game.name)
                    .font(.subheadline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                if game.isRunning {
                    Text("Running")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.moonlightAccent)
                } else if showsHost {
                    Text(game.hostName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(game.name)
        .accessibilityValue(accessibilityValue)
    }

    /// The PC, then whether it's running or hidden, read after the name.
    private var accessibilityValue: String {
        var parts: [String] = []
        if showsHost { parts.append(game.hostName) }
        if game.isFavorite { parts.append(String(localized: "Favorite")) }
        if game.isRunning { parts.append(String(localized: "Running")) }
        if game.isHidden { parts.append(String(localized: "Hidden")) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }
}

/// A game's tile as a button: tap to open, touch and hold for the menu, and reachable with a controller.
struct GameButton: View {
    @Environment(HostStore.self) private var hosts
    let game: GameItem
    var showsHost = true

    var body: some View {
        Button {
            hosts.open(game)
        } label: {
            GameTile(game: game, showsHost: showsHost)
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

/// The running game: its art, Resume and Quit.
struct RunningGameRow: View {
    @Environment(HostStore.self) private var hosts
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let game: GameItem
    /// Off where the PC's name is already the heading above.
    var showsHost = false

    #if os(tvOS)
    private static let artWidth: CGFloat = 180
    #else
    private static let artWidth: CGFloat = 88
    #endif

    private var layout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
    }

    var body: some View {
        layout {
            BoxArtView(game: game)
                .aspectRatio(3 / 4, contentMode: .fit)
                .frame(width: Self.artWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    Text(showsHost ? "Running on \(game.hostName)" : "Running now")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)

                HStack(spacing: 12) {
                    Button("Resume", systemImage: "play.fill") { hosts.play(game) }
                        .prominentButtonStyle()
                    QuitGameButton(game: game)
                }
                .labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal)
        .contextMenu { GameMenu(game: game) }
        .controllerFocusable(id: game.id) {
            hosts.play(game)
        } secondaryAction: {
            hosts.optionsGame = game
        }
    }
}

/// Closes the running game on its PC, after asking, since unsaved progress is lost.
struct QuitGameButton: View {
    @Environment(HostStore.self) private var hosts
    let game: GameItem
    @State private var isQuitting = false
    @State private var isConfirming = false

    var body: some View {
        Button {
            isConfirming = true
        } label: {
            if isQuitting {
                ProgressView()
            } else {
                Text("Quit")
            }
        }
        .buttonStyle(.bordered)
        .tint(.primary)
        .disabled(isQuitting)
        .confirmationDialog("Quit \(game.name)?", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Quit Game", role: .destructive) {
                Task {
                    isQuitting = true
                    await hosts.quitOrExplain(game)
                    isQuitting = false
                }
            }
        } message: {
            Text("Anything you haven't saved in the game is lost.")
        }
    }
}

extension HostStore {
    /// Quits a game, and says why when the PC refused.
    func quitOrExplain(_ game: GameItem) async {
        guard !(await quit(on: game.hostID)) else { return }
        alert = AlertMessage(
            title: String(localized: "Couldn't Quit"),
            message: String(localized: "The game was started on another device, or the PC didn't respond. Quit it on the PC.")
        )
    }
}

extension HostItem {
    /// The PC's status in a word or two.
    var statusText: String {
        switch status {
        case .unknown: String(localized: "Checking…")
        case .offline: canWake ? String(localized: "Asleep") : String(localized: "Offline")
        case .online: isPaired ? String(localized: "Online") : String(localized: "Not Paired")
        }
    }
}

/// Context menu actions for a game.
struct GameMenu: View {
    @Environment(HostStore.self) private var hosts
    let game: GameItem

    var body: some View {
        Button {
            hosts.play(game)
        } label: {
            Label(game.isRunning ? "Resume" : "Play", systemImage: "play.fill")
        }

        Button {
            hosts.optionsGame = game
        } label: {
            Label("Options", systemImage: "slider.horizontal.3")
        }

        if game.isRunning {
            Button(role: .destructive) {
                Task { await hosts.quitOrExplain(game) }
            } label: {
                Label("Quit Game", systemImage: "xmark.circle")
            }
        }

        Button {
            hosts.setFavorite(!game.isFavorite, for: game)
        } label: {
            if game.isFavorite {
                Label("Remove from Favorites", systemImage: "star.slash")
            } else {
                Label("Add to Favorites", systemImage: "star")
            }
        }

        Button {
            hosts.setHidden(!game.isHidden, for: game)
        } label: {
            if game.isHidden {
                Label("Show Game", systemImage: "eye")
            } else {
                Label("Hide Game", systemImage: "eye.slash")
            }
        }
    }
}
