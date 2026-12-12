import MessageUI
import OpenMicCore
import SwiftData
import SwiftUI
import UIKit

/// From a "Minutes ready" notification: which meeting, and whether to open the email right away.
struct MinutesRequest: Identifiable, Equatable {
    let conversationID: UUID
    let sendNow: Bool
    var id: UUID { conversationID }
}

extension MinutesDocument {
    /// The meeting's minutes as plain values (summary lines become Discussion).
    @MainActor init(_ conversation: Conversation) {
        let discussion = conversation.summaryItems.isEmpty
            ? conversation.summary.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            : conversation.summaryItems.map(\.text)
        self.init(title: conversation.calendarTitle ?? MeetingTitle.bare(conversation.title),   // "Minutes: …", not "Minutes: Meeting: …"
                  start: conversation.calendarStart ?? conversation.startedAt,
                  end: conversation.calendarEnd ?? conversation.endedAt,
                  place: conversation.calendarLocation ?? conversation.placeName,
                  attendees: conversation.calendarAttendees,
                  purpose: conversation.notes(.purpose).first?.text,
                  discussion: discussion,
                  decisions: conversation.notes(.decision).map(\.text),
                  actionItems: conversation.visibleTasks.map { .init(owner: $0.owner, task: $0.task, due: $0.dueDate) },
                  openQuestions: conversation.notes(.openQuestion).map(\.text),
                  nextMeeting: conversation.notes(.nextMeeting).first?.text,
                  transcript: conversation.orderedSegments.map { segment in
                      let name = segment.speakerKey.map(conversation.speakerName(for:)) ?? "Unknown"
                      return "\(name): \(segment.text)"
                  })
    }
}

extension MinutesOptions {
    /// Settings › Meeting Minutes › Include.
    static func current(_ defaults: UserDefaults = .standard) -> MinutesOptions {
        func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        let name = defaults.string(forKey: SettingsKey.ownerName)?.trimmingCharacters(in: .whitespaces) ?? ""
        return MinutesOptions(includeActionsAndDecisions: flag(SettingsKey.minutesIncludeActions, true),
                              includeDiscussion: flag(SettingsKey.minutesIncludeDiscussion, true),
                              useOwnerName: flag(SettingsKey.minutesUseName, true),
                              ownerName: name.isEmpty ? nil : name,
                              includeTranscript: flag(SettingsKey.minutesIncludeTranscript, false))
    }
}

/// Mail's compose sheet, prefilled. The user taps Send (iOS never sends mail silently).
struct MailComposeView: UIViewControllerRepresentable {
    let recipients: [String]
    let subject: String
    let html: String
    let onFinish: (MFMailComposeResult) -> Void

    static var canSendMail: Bool { MFMailComposeViewController.canSendMail() }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        controller.setToRecipients(recipients)
        controller.setSubject(subject)
        controller.setMessageBody(html, isHTML: true)
        return controller
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Delegate { Delegate(onFinish: onFinish) }

    @MainActor
    final class Delegate: NSObject, @preconcurrency MFMailComposeViewControllerDelegate {
        let onFinish: (MFMailComposeResult) -> Void
        init(onFinish: @escaping (MFMailComposeResult) -> Void) { self.onFinish = onFinish }

        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            onFinish(result)
            controller.dismiss(animated: true)
        }
    }
}

/// The ✉︎ action: Mail's compose sheet when Mail is set up, otherwise a mailto: link
/// (another mail app) with the plain-text minutes.
struct EmailMinutesModifier: ViewModifier {
    @Bindable var conversation: Conversation
    @Binding var isPresented: Bool
    @AppStorage(SettingsKey.minutesEmail) private var workEmail = ""
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { isPresented && MailComposeView.canSendMail },
                                        set: { if !$0 { isPresented = false } })) {
                let doc = MinutesDocument(conversation)
                let options = MinutesOptions.current()
                MailComposeView(recipients: recipients, subject: MinutesEmail.subject(doc),
                                html: MinutesEmail.html(doc, options: options)) { result in
                    if result == .sent { conversation.minutesSentAt = .now }
                    isPresented = false
                }
                .ignoresSafeArea()
            }
            .onChange(of: isPresented) { _, presented in
                guard presented, !MailComposeView.canSendMail else { return }
                isPresented = false
                if let url = mailtoURL() { openURL(url) }
            }
    }

    private var recipients: [String] {
        let email = workEmail.trimmingCharacters(in: .whitespaces)
        return email.isEmpty ? [] : [email]
    }

    private func mailtoURL() -> URL? {
        let doc = MinutesDocument(conversation)
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = recipients.first ?? ""
        components.queryItems = [URLQueryItem(name: "subject", value: MinutesEmail.subject(doc)),
                                 URLQueryItem(name: "body", value: MinutesEmail.plainText(doc, options: .current()))]
        return components.url
    }
}

extension View {
    func emailMinutes(_ conversation: Conversation, isPresented: Binding<Bool>) -> some View {
        modifier(EmailMinutesModifier(conversation: conversation, isPresented: isPresented))
    }
}

/// Opened from "Minutes ready": a preview of exactly what will be sent, with Send.
struct MinutesReviewSheet: View {
    let request: MinutesRequest
    @Query private var matches: [Conversation]
    @Environment(\.dismiss) private var dismiss
    @State private var composing = false
    @AppStorage(SettingsKey.minutesEmail) private var workEmail = ""

    init(request: MinutesRequest) {
        self.request = request
        let id = request.conversationID
        _matches = Query(filter: #Predicate<Conversation> { $0.id == id })
    }

    var body: some View {
        NavigationStack {
            Group {
                if let conversation = matches.first, !conversation.isGone {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if !workEmail.isEmpty {
                                Label("To: \(workEmail)", systemImage: "envelope").font(.subheadline).foregroundStyle(.secondary)
                            }
                            Text(MinutesEmail.plainText(MinutesDocument(conversation), options: .current()))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding()
                    }
                    .emailMinutes(conversation, isPresented: $composing)
                    .onChange(of: conversation.minutesSentAt) { _, sent in if sent != nil { dismiss() } }
                } else {
                    ContentUnavailableView("Meeting not found", systemImage: "doc.questionmark")
                }
            }
            .navigationTitle("Meeting Minutes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not Now", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send", systemImage: "paperplane") { composing = true }
                        .disabled(matches.first == nil)
                }
            }
            .task {
                if request.sendNow {
                    try? await Task.sleep(for: .milliseconds(400))   // let the sheet settle first
                    composing = true
                }
            }
        }
    }
}

/// Settings › Meeting Minutes.
struct MeetingMinutesSettingsView: View {
    @AppStorage(SettingsKey.minutesEmail) private var email = ""
    @AppStorage(SettingsKey.minutesSendMode) private var mode: MinutesSendMode = .ask
    @AppStorage(SettingsKey.minutesOnlyCalendar) private var onlyCalendar = true
    @AppStorage(SettingsKey.minutesIncludeActions) private var actions = true
    @AppStorage(SettingsKey.minutesIncludeDiscussion) private var discussion = true
    @AppStorage(SettingsKey.minutesUseName) private var useName = true
    @AppStorage(SettingsKey.minutesIncludeTranscript) private var transcript = false
    @AppStorage(SettingsKey.ownerName) private var ownerName = ""
    @AppStorage(SettingsKey.calendarMeetings) private var calendarOn = false

    var body: some View {
        Form {
            Section {
                TextField("Work email", text: $email, prompt: Text("you@yourcompany.com"))
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Send to")
            } footer: {
                Text("Any address works: Microsoft 365, Gmail or other.")
            }
            Section {
                Picker("When minutes are ready", selection: $mode) {
                    ForEach(MinutesSendMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Only meetings on my calendar", isOn: $onlyCalendar)
                LabeledContent("Auto-send", value: "Coming later")
                    .foregroundStyle(.secondary)
            } header: {
                Text("When minutes are ready")
            } footer: {
                if onlyCalendar && !calendarOn {
                    Text("Turn on Settings › Summaries › Use Calendar to spot meetings, or no meeting will match.")
                } else {
                    Text("""
                        Ask shows a notification with Send, Review First and Not Now. Send opens a ready-to-send email; \
                        iOS doesn't let apps send mail without you. You can always tap ✉︎ on any meeting.
                        """)
                }
            }
            Section {
                Toggle("Action items and decisions", isOn: $actions)
                Toggle("Discussion", isOn: $discussion)
                Toggle("Use my name instead of \"you\"", isOn: $useName)
                    .disabled(ownerName.trimmingCharacters(in: .whitespaces).isEmpty)
                Toggle("Full transcript", isOn: $transcript)
            } header: {
                Text("Include")
            } footer: {
                if ownerName.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("Add your first name in Settings › Your Voice to use it in minutes.")
                } else {
                    Text("Minutes leave your iPhone only when you send them.")
                }
            }
        }
        .navigationTitle("Meeting Minutes")
    }
}
