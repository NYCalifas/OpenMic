import OpenMicCore
import MapKit
import SwiftData
import SwiftUI

/// Archive of where conversations happened. Conversations at the same place are
/// grouped into one pin with a count (place-level clustering), so the map stays
/// readable after months of use.
struct PlacesView: View {
    @Environment(RecordingCoordinator.self) private var coordinator
    @Query(filter: #Predicate<Conversation> { $0.latitude != nil },
           sort: \Conversation.startedAt, order: .reverse)
    private var located: [Conversation]

    @AppStorage(SettingsKey.locationTagging) private var locationOn = false
    @State private var camera: MapCameraPosition = .automatic
    @State private var selected: Place?

    struct Place: Identifiable, Hashable {
        let id: String
        let name: String
        let coordinate: CLLocationCoordinate2D
        let conversations: [Conversation]

        static func == (a: Place, b: Place) -> Bool { a.id == b.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// Groups by place name, falling back to a ~100 m grid cell.
    private var places: [Place] {
        let groups = Dictionary(grouping: located) { c -> String in
            c.placeName ?? String(format: "%.3f,%.3f", c.latitude ?? 0, c.longitude ?? 0)
        }
        return groups.map { key, items in
            let lat = items.compactMap(\.latitude).reduce(0, +) / Double(items.count)
            let lon = items.compactMap(\.longitude).reduce(0, +) / Double(items.count)
            return Place(id: key, name: items.first?.placeName ?? "Unnamed place",
                         coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                         conversations: items)
        }
        .sorted { $0.conversations.count > $1.conversations.count }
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
                    map
                }
            }
            .navigationTitle("Places")
            .settingsButton()
            .navigationDestination(for: Conversation.self) { ConversationDetailView(conversation: $0) }
            .sheet(item: $selected) { place in
                PlaceSheet(place: place)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
        }
    }

    private var map: some View {
        Map(position: $camera) {
            ForEach(places) { place in
                Annotation(place.name, coordinate: place.coordinate, anchor: .bottom) {
                    Button { selected = place } label: {
                        PlacePin(count: place.conversations.count, isSelected: selected?.id == place.id)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(place.name), \(place.conversations.count) conversations")
                }
            }
            UserAnnotation()
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
    }
}

private struct PlacePin: View {
    let count: Int
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 0) {
            Text("\(count)")
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(.white)
                .frame(minWidth: 34, minHeight: 34)
                .padding(.horizontal, count > 9 ? 6 : 0)
                .glassEffect(.regular.tint(isSelected ? .orange : .accentColor).interactive(), in: .capsule)
            Image(systemName: "triangle.fill")
                .font(.system(size: 9))
                .rotationEffect(.degrees(180))
                .foregroundStyle(isSelected ? .orange : .accentColor)
                .offset(y: -2)
        }
        .scaleEffect(isSelected ? 1.15 : 1)
        .animation(.snappy, value: isSelected)
    }
}

private struct PlaceSheet: View {
    let place: PlacesView.Place

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Conversations", value: "\(place.conversations.count)")
                    if let last = place.conversations.first {
                        LabeledContent("Last here", value: last.startedAt.formatted(.relative(presentation: .named)))
                    }
                }
                Section("Conversations here") {
                    ForEach(place.conversations) { conversation in
                        NavigationLink {
                            ConversationDetailView(conversation: conversation)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(conversation.title).font(.headline)
                                Text(conversation.startedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(place.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
