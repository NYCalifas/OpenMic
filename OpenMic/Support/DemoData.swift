import Foundation
import SwiftData

/// Sample day for the Simulator, SwiftUI previews and demos (the Simulator has no
/// real all-day mic, and Apple Intelligence may be unavailable there).
@MainActor
enum DemoData {
    static let previewContainer: ModelContainer = {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try! ModelContainer(for: Conversation.self, TranscriptSegment.self,
                                            MemoryChunk.self, PendingAudio.self,
                                            BatteryTest.self, BatterySample.self, InterruptionEvent.self,
                                            configurations: config)
        seed(into: container.mainContext)
        return container
    }()

    private struct Sample {
        let hour: Int, minute: Int, minutes: Int
        let title: String, summary: String
        let keyPoints: [String], actionItems: [ActionItem], topics: [String]
        let speakers: [String: String]           // diarizer key → name
        let place: (name: String, lat: Double, lon: Double)
        let lines: [(speaker: String, text: String)]
    }

    private static let samples: [Sample] = [
        Sample(hour: 8, minute: 40, minutes: 6,
               title: "Coffee with Maya",
               summary: "Maya said her team moved the product launch to March 14 and recommended the book Four Thousand Weeks. I agreed to send her the onboarding deck.",
               keyPoints: ["Launch moved to March 14", "Book: Four Thousand Weeks"],
               actionItems: [ActionItem(owner: "Me", task: "Send Maya the onboarding deck this afternoon")],
               topics: ["work", "books"],
               speakers: ["1": "Maya", "2": "Me"],
               place: ("Corner Café", 37.7765, -122.4241),
               lines: [("1", "Morning! So we finally moved the launch, it's March 14 now."),
                       ("1", "That gives design two more sprints which honestly we needed."),
                       ("1", "Also you have to read Four Thousand Weeks, it changed how I plan my week."),
                       ("1", "Can you send me the onboarding deck when you get a chance?"),
                       ("2", "Sure, I'll send it this afternoon.")]),
        Sample(hour: 11, minute: 5, minutes: 24,
               title: "Q1 budget review",
               summary: "I reviewed the Q1 budget with Daniel. Cloud spend is 18 percent over plan; Daniel will propose cuts by Friday. Two engineering hires are approved.",
               keyPoints: ["Cloud spend 18% over plan", "Two engineering hires approved", "Vendor contract renews April 1"],
               actionItems: [ActionItem(owner: "Daniel", task: "Propose cloud cost cuts by Friday"),
                             ActionItem(owner: "Me", task: "Review the vendor contract before April 1")],
               topics: ["budget", "hiring"],
               speakers: ["1": "Me", "2": "Daniel"],
               place: ("Office", 37.7897, -122.3972),
               lines: [("1", "Let's start with cloud, we're about eighteen percent over plan this quarter."),
                       ("1", "Daniel, can you put together some proposed cuts by Friday?"),
                       ("2", "Yes, I'll look at reserved instances and the logging pipeline first."),
                       ("1", "Good news is the two engineering roles are approved."),
                       ("1", "And the vendor contract renews April first, I'll review it before then.")]),
        Sample(hour: 15, minute: 30, minutes: 9,
               title: "Dentist appointment call",
               summary: "I rescheduled my dentist cleaning to Tuesday, December 15 at 9:30 AM with Dr. Patel at the Midtown office. The receptionist asked me to bring my new insurance card.",
               keyPoints: ["Dentist: Tue Dec 15, 9:30 AM", "Dr. Patel, Midtown office"],
               actionItems: [ActionItem(owner: "Me", task: "Bring the new insurance card on Dec 15")],
               topics: ["health"],
               speakers: ["1": "Me", "2": "Speaker 2"],
               place: ("Home", 37.7599, -122.4148),
               lines: [("1", "Hi, I need to move my cleaning appointment."),
                       ("2", "We have Tuesday the fifteenth at nine thirty with Doctor Patel at the Midtown office."),
                       ("1", "Perfect, I'll take it."),
                       ("2", "Please bring your new insurance card since your plan changed.")]),
    ]

    static func seed(into context: ModelContext) {
        let embedder = AppleSentenceEmbedding()
        let day = Calendar.current.startOfDay(for: .now)

        for sample in samples {
            let start = Calendar.current.date(bySettingHour: sample.hour, minute: sample.minute, second: 0, of: day)!
            let conversation = Conversation(startedAt: start)
            conversation.endedAt = start.addingTimeInterval(TimeInterval(sample.minutes * 60))
            conversation.title = sample.title
            conversation.summary = sample.summary
            conversation.keyPoints = sample.keyPoints
            conversation.actionItems = sample.actionItems
            conversation.topics = sample.topics
            conversation.speakerNames = sample.speakers.filter { !$0.value.hasPrefix("Speaker") }
            conversation.placeName = sample.place.name
            conversation.latitude = sample.place.lat
            conversation.longitude = sample.place.lon
            conversation.status = .summarized
            context.insert(conversation)

            let step = conversation.duration / Double(sample.lines.count)
            var segments: [TranscriptSegment] = []
            for (i, line) in sample.lines.enumerated() {
                let segment = TranscriptSegment(startedAt: start.addingTimeInterval(step * Double(i)),
                                                endedAt: start.addingTimeInterval(step * Double(i + 1)),
                                                text: line.text,
                                                speakerKey: line.speaker)
                segment.conversation = conversation
                context.insert(segment)
                segments.append(segment)
            }

            for chunk in Chunker.chunks(from: segments, speakerName: conversation.speakerName(for:)) {
                guard let vector = embedder.embed(chunk.text) else { continue }
                let memory = MemoryChunk(startedAt: chunk.start, text: chunk.text,
                                         embedding: vector, embeddingModel: embedder.modelID)
                memory.conversation = conversation
                context.insert(memory)
            }
        }
        UserDefaults.standard.set(true, forKey: SettingsKey.locationTagging)   // show Places with sample data
        try? context.save()
    }
}

extension RecordingCoordinator {
    @MainActor static let preview = RecordingCoordinator(container: DemoData.previewContainer)
}
