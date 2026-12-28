import SwiftUI

/// What every AI connected to Navi knows about the owner: suggestions waiting for a yes or no, what is kept, and what was forgotten.
struct MemoryList: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    @FocusState private var focused: Bool

    var body: some View {
        let lists = store.memories ?? Memories()
        let waiting = lists.waiting.filter(matches), kept = lists.kept.filter(matches), forgotten = lists.forgotten.filter(matches)
        let shown = (waiting + kept + forgotten).map(\.id)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let problem = store.memoriesProblem { PanelBox { Notice(text: problem, icon: "wifi.exclamationmark") } } // the sidebar has the button for signing in again
                    if !waiting.isEmpty { group("Waiting for you (\(waiting.count))", waiting, note: "No AI sees these until you keep them.") }
                    if !kept.isEmpty { group("About you", kept, note: "Every AI you connect reads these. For anything longer, make a note.") }
                    if !forgotten.isEmpty { group("Forgotten", forgotten, note: "No AI sees these.") }
                    if shown.isEmpty, store.memories != nil { PanelBox { Text(model.search.isEmpty ? "Nothing remembered yet" : "No memory matches “\(model.search)”.").foregroundStyle(Color.inkQuiet).padding(14) } }
                }.padding(16)
            }
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(.downArrow) { move(1, in: shown, scroll) }
            .onKeyPress(.upArrow) { move(-1, in: shown, scroll) }
        }
        .navigationTitle("Memory")
        .task { await store.loadMemories() }
    }
    private func matches(_ memory: Memory) -> Bool { model.search.isEmpty || memory.text.localizedStandardContains(model.search) }

    private func group(_ title: String, _ memories: [Memory], note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(title)
            PanelBox {
                ForEach(Array(memories.enumerated()), id: \.element.id) { n, memory in
                    if n > 0 { Hairline().padding(.leading, 14) }
                    row(memory).id(memory.id)
                }
            }
            Text(note).font(.caption).foregroundStyle(Color.inkQuiet).padding(.leading, 4)
        }
    }
    private func row(_ memory: Memory) -> some View {
        let selected = model.memory?.id == memory.id
        return Button { model.select(memory: memory.id); focused = true } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(memory.text).foregroundStyle(Color.ink)
                Text(memory.checkAgain ? "Still true? \(memory.lastConfirmed)" : memory.source).font(.caption).foregroundStyle(Color.inkQuiet)
            }
            .multilineTextAlignment(.leading).padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.selected : .clear).modifier(KeyboardHere(on: selected && focused)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("memory-\(memory.id)")
    }
    private func move(_ step: Int, in shown: [String], _ scroll: ScrollViewProxy) -> KeyPress.Result {
        guard !shown.isEmpty else { return .ignored }
        let at = model.memory.flatMap { shown.firstIndex(of: $0.id) }
        let next = at.map { min(max($0 + step, 0), shown.count - 1) } ?? (step > 0 ? 0 : shown.count - 1)
        model.select(memory: shown[next])
        scroll.scrollTo(shown[next])
        return .handled
    }
}

struct MemoryDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(Store.self) private var store
    let memory: Memory
    @State private var working = false
    @State private var confirmDelete = false

    var body: some View {
        let isWaiting = store.memories?.waiting.contains { $0.id == memory.id } == true
        let isForgotten = store.memories?.forgotten.contains { $0.id == memory.id } == true
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(memory.text).font(.title2.weight(.medium)).textSelection(.enabled)
                if let old = memory.replaces { Text("Replaces “\(old.text)”") }
                if let quote = memory.quote { Text("You said: “\(quote)”").textSelection(.enabled) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(memory.source)
                    if memory.mayChange { Text(isWaiting ? "This can change, so Navi will ask you to check it after six months." : "This can change. \(memory.lastConfirmed).") }
                    if isWaiting { Text("No AI sees this until you keep it.") }
                    if isForgotten { Text(memory.wasKept == false ? "You discarded this suggestion." : "Forgotten. No AI sees this.") }
                }.font(.callout).foregroundStyle(Color.inkQuiet)
                HStack(spacing: 10) {
                    if isWaiting {
                        Button("Keep") { change { try await store.keep(memory) } }.mainButton(!store.needsSignIn)
                        Button("Edit") { model.startMemory(memory, isWaiting: true) }
                        Button("Discard") { change { try await store.forget(memory) } }
                    } else if isForgotten {
                        Button("Restore") { change { try await store.restore(memory) } }.mainButton(!store.needsSignIn)
                        Button("Delete for Good…") { confirmDelete = true }
                    } else {
                        if memory.checkAgain { Button("Still True") { change { try await store.keep(memory) } }.mainButton(!store.needsSignIn) }
                        Button("Edit") { model.startMemory(memory) }
                        Button("Forget") { change { try await store.forget(memory) } }
                    }
                    if working { ProgressView().controlSize(.small) }
                }.disabled(working).padding(.top, 6)
            }.padding(24).frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Delete this memory for good?", isPresented: $confirmDelete) {
            Button("Delete for Good", role: .destructive) { change { try await store.delete(memory) } }
        } message: { Text("It can't be restored after this. Backups made earlier keep it until they are replaced.") }
    }
    private func change(_ work: @escaping () async throws -> Void) {
        working = true
        Task { await store.attempt(work); working = false }
    }
}

struct MemorySheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var edit: MemoryEdit
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text(edit.memory == nil ? "New memory" : "Edit memory").font(.headline)
                TextField("Fact", text: $edit.text, prompt: Text("Such as: Is vegetarian"), axis: .vertical).lineLimit(3...8).textFieldStyle(.plain).padding(10)
                    .background(Color.panel, in: .rect(cornerRadius: 7)).overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.line) }
                    .focused($focused).accessibilityIdentifier("fact")
                Text("One short fact, up to 300 characters.").font(.caption).foregroundStyle(Color.inkQuiet)
                Toggle("This can change, so check with me after six months", isOn: $edit.mayChange)
            }.disabled(edit.saving).padding(20)
            SignInAgain().padding([.horizontal, .bottom], 20)
            Hairline()
            HStack {
                Spacer()
                Button("Cancel") { if edit.isChanged { confirmDiscard = true } else { model.memoryEdit = nil } }.keyboardShortcut(.cancelAction).disabled(edit.saving)
                if edit.saving { ProgressView().controlSize(.small) }
                Button(edit.isWaiting ? "Save and Keep" : "Save") { Task { await model.saveMemory() } }.buttonStyle(MainButton()).disabled(!edit.canSave)
            }.padding(14).background(Color.panel)
        }
        .frame(width: 460).background(Color.paper).foregroundStyle(Color.ink)
        .interactiveDismissDisabled()
        .onAppear { focused = true }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) { Button("Discard", role: .destructive) { model.memoryEdit = nil } }
        .alert("This was also changed somewhere else", isPresented: Binding { edit.theirs != nil } set: { _ in }, presenting: edit.theirs) { _ in
            Button("Replace it with mine", role: .destructive) { Task { await model.saveMemory(replacing: true) } }
            Button("Use the other version") { model.memoryEdit = nil }
            Button("Keep editing", role: .cancel) { edit.theirs = nil }
        } message: { _ in Text(edit.theirsMessage) }
        .modifier(FailureAlert(text: $edit.problem))
    }
}
