import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var access: UNAuthorizationStatus?
    @State private var testSent = false
    @State private var confirmDisconnect = false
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
                line("Server") { Text(store.isDemo ? "Sample data" : store.connection?.url.host() ?? "Not connected").foregroundStyle(Color.inkQuiet).textSelection(.enabled) }
                Hairline()
                line("Last synced") {
                    Text(store.lastSync?.formatted(.relative(presentation: .named)) ?? "Never").foregroundStyle(Color.inkQuiet)
                    Button("Sync Now") { Task { await store.refresh() } }.disabled(!store.isConnected)
                }
                if let problem = store.syncProblem { Hairline(); Notice(text: problem, icon: "wifi.exclamationmark") }
                if store.isConnected, !store.isDemo { Hairline(); line("Remove Navi's data from this Mac") { Button("Disconnect…") { confirmDisconnect = true } } }
            }
        }
        .padding(20).frame(width: 500).background(Color.paper).foregroundStyle(Color.ink)
        .task { await check() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await check(); await store.syncReminders() } }
        .confirmationDialog("Disconnect this Mac?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { AppModel.shared.disconnect(); problem = store.failure; store.failure = nil }
        } message: { Text("This removes the saved tasks, reminders and access token from this Mac, and anything typed but not saved. Your data in Navi stays. To cancel the token itself, run pnpm navi:token revoke on the Mac that runs Navi.") }
        .modifier(FailureAlert(text: $problem))
    }
    private func line(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack { Text(title); Spacer(minLength: 16); control() }.padding(.horizontal, 12).frame(minHeight: 40)
    }
    private func check() async { access = await Notifications.shared.status() }
}

struct ConnectView: View {
    @Environment(Store.self) private var store
    @State private var address = ""
    @State private var token = ""
    @State private var connecting = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Connect to your Navi").font(.title.bold())
                step(1, "Turn on Tailscale on this Mac.")
                step(2, "On the Mac that runs Navi, run this in the Navi folder:")
                Text("pnpm navi:token create mac").font(.callout.monospaced()).textSelection(.enabled).padding(.leading, 28)
                step(3, "Copy everything it prints, then paste it here.")
                Button("Paste") {
                    guard let found = AppModel.connection(in: NSPasteboard.general.string(forType: .string) ?? "") else { problem = "The clipboard doesn't have a Navi address and token. Copy everything the command printed, then try again."; return }
                    address = found.url.absoluteString; token = found.token
                }.padding(.leading, 28)
                PanelBox {
                    TextField("https://…/mcp", text: $address).textFieldStyle(.plain).padding(12).accessibilityLabel("Address")
                    Hairline()
                    SecureField("Token (navi_…)", text: $token).textFieldStyle(.plain).padding(12).accessibilityLabel("Token")
                }
                HStack {
                    Spacer()
                    if connecting { ProgressView().controlSize(.small) }
                    Button("Connect", action: connect).buttonStyle(MainButton()).keyboardShortcut(.defaultAction).disabled(connecting || Connection(address: address, token: token) == nil)
                }
            }.padding(32).frame(maxWidth: 520).frame(maxWidth: .infinity)
        }
        .navigationTitle("Navi")
        .modifier(FailureAlert(text: $problem))
    }
    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { Text("\(n).").bold().frame(width: 20, alignment: .leading); Text(text) }
    }
    private func connect() {
        guard let new = Connection(address: address, token: token) else { return }
        connecting = true
        Task { await store.attempt(report: { problem = $0 }) { try await store.connect(new) }; connecting = false }
    }
}
