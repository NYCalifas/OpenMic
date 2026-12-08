import Foundation
import OpenMicCore
import SwiftData
import Testing
@testable import OpenMic

@MainActor
@Suite("PlaceStore")
struct PlaceStoreTests {
    let container = Persistence.inMemory()

    func conversation(_ lat: Double, _ lon: Double, name: String?) -> Conversation {
        let conversation = Conversation(startedAt: .now)
        conversation.latitude = lat
        conversation.longitude = lon
        conversation.placeName = name
        container.mainContext.insert(conversation)
        return conversation
    }

    @Test func groupsNearbyAndRenamesEverywhere() {
        let defaults = UserDefaults(suiteName: "PlaceStoreTests.\(UUID().uuidString)")!
        let store = PlaceStore(defaults: defaults)
        let a = conversation(37.7765, -122.4241, name: "Corner Café")
        let b = conversation(37.7767, -122.4242, name: "12 Hayes St")
        let c = conversation(37.7897, -122.3972, name: "Office")
        let all = [a, b, c]
        store.refresh(all)
        #expect(a.placeID == b.placeID && a.placeID != c.placeID)
        #expect(b.placeName == "Corner Café")
        #expect(b.geocodedName == "12 Hayes St")

        store.rename(a.placeID!, to: "Maya's café", conversations: all)
        #expect([a, b].allSatisfy { $0.placeName == "Maya's café" })
        #expect(c.placeName == "Office")

        // Survives relaunch
        let reloaded = PlaceStore(defaults: defaults)
        #expect(reloaded.book.place(a.placeID!)?.name == "Maya's café")
    }
}
