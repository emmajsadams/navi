import SwiftUI

/// What every AI connected to Navi knows about the owner. Suggestions wait here for a yes or no.
struct MemoryView: View {
    @Environment(Store.self) private var store
    @State private var editor: MemoryEdit?
    @State private var working: String?
    @State private var showsForgotten = false
    @State private var deleting: Memory?

    var body: some View {
        let lists = store.memories ?? Memories()
        NavigationStack {
            List {
                if let problem = store.memoriesProblem {
                    Label { Text(problem).font(.footnote) } icon: { Image(systemName: "wifi.exclamationmark").foregroundStyle(Color(.overdue)) }.panelRow()
                    if store.needsSignIn { SignInButton().panelRow() }
                }
                if !lists.waiting.isEmpty {
                    Section { ForEach(lists.waiting) { waiting($0, isMain: $0.id == lists.waiting.first?.id && !store.needsSignIn) } } header: { Text("Waiting for you (\(lists.waiting.count))").quiet } footer: { Text("No AI sees these until you keep them.").quiet }
                }
                if store.memories != nil {
                    Section {
                        if lists.kept.isEmpty { Text("Nothing remembered yet").foregroundStyle(Color(.secondaryText)).panelRow() }
                        ForEach(lists.kept, content: kept)
                    } header: { Text("About you").quiet } footer: { Text("Every AI you connect reads these. For anything longer, make a note.").quiet }
                }
                if !lists.forgotten.isEmpty {
                    Section {
                        DisclosureGroup("Forgotten (\(lists.forgotten.count))", isExpanded: $showsForgotten) { ForEach(lists.forgotten, content: forgotten) }.panelRow()
                    }
                }
            }
            .panels()
            .navigationTitle("Memory")
            .refreshable { await store.loadMemories() }
            .task { await store.loadMemories() }
            .toolbar { Button("Add memory", systemImage: "plus") { editor = MemoryEdit() } }
        }
        .sheet(item: $editor) { MemoryEditor(edit: $0) }
        .confirmationDialog("Delete this memory for good?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible, presenting: deleting) { memory in
            Button("Delete for good", role: .destructive) { change(memory) { try await store.delete(memory) } }
        } message: { Text("“\($0.text)” can't be restored after this. Backups made earlier keep it until they are replaced.") }
    }

    private func waiting(_ memory: Memory, isMain: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(memory.text)
            if let old = memory.replaces { Text("Replaces “\(old.text)”").font(.subheadline).quiet }
            if let quote = memory.quote { Text("You said: “\(quote)”").font(.subheadline).quiet }
            Text(memory.source).font(.caption).quiet
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons(memory, isMain: isMain) }
                VStack(alignment: .leading, spacing: 10) { buttons(memory, isMain: isMain) }
            }.padding(.top, 4)
        }.padding(.vertical, 4).disabled(working == memory.id).panelRow()
    }
    @ViewBuilder private func buttons(_ memory: Memory, isMain: Bool) -> some View {
        let keep = Button { change(memory) { try await store.keep(memory) } } label: { Text("Keep").foregroundStyle(isMain ? Color(.background) : Color(.accent)) }.accessibilityLabel("Keep \(memory.text)")
        if isMain { keep.buttonStyle(.borderedProminent) } else { keep.buttonStyle(.bordered) } // one main button per screen, and Sign in comes first
        Button("Edit") { editor = MemoryEdit(memory, isWaiting: true) }.buttonStyle(.bordered).accessibilityLabel("Edit \(memory.text)")
        Button("Discard") { change(memory) { try await store.forget(memory) } }.buttonStyle(.bordered).accessibilityLabel("Discard \(memory.text)")
    }

    private func kept(_ memory: Memory) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { editor = MemoryEdit(memory) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(memory.text).foregroundStyle(Color.primary)
                    Text(memory.checkAgain ? memory.lastConfirmed : memory.source).font(.caption).quiet
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityHint("Edits it")
            if memory.checkAgain { Button("Still true") { change(memory) { try await store.keep(memory) } }.buttonStyle(.bordered).accessibilityLabel("Still true: \(memory.text)") }
        }
        .padding(.vertical, 2).disabled(working == memory.id).panelRow()
        .swipeActions { Button("Forget") { change(memory) { try await store.forget(memory) } }.tint(Color(.swipe)) }
        .contextMenu { Button("Forget", systemImage: "minus.circle") { change(memory) { try await store.forget(memory) } } }
    }

    private func forgotten(_ memory: Memory) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(memory.text)
            Text(memory.wasKept == false ? "You discarded this suggestion" : "No AI sees this").font(.caption).quiet
            HStack(spacing: 10) {
                Button("Restore") { change(memory) { try await store.restore(memory) } }.accessibilityLabel("Restore \(memory.text)")
                Button("Delete for good") { deleting = memory }.accessibilityLabel("Delete \(memory.text) for good")
            }.buttonStyle(.bordered)
        }.padding(.vertical, 4).disabled(working == memory.id).panelRow()
    }

    private func change(_ memory: Memory, _ work: @escaping () async throws -> Void) {
        working = memory.id
        Task { await store.attempt(work); working = nil }
    }
}

private struct MemoryEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Bindable var edit: MemoryEdit
    @State private var confirmDiscard = false
    @State private var confirmForget = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section { TextField("Fact", text: $edit.text, prompt: Text("Such as: Is vegetarian").quiet, axis: .vertical).lineLimit(2...8).focused($focused).accessibilityIdentifier("fact") } footer: { Text("One short fact, up to 300 characters.").quiet }
                    Section { Toggle("This can change", isOn: $edit.mayChange) } footer: { Text("Navi asks you to check it after six months.").quiet }
                    if edit.memory != nil, !edit.isWaiting {
                        Section { Button("Forget") { if edit.isChanged { confirmForget = true } else { forget() } }.disabled(edit.saving) } footer: { Text("No AI sees it after that. You can restore it under Forgotten.").quiet }
                    }
                }.panelRow()
            }
            .panels()
            .navigationTitle(edit.memory == nil ? "New memory" : "Edit memory").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if edit.isChanged { confirmDiscard = true } else { dismiss() } }.disabled(edit.saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if edit.saving { ProgressView() } else { Button(edit.isWaiting ? "Keep" : "Save") { Task { if await edit.save(to: store) { dismiss() } } }.disabled(!edit.canSave) }
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) { Button("Discard", role: .destructive) { dismiss() } }
            .confirmationDialog("Forget it and discard your changes?", isPresented: $confirmForget, titleVisibility: .visible) { Button("Forget", role: .destructive) { forget() } }
        }
        .interactiveDismissDisabled(edit.isChanged || edit.saving)
        .onAppear { if edit.memory == nil { focused = true } }
        .alert("This was also changed somewhere else", isPresented: Binding { edit.theirs != nil } set: { _ in }, presenting: edit.theirs) { _ in
            Button("Replace it with mine", role: .destructive) { Task { if await edit.replaceTheirs(in: store) { dismiss() } } }
            Button("Use the other version") { dismiss() }
            Button("Keep editing", role: .cancel) { edit.theirs = nil }
        } message: { _ in Text(edit.theirsMessage) }
        .modifier(FailureAlert(text: $edit.problem))
        .modifier(Editing())
    }
    private func forget() { Task { if await edit.forget(in: store) { dismiss() } } }
}
