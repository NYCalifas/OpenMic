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

/// What the card can honestly say. The app re-confirms a listening card every
/// couple of minutes; if it stops (iOS closed the app, an update was lost), iOS
/// marks the card stale and it says "Not confirmed" instead of "Listening".
struct CardLook {
    let state: ListeningActivityAttributes.ContentState
    let unconfirmed: Bool

    init(_ context: ActivityViewContext<ListeningActivityAttributes>) {
        self.init(state: context.state, isStale: context.isStale)
    }

    init(state: ListeningActivityAttributes.ContentState, isStale: Bool) {
        self.state = state
        unconfirmed = isStale && state.isListening
    }

    /// Green "Listening" only for a fresh card from a recording mic.
    var isListening: Bool { state.isListening && !unconfirmed }
    var title: String { isListening ? "Listening" : unconfirmed ? "Not confirmed" : "Paused" }
    var color: Color { isListening ? .green : unconfirmed ? .gray : .orange }
}

struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { context in
            LockScreenView(look: CardLook(context))
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusLabel(look: CardLook(context)).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedText(look: CardLook(context)).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    MicButtons(look: CardLook(context)).padding(.top, 6)
                }
            } compactLeading: {
                if CardLook(context).isListening {
                    Circle().fill(.green).frame(width: 8, height: 8)
                } else {
                    Image(systemName: "pause.fill").foregroundStyle(CardLook(context).color)
                }
            } compactTrailing: {
                if let pausedAt = context.state.pausedAt {
                    PausedTimer(pausedAt: pausedAt).frame(maxWidth: 52)
                } else {
                    Image(systemName: context.state.mic == "AirPods" ? "airpodspro" : "iphone")
                        .foregroundStyle(.secondary)
                }
            } minimal: {
                if CardLook(context).isListening {
                    Image(systemName: context.state.mic == "AirPods" ? "airpodspro" : "iphone")
                } else {
                    Image(systemName: "pause.fill").foregroundStyle(CardLook(context).color)
                }
            }
            .keylineTint(CardLook(context).color)
        }
    }
}

private struct StatusLabel: View {
    let look: CardLook
    private var state: ListeningActivityAttributes.ContentState { look.state }
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(look.color).frame(width: 9, height: 9)
            Text(look.title).font(.headline)
        }
    }
}

private struct ElapsedText: View {
    let look: CardLook
    private var state: ListeningActivityAttributes.ContentState { look.state }
    var body: some View {
        if look.unconfirmed {
            Text("Open to check").font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: 120, alignment: .trailing)
        } else if state.isListening {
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
    let look: CardLook
    private var state: ListeningActivityAttributes.ContentState { look.state }
    var body: some View {
        HStack(spacing: 8) {
            Group {
                micButton("iPhone", symbol: "iphone")
                micButton("AirPods", symbol: "airpodspro")
                    .disabled(!state.airPodsAvailable)
                    .opacity(state.airPodsAvailable ? 1 : 0.45)
            }
            .opacity(look.isListening ? 1 : 0.6)
            Button(intent: SetListeningIntent(listening: !look.isListening)) {
                Image(systemName: look.isListening ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .background(look.isListening ? Color.white.opacity(0.16) : Color.green, in: Circle())
            .accessibilityLabel(look.isListening ? "Pause listening" : "Resume listening")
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
    let look: CardLook
    private var state: ListeningActivityAttributes.ContentState { look.state }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StatusLabel(look: look)
                Text("OpenMic").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                ElapsedText(look: look)
            }
            MicButtons(look: look)
        }
        .foregroundStyle(.white)
    }
}
