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
    /// Option C (Javier 2026-12-16): the state in words, on the title line.
    /// Nil when not confirmed (that title already says it).
    var recordingWords: String? { unconfirmed ? nil : (isListening ? "Recording" : "Not recording") }
    /// The Dynamic Island has little room beside the camera: its title is the state itself.
    var islandTitle: String { recordingWords ?? title }
}

struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { context in
            LockScreenView(look: CardLook(context))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)     // fixed-size card: cap very large text
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusLabel(look: CardLook(context), island: true).padding(.leading, 4)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedText(look: CardLook(context)).padding(.trailing, 4)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    MicButtons(look: CardLook(context)).padding(.top, 6)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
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

/// "● Paused · Not recording" on the Lock Screen, one line. In the island,
/// just "● Not recording" (there's no room for both beside the camera).
private struct StatusLabel: View {
    let look: CardLook
    var island = false
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(look.color).frame(width: 9, height: 9)
            if island {
                Text(look.islandTitle).font(.subheadline.weight(.semibold))
            } else {
                Text(look.title).font(.headline)
                if let words = look.recordingWords {
                    Text("· \(words)").font(.subheadline.weight(.semibold)).foregroundStyle(look.color)
                }
            }
        }
        .lineLimit(1)
        // Lock Screen: keep the full line (the app name drops instead). Island: let
        // "Not recording" shrink to fit beside the camera.
        .minimumScaleFactor(island ? 0.6 : 1)
        .fixedSize(horizontal: !island, vertical: false)
        .accessibilityElement(children: .combine)
    }
}

private struct ElapsedText: View {
    let look: CardLook
    private var state: ListeningActivityAttributes.ContentState { look.state }
    var body: some View {
        if look.unconfirmed {
            Text("Open app").font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: 90, alignment: .trailing)
        } else if state.isListening {
            Text(state.since, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)      // timer text fills its frame: keep it at the right edge
                .lineLimit(1).minimumScaleFactor(0.6)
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
            .lineLimit(1).minimumScaleFactor(0.6)
            .accessibilityLabel(Text("Paused for ") + Text(pausedAt, style: .relative))
    }
}

/// iPhone | AirPods | Pause: the same three buttons on the Lock Screen and island.
/// While paused the mic buttons dim (still tappable: they pick the mic for Resume)
/// and Pause turns into a green Resume.
private struct MicButtons: View {
    let look: CardLook
    private var state: ListeningActivityAttributes.ContentState { look.state }
    var body: some View {
        HStack(spacing: 8) {
            // Both mic buttons show their names, or (large text) both show icons only.
            ViewThatFits(in: .horizontal) {
                micButtons(named: true)
                micButtons(named: false)
            }
            .opacity(look.isListening ? 1 : 0.6)
            // Option C: the button says what a tap does.
            Button(intent: SetListeningIntent(listening: !look.isListening)) {
                Label(look.isListening ? "Pause" : "Resume", systemImage: look.isListening ? "pause.fill" : "play.fill")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .foregroundStyle(look.isListening ? Color.white : Color.black)
            }
            .buttonStyle(.plain)
            .background(look.isListening ? Color.white.opacity(0.16) : Color.green, in: Capsule())
            .fixedSize()
            .accessibilityLabel(look.isListening ? "Pause listening" : "Resume listening")
        }
    }

    private func micButtons(named: Bool) -> some View {
        HStack(spacing: 8) {
            micButton("iPhone", symbol: "iphone", named: named)
            micButton("AirPods", symbol: "airpodspro", named: named)
                .disabled(!state.airPodsAvailable)
                .opacity(state.airPodsAvailable ? 1 : (look.isListening ? 0.45 : 0.75))   // paused already dims the row
        }
    }

    private func micButton(_ mic: String, symbol: String, named: Bool) -> some View {
        let selected = state.mic == mic
        return Button(intent: SetMicIntent(mic: mic)) {
            Group {
                if named {
                    Label(mic, systemImage: symbol).lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)   // never "AirP…": keep its full width
                        .padding(.horizontal, 6)
                } else {
                    Image(systemName: symbol).accessibilityLabel(mic).padding(.horizontal, 16)
                }
            }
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
                ViewThatFits(in: .horizontal) {
                    Text("OpenMic").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Color.clear.frame(width: 0, height: 0)       // narrow phone or large text: drop the app name
                }
                Spacer()
                ElapsedText(look: look)
            }
            MicButtons(look: look)
        }
        .foregroundStyle(.white)
    }
}
