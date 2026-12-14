import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct OpenMicWidgets: WidgetBundle {
    var body: some Widget {
        ListeningLiveActivity()
        MicControl()
    }
}

// MARK: Control Center

/// "OpenMic Mic" in Control Center: tap to switch between iPhone and AirPods.
struct MicControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.openmic.mic-control", provider: Provider()) { usingAirPods in
            ControlWidgetToggle("OpenMic Mic", isOn: usingAirPods, action: SetMicControlIntent()) { isOn in
                Label(isOn ? "AirPods" : "iPhone", systemImage: isOn ? "airpodspro" : "iphone")
            }
            .tint(.gray)
        }
        .displayName("OpenMic Microphone")
        .description("Switch listening between the iPhone mic and AirPods.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }
        func currentValue() async throws -> Bool { SharedStore.micChoiceRaw == "AirPods" }
    }
}

// MARK: Live Activity (Lock Screen + Dynamic Island)

struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusLabel(state: context.state).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedText(state: context.state).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    MicButtons(state: context.state).padding(.top, 6)
                }
            } compactLeading: {
                if context.state.isListening {
                    Circle().fill(.green).frame(width: 8, height: 8)
                } else {
                    Image(systemName: "pause.fill").foregroundStyle(.orange)
                }
            } compactTrailing: {
                if let pausedAt = context.state.pausedAt {
                    PausedTimer(pausedAt: pausedAt).frame(maxWidth: 52)
                } else {
                    Image(systemName: context.state.mic == "AirPods" ? "airpodspro" : "iphone")
                        .foregroundStyle(.secondary)
                }
            } minimal: {
                if context.state.isListening {
                    Image(systemName: context.state.mic == "AirPods" ? "airpodspro" : "iphone")
                } else {
                    Image(systemName: "pause.fill").foregroundStyle(.orange)
                }
            }
            .keylineTint(context.state.isListening ? .green : .orange)
        }
    }
}

private struct StatusLabel: View {
    let state: ListeningActivityAttributes.ContentState
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(state.isListening ? .green : .orange).frame(width: 9, height: 9)
            Text(state.isListening ? "Listening" : "Paused").font(.headline)
        }
    }
}

private struct ElapsedText: View {
    let state: ListeningActivityAttributes.ContentState
    var body: some View {
        if state.isListening {
            Text(state.since, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                .frame(maxWidth: 80, alignment: .trailing)
        } else if let pausedAt = state.pausedAt {
            PausedTimer(pausedAt: pausedAt).frame(maxWidth: 80, alignment: .trailing)
        }
    }
}

/// How long the user has been paused, counting up in orange.
private struct PausedTimer: View {
    let pausedAt: Date
    var body: some View {
        Text(pausedAt, style: .timer).monospacedDigit().foregroundStyle(.orange)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(Text("Paused for ") + Text(pausedAt, style: .relative))
    }
}

/// iPhone | AirPods | pause: the same three buttons on the Lock Screen and island.
/// While paused the mic buttons dim (still tappable: they pick the mic for Resume)
/// and pause turns into a green play.
private struct MicButtons: View {
    let state: ListeningActivityAttributes.ContentState
    var body: some View {
        HStack(spacing: 8) {
            Group {
                micButton("iPhone", symbol: "iphone")
                micButton("AirPods", symbol: "airpodspro")
                    .disabled(!state.airPodsAvailable)
                    .opacity(state.airPodsAvailable ? 1 : 0.45)
            }
            .opacity(state.isListening ? 1 : 0.6)
            Button(intent: SetListeningIntent(listening: !state.isListening)) {
                Image(systemName: state.isListening ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .background(state.isListening ? Color.white.opacity(0.16) : Color.green, in: Circle())
            .accessibilityLabel(state.isListening ? "Pause listening" : "Resume listening")
        }
    }

    private func micButton(_ mic: String, symbol: String) -> some View {
        let selected = state.mic == mic
        return Button(intent: SetMicIntent(mic: mic)) {
            Label(mic, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .background(selected ? Color.white.opacity(0.32) : Color.white.opacity(0.12), in: Capsule())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LockScreenView: View {
    let state: ListeningActivityAttributes.ContentState
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StatusLabel(state: state)
                Text("OpenMic").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                ElapsedText(state: state)
            }
            MicButtons(state: state)
        }
        .foregroundStyle(.white)
    }
}
