import AppKit
import SwiftUI
import SwiftData

@Model final class Note {
    var text: String
    var createdAt: Date
    var updatedAt: Date
    init(text: String = "", createdAt: Date = .now) { self.text = text; self.createdAt = createdAt; self.updatedAt = createdAt }
    var title: String {
        let first = text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        return first.isEmpty ? "Nota vazia" : String(first.prefix(60))
    }
}

/// Bloco de notas. Com o cursor numa nota, o ditado cola lá dentro.
@MainActor
final class NotesWindow {
    static let shared = NotesWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: NotesView().modelContainer(DataStore.shared.container))
            // Janela normal: a HIG desaconselha escrita de texto em painéis flutuantes.
            let w = NSWindow(contentViewController: host)
            w.title = "Notas"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.setContentSize(NSSize(width: 620, height: 440))
            w.titlebarAppearsTransparent = true
            w.backgroundColor = NSColor(Sy.n0)
            w.isReleasedWhenClosed = false
            w.center()
            w.setFrameAutosaveName("NotesWindow")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct NotesView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Note.updatedAt, order: .reverse) private var notes: [Note]
    @State private var selected: Note?

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                Button("Nova nota") { newNote() }
                    .buttonStyle(SyCapStyle())
                    .padding(12)
                List(notes, selection: Binding(get: { selected?.persistentModelID }, set: { id in selected = notes.first { $0.persistentModelID == id } })) { n in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(n.title).font(.sy(12.5, .medium)).lineLimit(1)
                        Text(n.updatedAt.formatted(date: .abbreviated, time: .shortened)).font(.sy(10.5)).foregroundStyle(Sy.t3)
                    }
                    .tag(n.persistentModelID)
                    .contextMenu { Button("Apagar") { delete(n) } }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
            .background(Sy.n1)
            .frame(minWidth: 160, idealWidth: 180, maxWidth: 240)

            Group {
                if let n = selected {
                    NoteEditor(note: n)
                } else {
                    VStack(spacing: 10) {
                        Text("Sem nota aberta").foregroundStyle(Sy.t3)
                        Button("Criar nota") { newNote() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 300)
        }
        .padding(.top, 20)
        .background(Sy.n0)
        .font(.sy(13))
        .foregroundStyle(Sy.t1)
        .tint(Sy.teal)
        .onAppear { if selected == nil { selected = notes.first ?? { newNote(); return selected }() } }
    }

    private func newNote() {
        let n = Note()
        ctx.insert(n); try? ctx.save()
        selected = n
    }

    private func delete(_ n: Note) {
        if selected == n { selected = nil }
        ctx.delete(n); try? ctx.save()
    }
}

private struct NoteEditor: View {
    @Bindable var note: Note
    @Environment(\.modelContext) private var ctx
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: $note.text)
                .font(.sy(15))
                .foregroundStyle(Sy.t1)
                .scrollContentBackground(.hidden)
                .padding(10)
                .onChange(of: note.text) { _, _ in note.updatedAt = .now; try? ctx.save() }
            Text("Dica: com o cursor aqui, usa o atalho de ditar e o texto entra na nota.")
                .font(.sy(12)).foregroundStyle(Sy.t3)
                .padding(.horizontal, 14).padding(.bottom, 10)
        }
    }
}
