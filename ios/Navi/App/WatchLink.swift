import UIKit
import WatchConnectivity

/// Answers the Apple Watch app and tells it when the tasks change.
@MainActor
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()
    private var pushed: WatchSnapshot?

    func start() {
        guard WCSession.isSupported() else { return }
        Store.shared.onChange = { [weak self] in self?.push() }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func push() {
        let session = WCSession.default, snapshot = Store.shared.watchSnapshot.withoutMemories
        guard session.activationState == .activated, session.isWatchAppInstalled, let message = try? WatchMessage.encode(snapshot) else { return }
        // Waits for the watch if it is away, and replaces anything older that is still waiting.
        try? session.updateApplicationContext(message)
        // Faster, but iOS allows only about 50 a day, so it is kept for when the watch face would change.
        let isNews = pushed?.tasks != snapshot.tasks || pushed?.isConnected != snapshot.isConnected
        if isNews, session.isComplicationEnabled, session.remainingComplicationUserInfoTransfers > 0 { session.transferCurrentComplicationUserInfo(message) }
        pushed = snapshot
    }

    private func answer(_ request: WatchRequest) async -> WatchReply {
        // The watch wakes this app in the background. Ask for enough time to finish.
        var time = UIBackgroundTaskIdentifier.invalid
        func end() { UIApplication.shared.endBackgroundTask(time); time = .invalid }
        time = UIApplication.shared.beginBackgroundTask(withName: "watch") { end() } // iOS closes an app that runs over
        defer { end() }
        return await Store.shared.answer(request)
    }

    // WatchConnectivity calls these on a background thread.

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler reply: @escaping ([String: Any]) -> Void) {
        let request = WatchMessage.decode(WatchRequest.self, from: message)
        Task { @MainActor in
            // No answer to something this version doesn't know: the watch reports that itself.
            guard let request, let answer = try? WatchMessage.encode(await self.answer(request)) else { return reply([:]) }
            reply(answer)
        }
    }
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { Task { @MainActor in push() } }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in pushed = nil; push() } }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// The person switched to another watch.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
