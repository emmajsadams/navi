import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var access: UNAuthorizationStatus?
    @State private var testSent = false
    @State private var confirmSignOut = false
    @State private var signingOut = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Reminders")
            PanelBox {
                if store.isDemo { line("Sample data has no reminders") {} }
                else if access == .denied {
                    line("Notifications are off, so reminders won't appear") {
                        Button("Open System Settings") { openURL(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) }
                    }
                } else if access == .notDetermined {
                    line("Reminders need your permission") { Button("Allow Notifications") { Task { await Notifications.shared.requestAccess(); await store.syncReminders(); await check() } } }
                } else {
                    line("Tasks with a reminder ahead") { Text("\(store.reminderCount)").foregroundStyle(Color.inkQuiet) }
                    Hairline()
                    line("Check that notifications work") {
                        Button(testSent ? "Sent. It arrives in 5 seconds" : "Send a Test") { Task { testSent = await store.attempt(report: { problem = $0 }) { try await Notifications.shared.sendTest() } } }.disabled(testSent)
                    }
                }
            }
            Text("Navi syncs every 5 minutes while it is in the menu bar. A reminder it already knows about goes off even without a connection.")
                .font(.caption).foregroundStyle(Color.inkQuiet).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4).padding(.bottom, 10)
            SectionTitle("Connection")
            PanelBox {
                line("Server") { Text(store.isDemo ? "Sample data" : store.connection?.url.host() ?? "Not signed in").foregroundStyle(Color.inkQuiet).textSelection(.enabled) }
                Hairline()
                line("Last synced") {
                    Text(store.lastSync?.formatted(.relative(presentation: .named)) ?? "Never").foregroundStyle(Color.inkQuiet)
                    Button("Sync Now") { Task { await store.refresh() } }.disabled(!store.isConnected)
                }
                if let problem = store.syncProblem { Hairline(); Notice(text: problem, icon: "wifi.exclamationmark"); if store.needsSignIn { SignInButton().padding([.horizontal, .bottom], 12) } }
                if store.isConnected { Hairline(); line("Sign out of Navi on this Mac") { Button(signingOut ? "Signing Out…" : "Sign Out…") { confirmSignOut = true }.disabled(signingOut || store.isSigningIn) } }
            }
        }
        .padding(20).frame(width: 500).background(Color.paper).foregroundStyle(Color.ink)
        .task { await check() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await check(); await store.syncReminders() } }
        .confirmationDialog("Sign out of Navi on this Mac?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { signingOut = true; Task { await AppModel.shared.signOut(); signingOut = false; problem = store.failure; store.failure = nil } }
        } message: { Text(Connection.signOutMessage(store.connection)) }
        .modifier(FailureAlert(text: $problem))
    }
    private func line(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack { Text(title); Spacer(minLength: 16); control() }.padding(.horizontal, 12).frame(minHeight: 40)
    }
    private func check() async { access = await Notifications.shared.status() }
}
