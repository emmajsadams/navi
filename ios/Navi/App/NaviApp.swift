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
            // By name: `.accentColor` came out in the system's blue on iOS 26.
            RootView().environment(store).tint(Color(.accent))
                .preferredColorScheme(Self.demoLook)
                .onOpenURL { link in
                    if let connection = Connection(link: link) { store.pendingConnection = connection }
                    else { store.failure = "That is not a valid Navi pairing code. Make a new one with pnpm navi:hosted token prod pair iphone." }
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

    /// "-look dark" or "-look light" with sample data, for tests: simulators often ignore a change of mode. Otherwise the phone's own setting decides.
    static var demoLook: ColorScheme? {
        let words = CommandLine.arguments
        guard words.contains("-demo"), let i = words.firstIndex(of: "-look"), i + 1 < words.count else { return nil }
        return words[i + 1] == "dark" ? .dark : .light
    }

    /// Asks iOS to wake the app so new reminders reach the phone. iOS decides when, or whether, that happens.
    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
