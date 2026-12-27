import SwiftUI

/// The menu bar's small window: type a task, press Return, carry on.
struct QuickAddView: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var added: String?
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var edit = model.quickAdd
        VStack(alignment: .leading, spacing: 12) {
            if store.isConnected {
                PanelBox {
                    TextField("What needs doing?", text: $edit.draft.title).textFieldStyle(.plain).font(.title3).focused($focused).onSubmit(add).padding(12).accessibilityIdentifier("quick-title")
                }
                HStack {
                    Picker("Due", selection: Binding { day(edit.draft.dueDate) } set: { edit.draft.dueDate = $0 }) {
                        Text("Today").tag(String?.some(Day.string(Date())))
                        Text("Tomorrow").tag(String?.some(Day.add(1, to: Day.string(Date()))))
                        Text("No date").tag(String?.none)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    if edit.saving { ProgressView().controlSize(.small) }
                    Button("Add", action: add).buttonStyle(MainButton()).disabled(edit.saving || edit.draft.trimmedTitle.isEmpty)
                }
                if let problem = edit.problem { Text(problem).font(.callout).foregroundStyle(Color.overdue).fixedSize(horizontal: false, vertical: true) }
                else if let added { Label("Added: \(added)", systemImage: "checkmark").font(.callout).foregroundStyle(Color.inkQuiet).lineLimit(1) }
            } else { Text("Connect to Navi first. Open Navi to see how.").fixedSize(horizontal: false, vertical: true) }
            Hairline()
            HStack {
                Button("Open Navi") { openWindow(id: "main"); NSApp.activate() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }.buttonStyle(.plain).foregroundStyle(Color.accent)
        }
        .padding(14).frame(width: 340).background(Color.paper).foregroundStyle(Color.ink)
        .onAppear { focused = true; added = nil }
    }

    /// A day picked before midnight may no longer be today or tomorrow, so it falls back to today.
    private func day(_ due: String?) -> String? {
        let today = Day.string(Date())
        guard let due else { return nil }
        return due == Day.add(1, to: today) ? due : today
    }
    private func add() {
        model.quickAdd.draft.dueDate = day(model.quickAdd.draft.dueDate)
        Task { added = await model.saveQuickAdd(); focused = true }
    }
}
