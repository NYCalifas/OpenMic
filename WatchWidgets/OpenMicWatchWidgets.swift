import OpenMicCore
import SwiftUI
import WidgetKit

/// Complications and the Smart Stack card (mockups W1, W7). They show the last
/// snapshot the Watch app saved; the app reloads them when listening changes.
@main
struct OpenMicWatchWidgets: WidgetBundle {
    var body: some Widget {
        ListeningComplication()
    }
}

struct ListeningEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchSnapshot
}

struct ListeningProvider: TimelineProvider {
    func placeholder(in context: Context) -> ListeningEntry {
        ListeningEntry(date: .now, snapshot: WatchSnapshot(status: .listening, since: .now.addingTimeInterval(-7_920),
                                                           openTodoCount: 3))
    }

    func getSnapshot(in context: Context, completion: @escaping (ListeningEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : ListeningEntry(date: .now, snapshot: WatchSnapshotStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ListeningEntry>) -> Void) {
        // The app reloads on every change; refresh hourly in case it couldn't.
        let entry = ListeningEntry(date: .now, snapshot: WatchSnapshotStore.load())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(3_600))))
    }
}

struct ListeningComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.openmic.watch.listening", provider: ListeningProvider()) { entry in
            ListeningComplicationView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("OpenMic")
        .description("Whether OpenMic is listening, and which mic.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct ListeningComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ListeningEntry

    private var snapshot: WatchSnapshot { entry.snapshot }
    private var tint: Color { snapshot.isListening ? .green : .orange }
    private var symbol: String { snapshot.isListening ? "mic.fill" : "mic.slash.fill" }

    var body: some View {
        switch family {
        case .accessoryCorner:
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .widgetLabel { Text(snapshot.isListening ? "Listening" : snapshot.statusTitle) }
                .accessibilityLabel(snapshot.statusTitle)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: symbol).font(.title3).foregroundStyle(tint)
            }
            .accessibilityLabel(snapshot.statusTitle)
        case .accessoryInline:
            Label(inlineText, systemImage: symbol)
        default:
            rectangular
        }
    }

    private var inlineText: String {
        snapshot.isListening ? "Listening · \(snapshot.mic)" : snapshot.statusTitle
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label("OPENMIC", systemImage: "mic.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
            if snapshot.isListening, let since = snapshot.since {
                HStack(spacing: 4) {
                    Text("Listening ·")
                    Text(since, style: .relative)
                }
                .font(.headline)
                .lineLimit(1)
            } else {
                Text(snapshot.statusTitle).font(.headline)
            }
            Text(detailLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var detailLine: String {
        let todos = snapshot.openTodoCount
        let mic = "\(snapshot.mic) mic"
        return todos > 0 ? "\(mic) · \(todos) to-do\(todos == 1 ? "" : "s")" : mic
    }
}
