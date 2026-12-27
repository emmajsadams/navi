import SwiftUI
import WatchConnectivity

@main
struct NaviWatchApp: App {
    @State private var store = WatchStore.shared
    @Environment(\.scenePhase) private var phase

    init() {
        Reminders.shared.start()
        if !WatchStore.shared.isDemo { PairedPhone.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            TodayView().environment(store).tint(.accentColor)
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in store.dayMayHaveChanged() }
        }
        .onChange(of: phase, initial: true) { _, now in if now == .active { Task { await store.refresh() } } }
        .backgroundTask(.watchConnectivity) {
            // The phone sent something while the app was closed. Stay awake until it has all arrived and been dealt with.
            for _ in 0..<50 where WCSession.default.activationState != .activated || WCSession.default.hasContentPending { try? await Task.sleep(for: .milliseconds(100)) }
            await MainActor.run {} // lets what just arrived reach the store first
            await Reminders.shared.settle()
        }
    }
}
