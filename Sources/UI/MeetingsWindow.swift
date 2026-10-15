import AppKit
import SwiftUI
import SwiftData

@MainActor
final class MeetingsWindow {
    static let shared = MeetingsWindow()
    private var window: NSWindow?
    func show() {
        if window == nil {
            let host = NSHostingController(rootView: MeetingsView().modelContainer(MeetingStore.shared.container))
            let w = NSWindow(contentViewController: host)
            w.title = "Reuniões"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.backgroundColor = NSColor(Sy.n0)
            w.setContentSize(NSSize(width: 1100, height: 720))
            w.setFrameAutosaveName("MeetingsWindow")
            w.isReleasedWhenClosed = false; w.center(); window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct MeetingsView: View {
    @ObservedObject private var controller = MeetingController.shared
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @State private var selection: UUID?
    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 12) {
                Button("Iniciar reunião") { Task { await controller.start(); selection = controller.current?.id } }
                    .buttonStyle(SyFilledStyle()).disabled(!controller.canStart)
                    .padding(.horizontal, 12)
                List(meetings, selection: $selection) { meeting in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(meeting.title).font(.sy(13, .medium))
                        Text(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.sy(10.5)).foregroundStyle(Sy.t3)
                        Text(MeetingState(rawValue: meeting.state)?.label ?? "Interrompida")
                            .font(.sy(10.5)).foregroundStyle(Sy.t3)
                    }.tag(meeting.id)
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
            }.padding(.top, 16).background(Sy.n1).frame(minWidth: 200, idealWidth: 230, maxWidth: 300)
            VStack(alignment: .leading, spacing: 12) {
                if !controller.issue.isEmpty { Text(controller.issue).foregroundStyle(Sy.mau).textSelection(.enabled) }
                if let meeting = meetings.first(where: { $0.id == selection }) {
                    MeetingDetail(meeting: meeting).id(meeting.id)
                } else {
                    Text("Inicia uma reunião ou abre uma reunião anterior.").foregroundStyle(Sy.t3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.padding(20).frame(minWidth: 580)
        }
        .padding(.top, 20).background(Sy.n0).foregroundStyle(Sy.t1).font(.sy(13)).tint(Sy.teal)
        .onAppear { selection = controller.current?.id ?? meetings.first?.id }
        .onChange(of: controller.current?.id) { _, id in if let id { selection = id } }
    }
}

private struct MeetingDetail: View {
    @Bindable var meeting: Meeting
    @ObservedObject private var controller = MeetingController.shared
    @Environment(\.modelContext) private var context
    @Query private var segments: [MeetingSegment]
    @Query private var notes: [MeetingHumanNotes]
    @Query private var generated: [MeetingGeneratedNotes]
    init(meeting: Meeting) {
        self.meeting = meeting
        let id = meeting.id
        _segments = Query(filter: #Predicate<MeetingSegment> { $0.meetingID == id },
                          sort: [SortDescriptor(\MeetingSegment.start), SortDescriptor(\MeetingSegment.number)])
        _notes = Query(filter: #Predicate<MeetingHumanNotes> { $0.meetingID == id })
        _generated = Query(filter: #Predicate<MeetingGeneratedNotes> { $0.meetingID == id },
                           sort: \MeetingGeneratedNotes.createdAt, order: .reverse)
    }
    private var isCurrent: Bool { controller.current?.id == meeting.id }
    private var live: Bool { isCurrent && controller.blocksDictation }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Título da reunião", text: $meeting.title).font(.sy(22)).textFieldStyle(.plain)
                    .onChange(of: meeting.title) { _, _ in save() }
                Spacer()
                Text(MeetingState(rawValue: meeting.state)?.label ?? "Interrompida").foregroundStyle(Sy.t3)
                if live {
                    if controller.state == .recording {
                        Button("Pausar") { Task { await controller.pause() } }
                    } else if controller.state == .paused {
                        Button("Retomar") { Task { await controller.resume() } }
                    }
                    if controller.state != .finalizing {
                        Button("Terminar") { Task { await controller.finish() } }
                    }
                } else {
                    Button(generated.isEmpty ? "Gerar notas / repetir falhas" : "Gerar nova versão") {
                        Task { await controller.finalizeSaved(meeting) }
                    }.disabled(!controller.canStart)
                }
            }.buttonStyle(SyCapStyle()).disabled(controller.transitioning)
            if isCurrent {
                HStack(spacing: 20) {
                    ForEach(MeetingSource.allCases, id: \.self) { source in
                        Text("\(source.label): \(controller.sourceStatus[source] ?? "Sem captura")")
                    }
                }.font(.sy(12)).foregroundStyle(Sy.t3)
            }
            if !meeting.issue.isEmpty { Text(meeting.issue).foregroundStyle(Sy.mau) }
            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    SySectionTitle(title: "As tuas notas")
                    if let note = notes.first {
                        TextEditor(text: Binding(get: { note.text }, set: { note.text = $0; note.updatedAt = .now; save() }))
                            .scrollContentBackground(.hidden).font(.sy(14))
                    }
                    Text("As tuas notas são guardadas separadamente do resumo.").font(.sy(11)).foregroundStyle(Sy.t3)
                }.padding(14).background(Sy.n1).frame(minWidth: 240)
                VStack(alignment: .leading, spacing: 8) {
                    SySectionTitle(title: "Transcrição", trailing: "\(segments.count) blocos")
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(segments) { segment in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("[s\(segment.number)] \(segment.item.source.label) · \(MeetingTimeline.time(segment.start)) a \(MeetingTimeline.time(segment.end))")
                                        .font(.sy(11, .medium)).foregroundStyle(Sy.teal)
                                    if segment.status == "done" {
                                        Text(segment.text.isEmpty ? "Sem fala detetada" : segment.text).textSelection(.enabled)
                                    } else if segment.status == "failed" {
                                        Text("Falhou: \(segment.failure)").foregroundStyle(Sy.mau)
                                        if isCurrent {
                                            Button("Repetir este bloco") { controller.retry(segment) }.buttonStyle(SyCapStyle())
                                        }
                                    } else {
                                        Text(segment.status == "pending" ? "Na fila" : "A transcrever").foregroundStyle(Sy.t3)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }.padding(14).background(Sy.n1).frame(minWidth: 270)
            }
            if let latest = generated.first {
                VStack(alignment: .leading, spacing: 8) {
                    SySectionTitle(title: "Notas geradas", trailing: "\(generated.count) versão(ões)")
                    ScrollView {
                        Text(.init(latest.text)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(minHeight: 120, maxHeight: 240)
                    Text("\(latest.promptVersion) · \(latest.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.sy(10.5)).foregroundStyle(Sy.t3)
                }.padding(14).background(Sy.n2)
            }
        }
    }
    private func save() {
        do { try context.save() }
        catch { meeting.issue = "Não foi possível guardar as alterações: \(error.localizedDescription)" }
    }
}
