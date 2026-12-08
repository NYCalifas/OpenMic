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
                Circle().fill(context.state.isListening ? .green : .orange).frame(width: 8, height: 8)
            } compactTrailing: {
                Image(systemName: context.state.mic == "AirPods" ? "airpodspro" : "iphone")
                    .foregroundStyle(.secondary)
            } minimal: {
                Image(systemName: context.state.mic == "AirPods" ? "airpodspro" : "iphone")
            }
            .keylineTint(.green)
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
        }
    }
}

/// iPhone | AirPods | pause: the same three buttons on the Lock Screen and island.
private struct MicButtons: View {
    let state: ListeningActivityAttributes.ContentState
    var body: some View {
        HStack(spacing: 8) {
            micButton("iPhone", symbol: "iphone")
            micButton("AirPods", symbol: "airpodspro")
                .disabled(!state.airPodsAvailable)
                .opacity(state.airPodsAvailable ? 1 : 0.45)
            Button(intent: SetListeningIntent(listening: !state.isListening)) {
                Image(systemName: state.isListening ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .background(.white.opacity(0.16), in: Circle())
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
