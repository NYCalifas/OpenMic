import Foundation
import Observation
import OpenMicCore

/// Owns the on-device PlaceBook: assigns conversations to places, keeps each
/// conversation's shown place name in sync, and saves renames, merges and splits.
@MainActor
@Observable
final class PlaceStore {
    private(set) var book: PlaceBook
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: SettingsKey.placeBook),
           let book = try? JSONDecoder().decode(PlaceBook.self, from: data) {
            self.book = book
        } else {
            self.book = PlaceBook()
        }
    }

    /// Re-groups conversations into places and updates their place ids and names.
    func refresh(_ conversations: [Conversation]) {
        let located = conversations.filter { $0.latitude != nil && $0.longitude != nil }
        for conversation in located where conversation.geocodedName == nil {
            conversation.geocodedName = conversation.placeName   // first run: keep the geocoded name
        }
        let visits = located.map(Self.visit)
        let assignments = book.resolve(visits)
        for conversation in located {
            guard let id = assignments[conversation.id] else { continue }
            if conversation.placeID != id { conversation.placeID = id }
            let name = book.place(id)?.name
            if conversation.placeName != name { conversation.placeName = name }
        }
        save()
    }

    func rename(_ id: UUID, to name: String?, conversations: [Conversation]) {
        book.rename(id, to: name)
        refresh(conversations)
    }

    func setRadius(_ id: UUID, meters: Double, conversations: [Conversation]) {
        book.setRadius(id, meters: meters)
        refresh(conversations)
    }

    func merge(_ source: UUID, into target: UUID, conversations: [Conversation]) {
        book.merge(source, into: target)
        refresh(conversations)
    }

    func splitOff(_ conversation: Conversation, conversations: [Conversation]) {
        guard conversation.latitude != nil else { return }
        book.split(Self.visit(conversation))
        refresh(conversations)
    }

    func move(_ conversation: Conversation, to place: UUID, conversations: [Conversation]) {
        book.move(conversation.id, to: place)
        refresh(conversations)
    }

    private static func visit(_ conversation: Conversation) -> PlaceVisit {
        PlaceVisit(conversationID: conversation.id, latitude: conversation.latitude ?? 0, longitude: conversation.longitude ?? 0,
                   start: conversation.startedAt, duration: conversation.duration, geocodedName: conversation.geocodedName)
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(book), forKey: SettingsKey.placeBook)
    }
}
