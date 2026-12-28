import SwiftUI

struct NoteList: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    @FocusState private var focused: Bool

    var body: some View {
        let shown = store.notes.map(\.id)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if store.notesLoaded || store.notesProblem != nil { PanelBox {
                        if let problem = store.notesProblem { Notice(text: problem, icon: "wifi.exclamationmark") }
                        else if store.notes.isEmpty { Text(model.search.isEmpty ? "No notes yet" : "No note matches “\(model.search)”.").foregroundStyle(Color.inkQuiet).padding(14) }
                        ForEach(Array(store.notes.enumerated()), id: \.element.id) { n, note in
                            if n > 0 || store.notesProblem != nil { Hairline().padding(.leading, 14) }
                            row(note).id(note.id)
                        }
                    } }
                    if store.notesTotal > store.notes.count { Text("Showing \(store.notes.count) of \(store.notesTotal). Search to find the rest.").font(.caption).foregroundStyle(Color.inkQuiet).padding(.leading, 4) }
                }.padding(16)
            }
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(.downArrow) { move(1, in: shown, scroll) }
            .onKeyPress(.upArrow) { move(-1, in: shown, scroll) }
            .onChange(of: model.noteId) { if model.noteId != nil, model.note?.isEditing != true { focused = true } }
        }
        .navigationTitle("Notes")
        .task(id: model.search) {
            if !model.search.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { await store.loadNotes(matching: model.search) }
        }
    }

    private func row(_ note: NoteSummary) -> some View {
        let selected = model.noteId == note.id
        return Button { model.select(note: note.id) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(note.title).fontWeight(.medium).foregroundStyle(Color.ink).lineLimit(1)
                    if model.notes[note.id]?.isChanged == true { Text("Not saved").font(.caption).foregroundStyle(Color.accent) }
                }
                if let preview = note.preview, !preview.isEmpty { Text(preview.replacingOccurrences(of: "\n", with: " ")).font(.callout).foregroundStyle(Color.inkQuiet).lineLimit(2) }
                if let folder = note.folder { Label(folder, systemImage: "folder").font(.caption).foregroundStyle(Color.inkQuiet) }
            }
            .multilineTextAlignment(.leading).padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.selected : .clear).modifier(KeyboardHere(on: selected && focused)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("note-\(note.id)")
    }
    private func move(_ step: Int, in shown: [String], _ scroll: ScrollViewProxy) -> KeyPress.Result {
        guard !shown.isEmpty else { return .ignored }
        let at = model.noteId.flatMap { shown.firstIndex(of: $0) }
        let next = at.map { min(max($0 + step, 0), shown.count - 1) } ?? (step > 0 ? 0 : shown.count - 1)
        model.select(note: shown[next])
        scroll.scrollTo(shown[next])
        return .handled
    }
}

struct NoteDetail: View {
    @Environment(Store.self) private var store
    @Bindable var edit: NoteEdit
    @State private var confirmDiscard = false

    var body: some View {
        Group {
            if let note = edit.note {
                if edit.isEditing {
                    VStack(spacing: 0) {
                        NoteForm(edit: edit)
                        Hairline()
                        HStack {
                            Spacer()
                            Button("Cancel") { if edit.isChanged { confirmDiscard = true } else { edit.revert() } }.disabled(edit.saving)
                            if edit.saving { ProgressView().controlSize(.small) }
                            Button("Save") { Task { _ = await edit.save(to: store) } }.mainButton(!store.needsSignIn).disabled(!edit.canSave)
                        }.padding(12).background(Color.panel)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(note.title).font(.title.bold()).textSelection(.enabled)
                                Spacer()
                                Button("Edit") { edit.isEditing = true }.mainButton(!store.needsSignIn)
                            }
                            MarkdownView(text: note.body)
                        }.padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                    }
                }
            }
            else if let problem = edit.problem { Nothing(title: "Couldn't open this note", detail: problem) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task { await edit.load(from: store) }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) { Button("Discard", role: .destructive) { edit.revert() } }
        .alert("This note was also changed somewhere else", isPresented: Binding { edit.theirs != nil } set: { _ in }, presenting: edit.theirs) { _ in
            Button("Replace it with mine", role: .destructive) { Task { await edit.replaceTheirs(in: store) } }
            Button("Use the other version") { edit.useTheirs() }
            Button("Keep editing", role: .cancel) { edit.theirs = nil }
        } message: { _ in Text("Nothing has been saved. Replacing it discards the other change. Using the other version discards what you typed.") }
        .modifier(FailureAlert(text: Binding { edit.note == nil ? nil : edit.problem } set: { edit.problem = $0 }))
    }
}

struct NewNoteSheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var edit: NoteEdit
    @State private var confirmDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            NoteForm(edit: edit)
            SignInAgain().padding([.horizontal, .bottom], 14)
            Hairline()
            HStack {
                Spacer()
                Button("Cancel") { if edit.isChanged { confirmDiscard = true } else { model.newNote = nil } }.keyboardShortcut(.cancelAction).disabled(edit.saving)
                if edit.saving { ProgressView().controlSize(.small) }
                Button("Save") { Task { await model.saveNewNote() } }.buttonStyle(MainButton()).disabled(!edit.canSave)
            }.padding(14).background(Color.panel)
        }
        .frame(minWidth: 560, minHeight: 420).background(Color.paper).foregroundStyle(Color.ink)
        .interactiveDismissDisabled()
        .confirmationDialog("Discard this note?", isPresented: $confirmDiscard) { Button("Discard", role: .destructive) { model.newNote = nil } }
        .modifier(FailureAlert(text: $edit.problem))
    }
}

private struct NoteForm: View {
    @Bindable var edit: NoteEdit
    @FocusState private var focus: Field?
    private enum Field { case title, text }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Title", text: $edit.title).textFieldStyle(.plain).font(.title2.bold()).padding(.horizontal, 24).padding(.vertical, 16).focused($focus, equals: .title).onSubmit { focus = .text }
            Hairline()
            TextEditor(text: $edit.text).font(.body).lineSpacing(3).scrollContentBackground(.hidden).padding(.horizontal, 19).padding(.vertical, 12).focused($focus, equals: .text).accessibilityLabel("Note text")
        }
        .disabled(edit.saving)
        .onAppear { focus = edit.note == nil ? .title : .text }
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
                case .quote(let t): inline(t).foregroundStyle(Color.inkQuiet).padding(.leading, 12).overlay(alignment: .leading) { Rectangle().fill(Color.line).frame(width: 3) }
                case .code(let t): Text(t).font(.callout.monospaced()).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color.panel, in: .rect(cornerRadius: 8))
                case .paragraph(let t): inline(t)
                case .rule: Hairline()
                }
            }
        }.lineSpacing(3).textSelection(.enabled)
    }
    private func inline(_ t: String) -> Text {
        Text((try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(t))
    }
    private func row(_ depth: Int, @ViewBuilder marker: () -> some View, text: () -> Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { marker().foregroundStyle(Color.inkQuiet); text() }.padding(.leading, CGFloat(depth) * 18)
    }
}
