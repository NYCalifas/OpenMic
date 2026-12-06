import MapKit
import OpenMicCore
import SwiftData
import SwiftUI

/// Where conversations happen. One pin per Place (conversations within ~100 m),
/// smart names (Home, Work, point of interest) that the user can override,
/// zoom-level clustering, time and person filters, and a ranked list view.
struct PlacesView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Query(filter: #Predicate<Conversation> { $0.latitude != nil },
           sort: \Conversation.startedAt, order: .reverse)
    private var storedLocated: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var located: [Conversation] { storedLocated.live }

    @AppStorage(SettingsKey.locationTagging) private var locationOn = false
    @State private var camera: MapCameraPosition = .automatic
    @State private var span: Double = 0.05
    @State private var selected: PlaceSummary?
    @State private var mode = Mode.map
    @State private var period = Period.all
    @State private var person: String?

    enum Mode: String, CaseIterable, Identifiable {
        case map = "Map", list = "List"
        var id: Self { self }
    }

    enum Period: String, CaseIterable, Identifiable {
        case today = "Today", week = "Week", month = "Month", all = "All"
        var id: Self { self }
        var start: Date? {
            let calendar = Calendar.current
            switch self {
            case .today: return calendar.startOfDay(for: .now)
            case .week: return calendar.date(byAdding: .day, value: -7, to: .now)
            case .month: return calendar.date(byAdding: .month, value: -1, to: .now)
            case .all: return nil
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !locationOn {
                    ContentUnavailableView {
                        Label("Places is off", systemImage: "mappin.slash")
                    } description: {
                        Text("Turn on location tagging to see where your conversations happened. Locations stay on this iPhone.")
                    } actions: {
                        Button("Turn On Places") { coordinator.location.enable() }
                            .buttonStyle(.glassProminent)
                    }
                } else if located.isEmpty {
                    ContentUnavailableView("No places yet", systemImage: "map",
                                           description: Text("New conversations will be pinned where they happen."))
                } else {
                    switch mode {
                    case .map: map
                    case .list: ranking
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                if locationOn, !located.isEmpty { filterBar }
            }
            .navigationTitle("Places")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $mode.animation()) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 160)
                }
            }
            .settingsButton()
            .navigationDestination(for: Conversation.self) { ConversationDetailView(conversation: $0) }
            .sheet(item: $selected) { place in
                PlaceSheet(placeID: place.id)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .task(id: located.count) { coordinator.places.refresh(located) }
        }
    }

    // MARK: Filters

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(Period.allCases) { option in
                        Button(option.rawValue) { withAnimation(.snappy) { period = option } }
                            .buttonStyle(.glass)
                            .tint(period == option ? .accentColor : nil)
                            .fontWeight(period == option ? .semibold : .regular)
                    }
                    Menu {
                        Button("Everyone") { person = nil }
                        ForEach(people, id: \.self) { name in
                            Button(name) { person = name }
                        }
                    } label: {
                        Label(person ?? "Everyone", systemImage: "person.2")
                    }
                    .buttonStyle(.glass)
                    .tint(person == nil ? nil : .accentColor)
                }
                .padding(.horizontal)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: Map

    private var map: some View {
        Map(position: $camera) {
            ForEach(clusters) { cluster in
                if cluster.placeIDs.count == 1, let place = summary(cluster.placeIDs[0]) {
                    Annotation(place.name, coordinate: place.coordinate, anchor: .bottom) {
                        Button { selected = place } label: {
                            PlacePin(place: place, maxCount: maxCount, isSelected: selected?.id == place.id)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(place.name), \(place.conversations.count) conversations")
                    }
                    .annotationTitles(.hidden)      // PlacePin draws its own name label
                } else {
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: cluster.latitude, longitude: cluster.longitude)) {
                        Button { zoom(into: cluster) } label: {
                            ClusterBubble(places: cluster.placeIDs.count, conversations: cluster.conversationCount)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(cluster.placeIDs.count) places, \(cluster.conversationCount) conversations. Zoom in.")
                    }
                }
            }
            UserAnnotation()
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            span = max(context.region.span.latitudeDelta, context.region.span.longitudeDelta)
        }
    }

    private func zoom(into cluster: PlaceClusterer.Cluster) {
        let points = cluster.placeIDs.compactMap(summary).map(\.coordinate)
        guard !points.isEmpty else { return }
        let lats = points.map(\.latitude), lons = points.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lons.min()! + lons.max()!) / 2)
        let delta = max(lats.max()! - lats.min()!, lons.max()! - lons.min()!) * 1.6 + 0.004
        withAnimation(.smooth) {
            camera = .region(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: delta, longitudeDelta: delta)))
        }
    }

    // MARK: List

    private var ranking: some View {
        List {
            Section {
                ForEach(Array(summaries.enumerated()), id: \.element.id) { index, place in
                    Button { selected = place } label: {
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            Image(systemName: place.symbol)
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(Color.accentColor.gradient, in: .circle)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(place.name).font(.headline)
                                if let last = place.lastVisit {
                                    Text("Last here \(last.formatted(.relative(presentation: .named)))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(place.conversations.count)").font(.headline.monospacedDigit())
                                Text(place.talkTime.compactDuration).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("Ranked by number of conversations. Places stay on this iPhone.")
            }
        }
    }

    // MARK: Data

    private var filtered: [Conversation] {
        located.filter { conversation in
            if let start = period.start, conversation.startedAt < start { return false }
            if let person, !conversation.speakerNames.values.contains(person) { return false }
            return true
        }
    }

    private var summaries: [PlaceSummary] {
        let book = coordinator.places.book
        let groups = Dictionary(grouping: filtered.filter { $0.placeID != nil }) { book.canonical($0.placeID!) }
        return groups.compactMap { id, conversations in
            guard let record = book.place(id) else { return nil }
            return PlaceSummary(record: record, conversations: conversations)
        }
        .sorted { ($0.conversations.count, $0.lastVisit ?? .distantPast) > ($1.conversations.count, $1.lastVisit ?? .distantPast) }
    }

    private func summary(_ id: UUID) -> PlaceSummary? { summaries.first { $0.id == id } }

    private var clusters: [PlaceClusterer.Cluster] {
        PlaceClusterer.cluster(summaries.map {
            (id: $0.id, latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, count: $0.conversations.count)
        }, cellDegrees: span / 8)
    }

    private var maxCount: Int { summaries.map(\.conversations.count).max() ?? 1 }

    private var people: [String] {
        Set(located.flatMap { $0.speakerNames.values }).filter { $0 != "Me" }.sorted()
    }
}

/// A Place with the conversations currently shown (after filters).
struct PlaceSummary: Identifiable, Hashable {
    let record: PlaceRecord
    let conversations: [Conversation]

    var id: UUID { record.id }
    var name: String { record.name }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: record.latitude, longitude: record.longitude) }
    var lastVisit: Date? { conversations.map(\.startedAt).max() }
    var talkTime: TimeInterval { conversations.reduce(0) { $0 + $1.duration } }
    var symbol: String { record.kind?.symbol ?? "mappin" }

    static func == (a: PlaceSummary, b: PlaceSummary) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Pins

private struct PlacePin: View {
    let place: PlaceSummary
    let maxCount: Int
    let isSelected: Bool

    /// Busier places get bigger pins (log scale, so one busy place doesn't dwarf the rest).
    private var scale: CGFloat {
        let ratio = log(Double(place.conversations.count) + 1) / log(Double(max(maxCount, 1)) + 1)
        return 0.85 + 0.45 * ratio
    }

    var body: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: place.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .glassEffect(.regular.tint(isSelected ? .orange : .accentColor).interactive(), in: .circle)
                Text("\(place.conversations.count)")
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(.red, in: .capsule)
                    .offset(x: 8, y: -6)
            }
            .scaleEffect(scale * (isSelected ? 1.12 : 1))
            Text(place.name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .glassEffect(.regular, in: .capsule)
        }
        .animation(.snappy, value: isSelected)
    }
}

private struct ClusterBubble: View {
    let places: Int
    let conversations: Int

    var body: some View {
        VStack(spacing: 0) {
            Text("\(places) places").font(.caption.weight(.semibold))
            Text("\(conversations)").font(.headline.monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(10)
        .frame(minWidth: 64, minHeight: 64)
        .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
    }
}

// MARK: - Place sheet

/// A place's conversations grouped by day, with search, rename, radius, merge and split.
private struct PlaceSheet: View {
    let placeID: UUID
    @Environment(RecordingCoordinator.self) private var coordinator
    @Query(filter: #Predicate<Conversation> { $0.latitude != nil }, sort: \Conversation.startedAt, order: .reverse)
    private var storedLocated: [Conversation]
    /// Skips conversations deleted while on screen (reading one crashes SwiftData).
    private var located: [Conversation] { storedLocated.live }
    @State private var search = ""
    @State private var renaming = false
    @State private var nameDraft = ""

    private var book: PlaceBook { coordinator.places.book }
    private var id: UUID { book.canonical(placeID) }
    private var record: PlaceRecord? { book.place(id) }

    private var here: [Conversation] {
        located.filter { $0.placeID.map(book.canonical) == id }
            .filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.summary.localizedCaseInsensitiveContains(search) }
    }

    private var byDay: [(day: Date, items: [Conversation])] {
        let groups = Dictionary(grouping: here) { Calendar.current.startOfDay(for: $0.startedAt) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!) }
    }

    /// Other places, nearest first (merge and move candidates).
    private var nearby: [PlaceRecord] {
        guard let record else { return [] }
        return book.places.values
            .filter { $0.id != record.id && $0.mergedInto == nil }
            .map { ($0, PlaceBook.distance(record.latitude, record.longitude, $0.latitude, $0.longitude)) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Conversations", value: "\(here.count)")
                    if let last = here.first {
                        LabeledContent("Last here", value: last.startedAt.formatted(.relative(presentation: .named)))
                    }
                    if let auto = record?.autoName, record?.name != auto {
                        LabeledContent("Address", value: auto)
                    }
                }
                ForEach(byDay, id: \.day) { group in
                    Section(LibraryView.dayTitle(group.day)) {
                        ForEach(group.items) { conversation in
                            NavigationLink {
                                ConversationDetailView(conversation: conversation)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(conversation.title).font(.headline)
                                    Text(conversation.startedAt.formatted(date: .omitted, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .contextMenu {
                                Button("Move to a New Place", systemImage: "mappin.and.ellipse") {
                                    coordinator.places.splitOff(conversation, conversations: located)
                                }
                                if !nearby.isEmpty {
                                    Menu("Move to…", systemImage: "arrow.right.circle") {
                                        ForEach(nearby) { other in
                                            Button(other.name) {
                                                coordinator.places.move(conversation, to: other.id, conversations: located)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if !search.isEmpty, here.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search conversations here")
            .navigationTitle(record?.name ?? "Place")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { placeMenu }
            }
            .alert("Name this place", isPresented: $renaming) {
                TextField("Name", text: $nameDraft)
                Button("Save") { coordinator.places.rename(id, to: nameDraft, conversations: located) }
                if record?.customName != nil {
                    Button("Use Automatic Name") { coordinator.places.rename(id, to: nil, conversations: located) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your name is used for every conversation here, on this iPhone only.")
            }
        }
    }

    private var placeMenu: some View {
        Menu {
            Button("Rename", systemImage: "pencil") {
                nameDraft = record?.customName ?? record?.name ?? ""
                renaming = true
            }
            Menu("Area Size", systemImage: "circle.dashed") {
                Picker("Area Size", selection: Binding(
                    get: { record?.radius ?? PlaceBook.defaultRadius },
                    set: { coordinator.places.setRadius(id, meters: $0, conversations: located) })) {
                    Text("Tight (25 m)").tag(25.0)
                    Text("Small (50 m)").tag(50.0)
                    Text("Normal (100 m)").tag(100.0)
                    Text("Large (250 m)").tag(250.0)
                    Text("Area (500 m)").tag(500.0)
                }
            }
            if !nearby.isEmpty {
                Menu("Merge Into…", systemImage: "arrow.triangle.merge") {
                    ForEach(nearby) { other in
                        Button(other.name) { coordinator.places.merge(id, into: other.id, conversations: located) }
                    }
                }
            }
        } label: {
            Label("Place Options", systemImage: "ellipsis")
        }
    }
}
