import SwiftUI

struct RootView: View {
    @Environment(Store.self) private var store
    @State private var tab = "today"
    @State private var opened: NaviTask?

    /// Red is only for overdue tasks and problems.
    init() { let look = UITabBarAppearance()
        for item in [look.stackedLayoutAppearance, look.inlineLayoutAppearance, look.compactInlineLayoutAppearance] {
            for state in [item.normal, item.selected] { state.badgeBackgroundColor = .swipe }
        }
        UITabBar.appearance().standardAppearance = look
        UITabBar.appearance().scrollEdgeAppearance = look }

    var body: some View {
        @Bindable var store = store
        Group {
            if store.isConnected {
                TabView(selection: $tab) {
                    TodayView().tabItem { Label("Today", systemImage: "sun.max") }.tag("today")
                    BrowseView().tabItem { Label("Tasks", systemImage: "checklist") }.tag("tasks")
                    NotesView().tabItem { Label("Notes", systemImage: "note.text") }.tag("notes")
                    MemoryView().tabItem { Label("Memory", systemImage: "brain") }.tag("memory").badge(store.memories?.waiting.count ?? 0)
                    SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }.tag("settings")
                }
            } else {
                NavigationStack { SignInView() }
            }
        }
        .task { await store.syncReminders(); await store.refresh() }
        .onChange(of: store.isConnected) { tab = "today" }
        .onChange(of: store.openedTask, initial: true) { _, id in open(id) }
        .onChange(of: store.tasks) { open(store.openedTask) }
        .onChange(of: store.isEditing) { open(store.openedTask) }
        .onChange(of: opened) { open(store.openedTask) }
        .sheet(item: $opened) { TaskEditor(task: $0) }
        .modifier(FailureAlert(text: Binding { store.isEditing ? nil : store.failure } set: { store.failure = $0 }))
    }

    private func open(_ id: String?) {
        if let id, opened?.id == id { store.openedTask = nil; return } // already on screen
        // Presenting anything over an open editor would close it and lose what was typed, so wait until it is done.
        guard !store.isEditing, opened == nil, let id, let task = store.tasks.first(where: { $0.id == id }) else { return }
        store.openedTask = nil
        opened = task
    }
}

/// Each screen shows its own message. Two alerts sharing one would both try to appear, and the one behind a sheet closes the sheet.
struct FailureAlert: ViewModifier {
    @Binding var text: String?
    func body(content: Content) -> some View {
        content.alert("That didn't work", isPresented: Binding { text != nil } set: { if !$0 { text = nil } }, presenting: text) { _ in
            Button("OK") {}
        } message: { Text($0) }
    }
}
/// For a form with unsaved text: holds back everything the main screen would present until the form closes.
struct Editing: ViewModifier {
    @Environment(Store.self) private var store
    @State private var id = UUID()
    func body(content: Content) -> some View { content.onAppear { store.editors.insert(id) }.onDisappear { store.editors.remove(id) } }
}

/// A list and what it opens: side by side when there is room, as on an open iPhone Duo, one at a time otherwise.
/// The list keeps one NavigationStack throughout. Changing containers as the phone folds, which NavigationSplitView also does, can leave no working back button.
struct Columns<ID: Hashable, Sidebar: View, Detail: View>: View {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var still
    @Binding var open: ID?
    /// With nothing open there is only the list, so it can't be hidden.
    var needsChoice = false
    /// Gets the list's selection when side by side. With one at all, even an empty one, rows don't open in a stack.
    @ViewBuilder let sidebar: (Binding<ID?>?) -> Sidebar
    @ViewBuilder let detail: (ID?) -> Detail
    @State private var listHidden = false

    var body: some View {
        let wide = width == .regular, hidden = wide && listHidden
        let path = wide ? [] : open.map { [$0] } ?? [] // read here, not in the binding below, or going back would change nothing on screen
        GeometryReader { space in
            let side = max(0, min(340, (space.size.width - 1) / 2))
            HStack(spacing: 0) {
                NavigationStack(path: Binding { path } set: { if !wide { open = $0.last } }) {
                    sidebar(wide ? $open : nil)
                        .ignoresSafeArea(.container, edges: wide ? .trailing : []) // the tab bar is beside the other column
                        .navigationDestination(for: ID.self) { detail($0) }
                }
                .frame(width: wide ? side : nil)
                .padding(.leading, hidden ? -side : 0) // moved off the screen, not removed, so it comes back with its search and place
                .accessibilityHidden(hidden)
                if wide {
                    Line(vertical: true).ignoresSafeArea().opacity(hidden ? 0 : 1)
                    NavigationStack {
                        detail(open).toolbar {
                            ToolbarItem(placement: .topBarLeading) { Button(hidden ? "Show list" : "Hide list", systemImage: "sidebar.leading", action: toggleList).disabled(needsChoice && open == nil) }
                        }
                    }
                }
            }
            .ignoresSafeArea(.container, edges: hidden ? .leading : []) // or some of the list stays beside the camera of a phone held sideways
        }
        .onChange(of: open == nil) { _, none in if none { listHidden = false } } // going back to the list, on a closed phone, means it is wanted
    }

    private func toggleList() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) // the search field may be about to go
        withAnimation(still ? nil : .default) { listHidden.toggle() }
    }
}

/// Panels on the app's own background, from docs/design.md. Goes on a List or Form.
struct Panels: ViewModifier {
    func body(content: Content) -> some View { content.scrollContentBackground(.hidden).background(Color(.background)) }
}
extension UIColor {
    /// The accent for light mode, in both modes: iOS puts white on swipe buttons, and tab badges, which the pale dark-mode accent would hide.
    static let swipe = UIColor(resource: .accent).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
}
/// For headings, footers, values and prompts, where the system's own grey is too pale on Navi's background.
extension Text {
    var quiet: Text { foregroundStyle(Color(.secondaryText)) }
}
extension View {
    func panels() -> some View { modifier(Panels()) }
    /// A row's own background replaces the system's highlight, so what is open beside the list has to be marked here.
    func panelRow(selected: Bool = false) -> some View { listRowBackground(Color(selected ? .selected : .panel)).listRowSeparatorTint(Color(.line)) }
}

/// A Divider in Navi's own line colour.
struct Line: View {
    var vertical = false
    var body: some View { Color(.line).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1).accessibilityHidden(true) }
}
/// Like ContentUnavailableView.search, whose text is too pale on Navi's background.
struct NothingFound: View {
    let text: String
    var body: some View { ContentUnavailableView("No results for “\(text)”", systemImage: "magnifyingglass", description: Text("Check the spelling or try other words.").quiet) }
}

/// The wires from the app icon, without its sky.
struct Mark: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 100, y: size.width / 100)
            context.translateBy(x: 0, y: -12)
            for (from, bend, to) in [(28.0, 47.0, 21.0), (46, 66, 39), (64, 86, 58)] {
                var wire = Path()
                wire.move(to: CGPoint(x: 4, y: from))
                wire.addQuadCurve(to: CGPoint(x: 96, y: to), control: CGPoint(x: 50, y: bend))
                context.stroke(wire, with: .color(Color(.wire)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            context.fill(Path(ellipseIn: CGRect(x: 57, y: 44.2, width: 18, height: 18)), with: .color(Color(.accent)))
        }.frame(width: 64, height: 49).accessibilityHidden(true)
    }
}

/// Says plainly when the list may be out of date.
struct SyncProblemRow: View {
    @Environment(Store.self) private var store
    var body: some View {
        if let problem = store.syncProblem {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem)
                    if let at = store.lastSync { Text("Showing tasks from \(at.formatted(.relative(presentation: .named))).").foregroundStyle(Color(.secondaryText)) }
                }.font(.footnote)
            } icon: { Image(systemName: "wifi.exclamationmark").foregroundStyle(Color(.overdue)) }
            .panelRow()
            if store.needsSignIn { SignInButton().panelRow() }
        }
    }
}
