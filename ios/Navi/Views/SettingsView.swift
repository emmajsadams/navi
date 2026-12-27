import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var access: UNAuthorizationStatus?
    @State private var testSent = false
    @State private var confirmDisconnect = false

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
                        Button("Disconnect this phone") { confirmDisconnect = true } // asks first; red is kept for overdue and problems
                    } header: { Text("Connection").quiet }
                }.panelRow()
            }
            .panels()
            .navigationTitle("Settings")
            .confirmationDialog("Disconnect this phone?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { store.disconnect() }
            } message: { Text("This removes the saved tasks, reminders and access token from this phone. Your data in Navi stays. To cancel the token itself, run pnpm navi:hosted token prod revoke iphone on your computer.") }
            .task(id: phase) { await check(); await store.syncReminders() }
        }
    }
    private func check() async { access = await Notifications.shared.status() }
}

struct ConnectView: View {
    @Environment(Store.self) private var store
    @State private var address = Connection.hosted
    @State private var token = ""
    @State private var connecting = false

    var body: some View {
        Form {
            Group {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        Mark()
                        Text("Connect to your Navi").font(.title2.bold())
                        step(1, "On your computer, run this in the Navi folder:")
                        Text("pnpm navi:hosted token prod pair iphone").font(.callout.monospaced()).textSelection(.enabled).padding(.leading, 28)
                        step(2, "Point this phone's Camera at the code it prints.")
                    }.padding(.vertical, 8)
                }
                Section {
                    TextField("Address", text: $address, prompt: Text("https://…/mcp").quiet).accessibilityLabel("Address").keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Token (navi_…)", text: $token, prompt: Text("Token (navi_…)").quiet).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if connecting { ProgressView() } else { Button("Connect", action: connect).disabled(Connection(address: address, token: token) == nil) }
                } header: { Text("Or enter it by hand").quiet }
            }.panelRow()
        }
        .panels()
        .navigationTitle("Navi")
    }
    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { Text("\(n).").bold().frame(width: 20, alignment: .leading); Text(text) }
    }
    private func connect() {
        guard let new = Connection(address: address, token: token) else { return }
        connecting = true
        Task { await store.attempt { try await store.connect(new) }; connecting = false }
    }
}
