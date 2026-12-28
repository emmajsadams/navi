import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var access: UNAuthorizationStatus?
    @State private var testSent = false
    @State private var confirmSignOut = false
    @State private var signingOut = false

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    SyncProblemRow()
                    Section {
                        if access == .denied {
                            Label("Notifications are off, so reminders won't appear.", systemImage: "bell.slash").foregroundStyle(Color(.overdue))
                            Button("Turn on in iPhone Settings") { openURL(URL(string: UIApplication.openNotificationSettingsURLString)!) }
                        } else if access == .notDetermined {
                            Button("Allow notifications") { Task { await Notifications.shared.requestAccess(); await store.syncReminders(); await check() } }
                        } else {
                            LabeledContent("Tasks with a reminder ahead") { Text("\(store.reminderCount)").quiet }
                            Button(testSent ? "Sent. It arrives in 5 seconds" : "Send a test notification") { Task { testSent = await store.attempt { try await Notifications.shared.sendTest() } } }.disabled(testSent)
                        }
                    } header: { Text("Reminders").quiet } footer: {
                        Text("A reminder made on another device reaches this phone when Navi next syncs: when you open the app, or when iOS lets it refresh in the background. After that it goes off even without a connection.").quiet
                    }
                    Section {
                        LabeledContent("Server") { Text(store.isDemo ? "Sample data" : store.connection?.url.host() ?? "").quiet }
                        LabeledContent("Last synced") { Text(store.lastSync?.formatted(.relative(presentation: .named)) ?? "Never").quiet }
                        Button("Sync now") { Task { await store.refresh() } }
                        Button(signingOut ? "Signing out…" : "Sign out of this phone") { confirmSignOut = true }.disabled(signingOut || store.isSigningIn) // asks first; red is kept for overdue and problems
                    } header: { Text("Connection").quiet }
                }.panelRow()
            }
            .panels()
            .navigationTitle("Settings")
            .confirmationDialog("Sign out of Navi on this phone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { signingOut = true; Task { await store.signOut(); signingOut = false } }
            } message: { Text(Connection.signOutMessage(store.connection)) }
            .task(id: phase) { await check(); await store.syncReminders() }
        }
    }
    private func check() async { access = await Notifications.shared.status() }
}
