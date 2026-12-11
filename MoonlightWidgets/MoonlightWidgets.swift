import SwiftUI
import WidgetKit

/// Recent games: one on the small widget, four on the medium one. Tapping a game plays it.
struct RecentGamesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RecentGames", provider: RecentGamesProvider()) { entry in
            RecentGamesView(entry: entry)
                .containerBackground(for: .widget) { Color.black }
        }
        .configurationDisplayName("Recent Games")
        .description("Jump back into the games you played last.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
    }
}

struct RecentGamesEntry: TimelineEntry {
    let date: Date
    let games: [WidgetSnapshot.Game]
}

struct RecentGamesProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecentGamesEntry {
        RecentGamesEntry(date: .now, games: [
            .init(id: "1", name: "Desktop", pcName: "My PC", artFile: nil),
            .init(id: "2", name: "Steam Big Picture", pcName: "My PC", artFile: nil),
        ])
    }

    func getSnapshot(in context: Context, completion: @escaping (RecentGamesEntry) -> Void) {
        let games = WidgetSnapshot.load()?.games ?? []
        completion(games.isEmpty && context.isPreview ? placeholder(in: context) : RecentGamesEntry(date: .now, games: games))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentGamesEntry>) -> Void) {
        // The app reloads the timeline when the games change
        let entry = RecentGamesEntry(date: .now, games: WidgetSnapshot.load()?.games ?? [])
        completion(Timeline(entries: [entry], policy: .never))
    }
}

private let accent = Color(red: 0.95, green: 0.71, blue: 0.33)

struct RecentGamesView: View {
    let entry: RecentGamesEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline:
            LockScreenGame(game: entry.games.first, family: family)
                .widgetURL(entry.games.first.map { WidgetSnapshot.playURL(gameID: $0.id) })
        default:
            homeScreen
        }
    }

    @ViewBuilder
    private var homeScreen: some View {
        if entry.games.isEmpty {
            empty
        } else if family == .systemSmall, let game = entry.games.first {
            SmallGame(game: game)
                .widgetURL(WidgetSnapshot.playURL(gameID: game.id))
        } else {
            medium
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "moon.stars.fill")
                .font(.title2)
                .foregroundStyle(accent)
            Spacer()
            Text("No Games Yet")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Pair a PC in Moonlight to see its games here.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(16)
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Recent Games", systemImage: "moon.stars.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
            HStack(alignment: .top, spacing: 10) {
                ForEach(entry.games.prefix(4)) { game in
                    Link(destination: WidgetSnapshot.playURL(gameID: game.id)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Poster(game: game)
                                .aspectRatio(3 / 4, contentMode: .fit)
                            Text(game.name)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                    }
                }
                ForEach(entry.games.count..<4, id: \.self) { _ in
                    Color.clear.aspectRatio(3 / 4, contentMode: .fit)
                }
            }
        }
        .padding(14)
    }
}

/// The last game played, on the Lock Screen. Tapping it plays the game.
private struct LockScreenGame: View {
    let game: WidgetSnapshot.Game?
    let family: WidgetFamily

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: game == nil ? "moon.stars.fill" : "play.fill")
                    .font(.title2)
                    .widgetAccentable()
            }
            .accessibilityLabel(game.map { Text("Play \($0.name)") } ?? Text("Moonlight"))
        case .accessoryInline:
            if let game {
                Label(game.name, systemImage: "gamecontroller.fill")
            } else {
                Label("Moonlight", systemImage: "moon.stars.fill")
            }
        default:
            HStack(spacing: 8) {
                if let url = WidgetSnapshot.artURL(game?.artFile), let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.desaturated)
                        .scaledToFill()
                        .frame(width: 38, height: 50)
                        .clipShape(.rect(cornerRadius: 6, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Label("Last Played", systemImage: "gamecontroller.fill")
                        .font(.caption2.weight(.semibold))
                        .widgetAccentable()
                    Text(game?.name ?? String(localized: "No Games Yet"))
                        .font(.headline)
                        .lineLimit(1)
                    Text(game?.pcName ?? String(localized: "Pair a PC in Moonlight"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct SmallGame: View {
    let game: WidgetSnapshot.Game

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(game.name)
                .font(.headline)
                .lineLimit(2)
            Label(game.pcName, systemImage: "play.fill")
                .font(.caption)
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        // In the background, so the art can't make the widget's content grow past its edges
        .background {
            Poster(game: game, cornerRadius: 0)
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                }
        }
    }
}

private struct Poster: View {
    let game: WidgetSnapshot.Game
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let url = WidgetSnapshot.artURL(game.artFile), let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(white: 0.16)
                    Image(systemName: "gamecontroller.fill")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
        }
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}
