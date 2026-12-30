import SwiftUI

/// List and note side by side when there is room, as on an open iPhone Duo; one at a time otherwise.
/// What is open and being edited is kept here, above both, because the columns are rebuilt when the phone folds.
struct NotesView: View {
    @Environment(Store.self) private var store
    @Environment(\.horizontalSizeClass) private var width
    @State private var search = ""
    @State private var openID: String?
    @State private var opened: NoteSummary? // stays after closing, so the note is still there while it slides away
    @State private var note: Note?
    @State private var editor: Editor?
    private struct Editor: Identifiable { let id = UUID(); var note: Note? }

    var body: some View {
        Columns(open: $openID, needsChoice: true) { selection in
            List(selection: selection) {
                if let problem = store.notesProblem { Label(problem, systemImage: "wifi.exclamationmark").font(.footnote).panelRow() }
                ForEach(store.notes) { note in
                    NavigationLink(value: note.id) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(note.title).font(.headline)
                            if let preview = note.preview, !preview.isEmpty { Text(preview.replacingOccurrences(of: "\n", with: " ")).font(.subheadline).foregroundStyle(Color(.secondaryText)).lineLimit(2) }
                            if let folder = note.folder { Text("\(Image(systemName: "folder"))\u{00A0}\(folder)").font(.caption).foregroundStyle(Color(.secondaryText)) }
                        }
                    }
                    .panelRow(selected: width == .regular && note.id == openID)
                }
                if store.notesTotal > store.notes.count { Text("Showing \(store.notes.count) of \(store.notesTotal). Search to find the rest.").font(.footnote).foregroundStyle(Color(.secondaryText)).panelRow() }
            }
            .overlay {
                if store.notesLoaded, store.notes.isEmpty, store.notesProblem == nil {
                    if search.isEmpty { ContentUnavailableView("No notes yet", systemImage: "note.text", description: Text("Add one here, or ask any AI connected to Navi.").quiet) } else { NothingFound(text: search) }
                }
            }
            .panels()
            .navigationTitle("Notes")
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: width == .regular ? .always : .automatic), prompt: "Search notes")
            .task(id: search) {
                if !search.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
                if !Task.isCancelled { await store.loadNotes(matching: search) }
            }
            .refreshable { await store.loadNotes(matching: search) }
            .toolbar { Button("Add note", systemImage: "plus") { editor = Editor() } }
        } detail: { id in
            if let opened, opened.id == id { NoteView(summary: opened, note: $note) { editor = Editor(note: $0) }.id(opened.id) }
            else { ContentUnavailableView("No note open", systemImage: "note.text", description: Text("Choose one from the list.").quiet).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.background)) }
        }
        .onChange(of: openID) { _, id in
            guard let id, id != opened?.id else { return }
            opened = store.notes.first { $0.id == id }
            note = nil
        }
        .sheet(item: $editor) { NoteEditor(note: $0.note) { note = $0 } }
    }
}

private struct NoteView: View {
    @Environment(Store.self) private var store
    let summary: NoteSummary
    @Binding var note: Note?
    let edit: (Note) -> Void
    @State private var problem: String?

    var body: some View {
        ScrollView {
            if let note { MarkdownView(text: note.body).padding().frame(maxWidth: .infinity, alignment: .leading) }
            else if let problem { ContentUnavailableView("Couldn't open this note", systemImage: "wifi.exclamationmark", description: Text(problem).quiet) }
            else { ProgressView().padding(.top, 60) }
        }
        .background(Color(.background))
        .navigationTitle(note?.title ?? summary.title)
        .toolbar { Button("Edit") { if let note { edit(note) } }.disabled(note == nil) }
        .task { await load() }.refreshable { await load(asked: true) }
    }
    /// Also runs on coming back to this screen and when the phone folds. Not reaching Navi then is reported only if there is nothing to show.
    private func load(asked: Bool = false) async {
        do {
            let latest = try await store.note(summary.id)
            guard !Task.isCancelled else { return } // another note may be open by now
            if asked || latest.version >= note?.version ?? 0 { note = latest } // or it was saved while this was loading
            problem = nil
        } catch is CancellationError {} catch {
            if note == nil { problem = error.localizedDescription } else if asked || error as? NaviError != .unreachable { store.failure = error.localizedDescription }
        }
    }
}

private struct NoteEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var note: Note?
    @State private var theirs: Note?
    @State private var tried = false
    let onSave: (Note) -> Void
    @State private var title: String
    @State private var text: String
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var problem: String?
    @State private var requestId = UUID().uuidString

    init(note: Note?, onSave: @escaping (Note) -> Void) {
        _note = State(initialValue: note); self.onSave = onSave
        _title = State(initialValue: note?.title ?? ""); _text = State(initialValue: note?.body ?? "")
    }
    private var changed: Bool { title != (note?.title ?? "") || text != (note?.body ?? "") }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField("Title", text: $title, prompt: Text("Title").quiet).font(.title2.bold()).padding(.horizontal).padding(.vertical, 10)
                Line()
                TextEditor(text: $text).scrollContentBackground(.hidden).padding(.horizontal, 11).accessibilityLabel("Note text")
            }
            .background(Color(.background))
            .navigationTitle(note == nil ? "New note" : "Edit note").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if changed { confirmDiscard = true } else { dismiss() } } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Save", action: save).disabled(!changed || title.trimmingCharacters(in: .whitespaces).isEmpty) }
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) { Button("Discard", role: .destructive) { dismiss() } }
            .interactiveDismissDisabled(changed || saving)
            .alert("This note was also changed somewhere else", isPresented: Binding { theirs != nil } set: { if !$0 { theirs = nil } }, presenting: theirs) { latest in
                Button("Replace it with mine", role: .destructive) { note = latest; save() }
                Button("Use the other version") { onSave(latest); dismiss() }
                Button("Keep editing", role: .cancel) {}
            } message: { _ in Text("Nothing has been saved. Replacing it discards the other change. Using the other version discards what you typed.") }
        }
        .modifier(FailureAlert(text: $problem))
        .modifier(Editing())
    }
    private func save() {
        saving = true
        Task {
            let saved = await store.attempt(report: { problem = $0 }) {
                if let note {
                    do { onSave(try await store.saveNote(note, title: title, body: text)) }
                    catch NaviError.conflict { theirs = try await store.note(note.id); throw CancellationError() }
                } else {
                    let retry = tried
                    tried = true
                    try await store.createNote(title: title, body: text, requestId: requestId, isRetry: retry)
                }
            }
            saving = false
            if saved { dismiss() }
        }
    }
}

private struct MarkdownView: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let t): inline(t).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline).padding(.top, 6).accessibilityAddTraits(.isHeader)
                case .bullet(let depth, let t): row(depth) { Text("•") } text: { inline(t) }
                case .numbered(let depth, let n, let t): row(depth) { Text(n) } text: { inline(t) }
                case .check(let done, let t): row(0) { Image(systemName: done ? "checkmark.square" : "square").accessibilityLabel(done ? "Done" : "Not done") } text: { inline(t) }
                case .quote(let t): inline(t).foregroundStyle(Color(.secondaryText)).padding(.leading, 12).overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 3) }
                case .code(let t): Text(t).font(.callout.monospaced()).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                case .paragraph(let t): inline(t)
                case .rule: Line()
                }
            }
        }.textSelection(.enabled)
    }
    private func inline(_ t: String) -> Text {
        Text((try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(t))
    }
    private func row(_ depth: Int, @ViewBuilder marker: () -> some View, text: () -> Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { marker().foregroundStyle(Color(.secondaryText)); text() }.padding(.leading, CGFloat(depth) * 18)
    }
}
