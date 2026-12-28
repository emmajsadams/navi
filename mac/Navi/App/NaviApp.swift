import SwiftUI

@main
struct NaviApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Navi", id: "main") { MainWindow().environment(model).environment(model.store).tint(.accent) }
            .defaultSize(width: 1080, height: 700)
            .commands { NaviCommands(model: model) }
        Settings { SettingsView().environment(model).environment(model.store).tint(.accent) }
        MenuBarExtra { QuickAddView().environment(model).environment(model.store).tint(.accent) } label: { MenuBarLabel(model: model) }
            .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var timer: Timer?
    private var awake: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifications.shared.start()
        let store = AppModel.shared.store
        if store.isDemo, let i = CommandLine.arguments.firstIndex(of: "-appearance"), CommandLine.arguments.count > i + 1 {
            NSApp.appearance = NSAppearance(named: CommandLine.arguments[i + 1] == "dark" ? .darkAqua : .aqua)
        }
        // Without this, macOS may slow the timer down while no window is open. The Mac itself can still sleep.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Keeping reminders up to date")
        // Navi stays in the menu bar with its window closed, so it can keep reminders up to date.
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { _ in Task { @MainActor in await store.refresh() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in Task { @MainActor in await store.refresh() } }
        Task {
            // A Mac connected by an older copy is never asked while signing in, and this copy has its own permission. macOS asks only once.
            if store.isConnected { await Notifications.shared.requestAccess() }
            await store.syncReminders(); await store.refresh()
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) { Task { await AppModel.shared.store.refresh() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let count = AppModel.shared.unsavedCount
        guard count > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = count == 1 ? "You have a change that isn't saved" : "You have \(count) changes that aren't saved"
        alert.informativeText = "Quitting now discards what you typed."
        alert.addButton(withTitle: "Go Back")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn { return .terminateNow }
        AppModel.shared.showUnsaved()
        return .terminateCancel
    }
}

/// Always on screen, so it can open the window when a notification is clicked.
private struct MenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow
    let model: AppModel
    var body: some View {
        Image(.menuBar).accessibilityLabel("Navi")
            .onChange(of: model.store.openedTask, initial: true) { _, id in
                guard id != nil else { return }
                openWindow(id: "main")
                NSApp.activate()
                model.showOpened()
            }
            .onChange(of: model.windowRequests) { openWindow(id: "main") }
            .onChange(of: model.store.tasks) { model.tasksChanged(); model.showOpened() }
            .onChange(of: model.isAdding) { model.showOpened() }
            .onChange(of: model.store.notes) { Task { await model.notesChanged() } }
    }
}

struct NaviCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let model: AppModel

    var body: some Commands {
        let connected = model.store.isConnected, adding = model.isAdding
        CommandGroup(replacing: .newItem) {
            Button("New Task") { show(); model.startTask() }.keyboardShortcut("n").disabled(!connected || adding)
            Button("New Note") { show(); model.startNote() }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!connected || adding)
            Button("New Memory") { show(); model.startMemory() }.keyboardShortcut("n", modifiers: [.command, .option]).disabled(!connected || adding)
        }
        CommandGroup(before: .saveItem) { // keeps Close
            Button("Save") { Task { await model.save() } }.keyboardShortcut("s").disabled(!model.canSave)
        }
        CommandGroup(after: .textEditing) {
            Button("Find") { show(); model.isSearching = true }.keyboardShortcut("f").disabled(!connected || adding)
        }
        SidebarCommands()
        CommandGroup(before: .sidebar) {
            Button("Today") { go(.today) }.keyboardShortcut("1").disabled(!connected || adding)
            Button("Tasks") { go(.all) }.keyboardShortcut("2").disabled(!connected || adding)
            Button("Notes") { go(.notes) }.keyboardShortcut("3").disabled(!connected || adding)
            Button("Memory") { go(.memory) }.keyboardShortcut("4").disabled(!connected || adding)
            Divider()
            Button("Sync Now") { Task { await model.store.refresh(); await model.store.loadNotes(matching: model.place == .notes ? model.search : "") } }.keyboardShortcut("r").disabled(!connected)
            Divider()
        }
        CommandMenu("Task") {
            let task = adding ? nil : model.openTask
            Button("Mark as Done") { if let task { Task { await model.complete(task) } } }.keyboardShortcut("k").disabled(task == nil)
            Button("Move to Tomorrow") { if let task { Task { await model.reschedule(task, to: Day.add(1, to: Day.string(Date()))) } } }.keyboardShortcut("t").disabled(task == nil)
            Divider()
            Button("Move to Trash…") { model.trashing = task }.disabled(task == nil)
        }
        CommandMenu("Note") {
            Button("Edit Note") { model.note?.isEditing = true }.keyboardShortcut("e").disabled(adding || model.place != .notes || model.note?.note == nil || model.note?.isEditing == true)
        }
    }
    private func show() { openWindow(id: "main") }
    private func go(_ place: AppModel.Place) { show(); model.search = ""; model.place = place }
}
