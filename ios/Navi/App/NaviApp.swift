import BackgroundTasks
import SwiftUI

@main
struct NaviApp: App {
    static let refreshTask = "com.emmajsadams.navi.refresh"
    @State private var store = Store.shared
    @Environment(\.scenePhase) private var phase

    init() { Notifications.shared.start(); WatchLink.shared.start() }

    var body: some Scene {
        WindowGroup {
            RootView().environment(store).tint(.accentColor)
                .onOpenURL { link in
                    if let connection = Connection(link: link) { store.pendingConnection = connection }
                    else { store.failure = "That is not a valid Navi pairing code. Make a new one with pnpm navi:token pair iphone." }
                }
        }
        .onChange(of: phase) { _, now in
            if now == .active { Task { await store.refresh() } }
            if now == .background, store.isConnected { Self.scheduleRefresh() }
        }
        .backgroundTask(.appRefresh(Self.refreshTask)) {
            await Self.scheduleRefresh()
            await Store.shared.refresh()
        }
    }

    /// Asks iOS to wake the app so new reminders reach the phone. iOS decides when, or whether, that happens.
    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
