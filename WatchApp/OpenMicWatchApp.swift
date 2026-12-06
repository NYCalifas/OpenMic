import SwiftUI

@main
struct OpenMicWatchApp: App {
    @State private var link = WatchLink()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                MainView()
            }
            .environment(link)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { link.refresh() }
        }
    }
}
