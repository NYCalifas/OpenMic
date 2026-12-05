import Foundation

/// What a place is, inferred from when conversations happen there.
public enum PlaceKind: String, Codable, Sendable, CaseIterable {
    case home, work, gym

    public var title: String {
        switch self {
        case .home: "Home"
        case .work: "Work"
        case .gym: "Gym"
        }
    }

    public var symbol: String {
        switch self {
        case .home: "house.fill"
        case .work: "briefcase.fill"
        case .gym: "figure.run"
        }
    }
}

/// A place the user talks at. Conversations within `radius` of it belong to it.
public struct PlaceRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var latitude: Double
    public var longitude: Double
    /// Meters. The user can tighten it to split two shops in one building.
    public var radius: Double
    /// Reverse-geocoded name (point of interest or address).
    public var autoName: String?
    /// Set by the user. Always wins.
    public var customName: String?
    /// Inferred from visit patterns (Home, Work, Gym).
    public var kind: PlaceKind?
    /// Merged by the user into another place.
    public var mergedInto: UUID?

    public init(id: UUID = UUID(), latitude: Double, longitude: Double, radius: Double = PlaceBook.defaultRadius,
                autoName: String? = nil, customName: String? = nil, kind: PlaceKind? = nil, mergedInto: UUID? = nil) {
        self.id = id
        self.latitude = latitude
        self.longitude = longitude
        self.radius = radius
        self.autoName = autoName
        self.customName = customName
        self.kind = kind
        self.mergedInto = mergedInto
    }

    /// Custom name > inferred Home/Work/Gym > geocoded name.
    public var name: String {
        if let customName, !customName.isEmpty { return customName }
        if let kind { return kind.title }
        return autoName ?? "Unnamed place"
    }
}

/// A conversation as the place book sees it.
public struct PlaceVisit: Sendable, Equatable {
    public var conversationID: UUID
    public var latitude: Double
    public var longitude: Double
    public var start: Date
    public var duration: TimeInterval
    public var geocodedName: String?

    public init(conversationID: UUID, latitude: Double, longitude: Double, start: Date,
                duration: TimeInterval, geocodedName: String? = nil) {
        self.conversationID = conversationID
        self.latitude = latitude
        self.longitude = longitude
        self.start = start
        self.duration = duration
        self.geocodedName = geocodedName
    }
}

/// On-device registry of places: groups nearby conversations into one place,
/// names it smartly, and remembers the user's renames, merges and splits.
public struct PlaceBook: Codable, Equatable, Sendable {
    public static let defaultRadius: Double = 100

    public private(set) var places: [UUID: PlaceRecord] = [:]
    /// Conversations the user moved by hand (split): conversation → place.
    public private(set) var pinned: [UUID: UUID] = [:]

    public init() {}

    public func place(_ id: UUID) -> PlaceRecord? { places[id] }

    /// Follows merges to the place that's shown.
    public func canonical(_ id: UUID) -> UUID {
        var current = id
        var seen: Set<UUID> = []
        while let next = places[current]?.mergedInto, seen.insert(current).inserted { current = next }
        return current
    }

    /// Assigns every visit to a place (creating places as needed), infers Home/Work/Gym,
    /// drops empty unnamed places, and returns conversation → place id.
    @discardableResult
    public mutating func resolve(_ visits: [PlaceVisit], calendar: Calendar = .current) -> [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        var rawUsed: Set<UUID> = []
        for visit in visits.sorted(by: { $0.start < $1.start }) {
            if let pin = pinned[visit.conversationID], places[pin] != nil {
                rawUsed.insert(pin)
                result[visit.conversationID] = canonical(pin)
                continue
            }
            let id = nearest(to: visit) ?? create(for: visit)
            rawUsed.insert(id)
            result[visit.conversationID] = canonical(id)
        }
        for (id, record) in places where record.autoName == nil {
            let name = visits.first { result[$0.conversationID] == id && $0.geocodedName != nil }?.geocodedName
            places[id]?.autoName = name
        }
        inferKinds(visits, assignments: result, calendar: calendar)
        // Forget empty places, unless the user named or merged them (they still attract nearby talk).
        let used = rawUsed.union(result.values)
        places = places.filter { used.contains($0.key) || $0.value.customName != nil || $0.value.mergedInto != nil }
        return result
    }

    // MARK: User edits

    public mutating func rename(_ id: UUID, to name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        places[canonical(id)]?.customName = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    public mutating func setRadius(_ id: UUID, meters: Double) {
        places[canonical(id)]?.radius = min(max(meters, 25), 1_000)
    }

    /// Merges `source` into `target`; conversations at either show under `target`.
    public mutating func merge(_ source: UUID, into target: UUID) {
        let from = canonical(source), to = canonical(target)
        guard from != to, places[to] != nil else { return }
        places[from]?.mergedInto = to
        if places[to]?.customName == nil, let name = places[from]?.customName { places[to]?.customName = name }
    }

    /// Splits one conversation off into its own new place (two shops in one building).
    @discardableResult
    public mutating func split(_ visit: PlaceVisit, name: String? = nil) -> UUID {
        let record = PlaceRecord(latitude: visit.latitude, longitude: visit.longitude, radius: 25,
                                 autoName: visit.geocodedName, customName: name)
        places[record.id] = record
        pinned[visit.conversationID] = record.id
        return record.id
    }

    /// Moves a conversation to an existing place.
    public mutating func move(_ conversationID: UUID, to place: UUID) {
        pinned[conversationID] = canonical(place)
    }

    // MARK: Matching

    private func nearest(to visit: PlaceVisit) -> UUID? {
        var best: (UUID, Double)?
        for (id, record) in places {
            let meters = Self.distance(record.latitude, record.longitude, visit.latitude, visit.longitude)
            guard meters <= record.radius else { continue }
            if meters < (best?.1 ?? .infinity) { best = (id, meters) }
        }
        return best?.0
    }

    private mutating func create(for visit: PlaceVisit) -> UUID {
        let record = PlaceRecord(latitude: visit.latitude, longitude: visit.longitude, autoName: visit.geocodedName)
        places[record.id] = record
        return record.id
    }

    /// Great-circle distance in meters (haversine).
    public static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let radians = Double.pi / 180
        let dLat = (lat2 - lat1) * radians, dLon = (lon2 - lon1) * radians
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * radians) * cos(lat2 * radians) * sin(dLon / 2) * sin(dLon / 2)
        return 6_371_000 * 2 * atan2(sqrt(a), sqrt(1 - a))
    }

    // MARK: Smart naming

    /// Home: most evening/night/weekend talk. Work: most weekday 9–6 talk.
    /// Gym: the geocoded name says so. Needs a few visits before guessing.
    mutating func inferKinds(_ visits: [PlaceVisit], assignments: [UUID: UUID], calendar: Calendar) {
        var home: [UUID: Double] = [:], work: [UUID: Double] = [:], count: [UUID: Int] = [:]
        for visit in visits {
            guard let place = assignments[visit.conversationID] else { continue }
            count[place, default: 0] += 1
            let hour = calendar.component(.hour, from: visit.start)
            let weekend = calendar.isDateInWeekend(visit.start)
            let weight = max(visit.duration, 60)
            if weekend || hour >= 19 || hour < 7 { home[place, default: 0] += weight }
            if !weekend && (9..<18).contains(hour) { work[place, default: 0] += weight }
        }
        for id in places.keys { places[id]?.kind = nil }
        let minimumVisits = 4
        let homeID = home.filter { (count[$0.key] ?? 0) >= minimumVisits }.max { $0.value < $1.value }?.key
        let workID = work.filter { (count[$0.key] ?? 0) >= minimumVisits && $0.key != homeID }.max { $0.value < $1.value }?.key
        if let homeID { places[homeID]?.kind = .home }
        if let workID { places[workID]?.kind = .work }
        for (id, record) in places where record.kind == nil {
            let name = record.autoName?.lowercased() ?? ""
            if ["gym", "fitness", "crossfit", "yoga", "climbing"].contains(where: name.contains) { places[id]?.kind = .gym }
        }
    }
}

/// Zoom-level grouping of places so the map stays readable ("3 places · 87").
public enum PlaceClusterer {
    public struct Cluster: Identifiable, Equatable, Sendable {
        public var id: String { placeIDs.map(\.uuidString).sorted().joined(separator: "|") }
        public var placeIDs: [UUID]
        public var latitude: Double
        public var longitude: Double
        public var conversationCount: Int
    }

    /// Greedy clustering: places closer than `cellDegrees` (≈ 1/8 of the visible span) join.
    public static func cluster(_ points: [(id: UUID, latitude: Double, longitude: Double, count: Int)],
                               cellDegrees: Double) -> [Cluster] {
        var clusters: [Cluster] = []
        for point in points.sorted(by: { $0.count > $1.count }) {
            if let index = clusters.firstIndex(where: {
                abs($0.latitude - point.latitude) < cellDegrees && abs($0.longitude - point.longitude) < cellDegrees
            }) {
                clusters[index].placeIDs.append(point.id)
                clusters[index].conversationCount += point.count
            } else {
                clusters.append(Cluster(placeIDs: [point.id], latitude: point.latitude,
                                        longitude: point.longitude, conversationCount: point.count))
            }
        }
        return clusters
    }
}
