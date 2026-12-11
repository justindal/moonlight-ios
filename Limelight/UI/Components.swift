import SwiftUI
import UIKit

/// Box art loaded from disk off the main thread.
struct BoxArtView: View {
    @Environment(HostStore.self) private var hosts
    let game: GameItem
    var cornerRadius: CGFloat = 10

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
                    Text(game.name)
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(8)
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

/// A game's poster, with its name and PC below.
struct GameTile: View {
    let game: GameItem
    var showsHost = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BoxArtView(game: game)
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    if game.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.moonlightAccent)
                            .padding(5)
                            .background(.ultraThinMaterial, in: .circle)
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if game.isRunning {
                        Image(systemName: "play.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(6)
                            .background(Color.moonlightAccent, in: .circle)
                            .padding(6)
                    }
                }
                .opacity(game.isHidden ? 0.4 : 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(game.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                if showsHost {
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

/// A PC's status as a dot and a word.
struct HostStatusLabel: View {
    let host: HostItem

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var text: LocalizedStringKey {
        switch host.status {
        case .online: host.isPaired ? (host.runningAppID != nil ? "Playing" : "Online") : "Not Paired"
        case .offline: "Offline"
        case .unknown: "Checking…"
        }
    }

    private var color: Color {
        switch host.status {
        case .online: host.isPaired ? .green : .orange
        case .offline: .secondary
        case .unknown: .secondary.opacity(0.5)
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
                Task { await quit() }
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

    private func quit() async {
        if !(await hosts.quit(on: game.hostID)) {
            hosts.alert = AlertMessage(
                title: String(localized: "Couldn't Quit"),
                message: String(localized: "The game was started on another device, or the PC didn't respond. Quit it on the PC.")
            )
        }
    }
}
