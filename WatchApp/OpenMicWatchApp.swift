import SwiftUI

@main
struct OpenMicWatchApp: App {
    @State private var link: WatchLink
    @State private var backup: BackupMic
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let link = WatchLink()
        _link = State(initialValue: link)
        _backup = State(initialValue: BackupMic(link: link))
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                MainView()
            }
            .environment(link)
            .environment(backup)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            link.refresh()
            link.resendUnsentClips()
        }
    }
}
