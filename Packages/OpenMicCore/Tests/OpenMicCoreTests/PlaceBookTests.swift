import Foundation
import Testing
@testable import OpenMicCore

@Suite("Places")
struct PlaceBookTests {
    var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    // Wednesday 2027-01-13 00:00 UTC
    let monday = Date(timeIntervalSince1970: 1_799_798_400)

    func visit(_ lat: Double, _ lon: Double, hour: Int = 12, day: Int = 0, name: String? = nil) -> PlaceVisit {
        let start = monday.addingTimeInterval(Double(day) * 86_400 + Double(hour) * 3_600)
        return PlaceVisit(conversationID: UUID(), latitude: lat, longitude: lon, start: start, duration: 600, geocodedName: name)
    }

    @Test func nearbyConversationsShareOnePlace() {
        var book = PlaceBook()
        let a = visit(37.7765, -122.4241, name: "Corner Café")
        let b = visit(37.7769, -122.4243)                     // ~50 m away
        let c = visit(37.7897, -122.3972, name: "Office")     // km away
        let map = book.resolve([a, b, c], calendar: calendar)
        #expect(map[a.conversationID] == map[b.conversationID])
        #expect(map[a.conversationID] != map[c.conversationID])
        #expect(book.places.count == 2)
        #expect(book.place(map[a.conversationID]!)?.name == "Corner Café")
    }

    @Test func customNameWinsAndSurvives() {
        var book = PlaceBook()
        let a = visit(37.7765, -122.4241, name: "123 Main St")
        let id = book.resolve([a], calendar: calendar)[a.conversationID]!
        book.rename(id, to: "Mom's place")
        let again = book.resolve([a], calendar: calendar)[a.conversationID]!
        #expect(again == id)
        #expect(book.place(id)?.name == "Mom's place")
    }

    @Test func infersHomeAndWork() {
        var book = PlaceBook()
        var visits: [PlaceVisit] = []
        for day in 0..<5 {
            visits.append(visit(37.7599, -122.4148, hour: 21, day: day, name: "123 Main St"))   // evenings
            visits.append(visit(37.7897, -122.3972, hour: 11, day: day, name: "500 Market St")) // weekdays
        }
        let map = book.resolve(visits, calendar: calendar)
        #expect(book.place(map[visits[0].conversationID]!)?.name == "Home")
        #expect(book.place(map[visits[1].conversationID]!)?.name == "Work")
    }

    @Test func mergeAndSplit() {
        var book = PlaceBook()
        let a = visit(37.7765, -122.4241, name: "Shop A")
        let b = visit(37.7800, -122.4241, name: "Shop B")      // ~390 m away
        var map = book.resolve([a, b], calendar: calendar)
        book.merge(map[b.conversationID]!, into: map[a.conversationID]!)
        map = book.resolve([a, b], calendar: calendar)
        #expect(map[a.conversationID] == map[b.conversationID])

        let c = visit(37.7766, -122.4241, name: "Shop C")      // same building as A
        map = book.resolve([a, b, c], calendar: calendar)
        #expect(map[c.conversationID] == map[a.conversationID])
        let split = book.split(c, name: "Shop C")
        map = book.resolve([a, b, c], calendar: calendar)
        #expect(map[c.conversationID] == split)
        #expect(map[a.conversationID] != split)
    }

    @Test func tighterRadiusSeparates() {
        var book = PlaceBook()
        let a = visit(37.7765, -122.4241)
        let b = visit(37.7770, -122.4241)                     // ~55 m
        var map = book.resolve([a, b], calendar: calendar)
        #expect(map[a.conversationID] == map[b.conversationID])
        book.setRadius(map[a.conversationID]!, meters: 30)
        map = book.resolve([a, b], calendar: calendar)
        #expect(map[a.conversationID] != map[b.conversationID])
    }

    @Test func clustersWhenZoomedOut() {
        let ids = (0..<3).map { _ in UUID() }
        let points = [(ids[0], 37.776, -122.424, 50), (ids[1], 37.777, -122.425, 30), (ids[2], 40.7, -74.0, 7)]
            .map { (id: $0.0, latitude: $0.1, longitude: $0.2, count: $0.3) }
        let zoomedOut = PlaceClusterer.cluster(points, cellDegrees: 0.05)
        #expect(zoomedOut.count == 2)
        #expect(zoomedOut.first?.conversationCount == 80)
        #expect(PlaceClusterer.cluster(points, cellDegrees: 0.0001).count == 3)
    }

    @Test func distanceIsSane() {
        let meters = PlaceBook.distance(37.7765, -122.4241, 37.7769, -122.4241)
        #expect(abs(meters - 44.5) < 2)
    }
}
