import SwiftUI

/// Floating player shown while transcript audio plays (option B): pause/play,
/// who is speaking and when, progress, speed, Keep Playing, and close.
struct PlayerBar: View {
    @Bindable var player: TranscriptPlayer

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button {
                    player.togglePause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                VStack(alignment: .leading, spacing: 1) {
                    Text(player.current?.speaker ?? "")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let start = player.current?.startedAt {
                        Text(start, format: .dateTime.hour().minute().second())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)

                Menu {
                    Picker("Speed", selection: $player.rate) {
                        ForEach(TranscriptPlayer.rates, id: \.self) { Text(Self.label($0)).tag($0) }
                    }
                    Toggle("Keep Playing", systemImage: "text.line.first.and.arrowtriangle.forward",
                           isOn: $player.keepPlaying)
                } label: {
                    Text(Self.label(player.rate))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                }
                .accessibilityLabel("Speed and Keep Playing")

                Button {
                    player.stop()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("Stop")
            }
            ProgressView(value: player.progress)
                .tint(.accentColor)
            if player.keepPlaying {
                Text("Keep Playing is on. Listening resumes when you stop.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Listening is paused while this plays.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    static func label(_ rate: Float) -> String {
        rate == 1 ? "1×" : rate == 2 ? "2×" : "\(rate.formatted())×"
    }
}
