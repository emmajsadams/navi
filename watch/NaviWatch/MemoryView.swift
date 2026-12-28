import SwiftUI

/// Facts an AI suggested, each to keep or discard. Editing and everything already kept are on the iPhone.
struct MemoryView: View {
    @Environment(WatchStore.self) private var store
    @State private var working: String?

    var body: some View {
        List {
            if store.memoriesWaiting == 0 { Text("Nothing waiting for you").foregroundStyle(.secondaryText).panel() }
            else if let problem = store.snapshot?.memoriesProblem ?? store.problem { Text(problem).font(.footnote).foregroundStyle(.secondaryText).panel() }
            else if store.memories.isEmpty { Text("Asking your iPhone").foregroundStyle(.secondaryText).panel() }
            ForEach(store.memories) { memory in
                VStack(alignment: .leading, spacing: 6) {
                    Text(memory.text).foregroundStyle(.primaryText)
                    if let old = memory.replaces { Text("Replaces “\(old)”").font(.footnote).foregroundStyle(.secondaryText) }
                    Text("From \(memory.from)").font(.footnote).foregroundStyle(.secondaryText)
                    HStack {
                        Button("Keep") { change(memory) { try await store.keep(memory) } }.foregroundStyle(.tint).accessibilityLabel("Keep \(memory.text)")
                        Spacer()
                        Button("Discard") { change(memory) { try await store.discard(memory) } }.foregroundStyle(.secondaryText).accessibilityLabel("Discard \(memory.text)")
                    }.buttonStyle(.plain).fontWeight(.semibold).frame(minHeight: 40)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).panel()
                .disabled(working != nil).opacity(working == memory.id ? 0.5 : 1)
            }
            let more = store.memoriesWaiting - store.memories.count
            if more > 0, !store.memories.isEmpty { Text("\(more) more on your iPhone").font(.footnote).foregroundStyle(.secondaryText).listRowBackground(Color.clear) }
            if !store.memories.isEmpty { Text("No AI sees these until you keep them.").font(.footnote).foregroundStyle(.secondaryText).listRowBackground(Color.clear) }
        }
        .scrollContentBackground(.hidden).background(Color.background.ignoresSafeArea())
        .animation(.default, value: store.memories)
        .navigationTitle("Memory")
        .task(id: store.memoriesWaiting) { if store.memories.isEmpty, store.memoriesWaiting > 0 { await store.refresh() } }
    }
    private func change(_ memory: WatchMemory, _ work: @escaping () async throws -> Void) {
        working = memory.id
        Task { await store.attempt(work); working = nil }
    }
}
