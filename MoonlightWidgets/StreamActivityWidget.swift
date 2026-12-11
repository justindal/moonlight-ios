import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private let accent = Color(red: 0.95, green: 0.71, blue: 0.33)

/// The game streaming in Picture in Picture, on the Lock Screen and in the Dynamic Island.
struct StreamActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StreamActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: "gamecontroller.fill")
                    .font(.title2)
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.gameName)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Streaming from \(context.attributes.pcName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    ElapsedTime(start: context.state.startDate)
                        .font(.subheadline.monospacedDigit())
                    DisconnectButton()
                }
            }
            .padding(16)
            .activityBackgroundTint(.black.opacity(0.75))
            .activitySystemActionForegroundColor(accent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Moonlight", systemImage: "gamecontroller.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedTime(start: context.state.startDate)
                        .font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(context.attributes.gameName)
                                .font(.headline)
                                .lineLimit(1)
                            Text(context.attributes.pcName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        DisconnectButton()
                    }
                }
            } compactLeading: {
                Image(systemName: "gamecontroller.fill")
                    .foregroundStyle(accent)
            } compactTrailing: {
                ElapsedTime(start: context.state.startDate)
                    .font(.caption2.monospacedDigit())
                    .frame(maxWidth: 44)
            } minimal: {
                Image(systemName: "gamecontroller.fill")
                    .foregroundStyle(accent)
            }
            .keylineTint(accent)
        }
    }
}

private struct ElapsedTime: View {
    let start: Date

    var body: some View {
        Text(timerInterval: start...Date.distantFuture, countsDown: false)
            .multilineTextAlignment(.trailing)
    }
}

private struct DisconnectButton: View {
    var body: some View {
        Button(intent: DisconnectStreamIntent()) {
            Label("Disconnect", systemImage: "xmark")
                .font(.caption.weight(.semibold))
        }
        .tint(.red)
    }
}
