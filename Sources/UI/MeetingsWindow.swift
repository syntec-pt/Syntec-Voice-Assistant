import AppKit
import SwiftUI
import SwiftData

struct MeetingsView: View {
    @ObservedObject private var controller = MeetingController.shared
    @ObservedObject private var settings = Settings.shared
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @State private var selection: UUID?
    private var days: [Date] {
        Array(Set(meetings.map { Calendar.current.startOfDay(for: $0.startedAt) })).sorted(by: >)
    }
    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 12) {
                Button("Iniciar reunião") { Task { await controller.start(); selection = controller.current?.id } }
                    .buttonStyle(SyFilledStyle()).disabled(!controller.canStart)
                Toggle("Detetar reuniões automaticamente", isOn: $settings.detectMeetings)
                    .toggleStyle(SyToggleStyle())
                Toggle("Sugerir respostas durante a reunião", isOn: $settings.suggestMeetingReplies)
                    .toggleStyle(SyToggleStyle())
                if meetings.isEmpty { Text("As tuas reuniões ficam aqui.").font(.sy(12)).foregroundStyle(Sy.t3) }
                List(selection: $selection) {
                    ForEach(days, id: \.self) { day in
                        Section {
                            ForEach(meetings.filter { Calendar.current.isDate($0.startedAt, inSameDayAs: day) }) { meeting in
                                MeetingListRow(meeting: meeting).tag(meeting.id)
                            }
                        } header: { Text(dayLabel(day)).font(.sy(10.5, .medium)) }
                    }
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
            }.padding(14).background(Sy.n1).frame(minWidth: 220, idealWidth: 250, maxWidth: 300)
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
    private func dayLabel(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Hoje" }
        if Calendar.current.isDateInYesterday(day) { return "Ontem" }
        return day.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "pt_PT")))
    }
}

private struct MeetingListRow: View {
    let meeting: Meeting
    private var recording: Bool { meeting.state == "recording" }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(meeting.title).font(.sy(13, .medium)).lineLimit(2)
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                Text("\(meeting.startedAt.formatted(date: .omitted, time: .shortened)) · \(MeetingTimeline.time((meeting.endedAt ?? tick.date).timeIntervalSince(meeting.startedAt)))")
                    .font(.sy(10.5)).foregroundStyle(Sy.t3).monospacedDigit()
            }
            HStack(spacing: 6) {
                if recording { SyPontoVivo() }
                Text(meeting.issue.hasPrefix("Recuperada:") ? "Recuperada" : (MeetingState(rawValue: meeting.state)?.label ?? "Interrompida"))
            }.font(.sy(10.5, .medium)).foregroundStyle(recording ? Sy.cobre : Sy.t3)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(Sy.a2))
        }.padding(.vertical, 5).accessibilityElement(children: .combine)
    }
}

private struct MeetingDetail: View {
    @Bindable var meeting: Meeting
    @ObservedObject private var controller = MeetingController.shared
    @Environment(\.modelContext) private var context
    @Query private var segments: [MeetingSegment]
    @Query private var gaps: [MeetingGap]
    @Query private var notes: [MeetingHumanNotes]
    @Query private var generated: [MeetingGeneratedNotes]
    @State private var tab = "Notas"
    @State private var template = MeetingPrompts.Template.notes
    @State private var versionIndex = 0
    @State private var revisionRequest = ""
    private var selectedNotes: MeetingGeneratedNotes? {
        generated.indices.contains(versionIndex) ? generated[versionIndex] : generated.first
    }
    init(meeting: Meeting) {
        self.meeting = meeting
        let id = meeting.id
        _segments = Query(filter: #Predicate<MeetingSegment> { $0.meetingID == id },
                          sort: [SortDescriptor(\MeetingSegment.start), SortDescriptor(\MeetingSegment.number)])
        _gaps = Query(filter: #Predicate<MeetingGap> { $0.meetingID == id }, sort: \MeetingGap.start)
        _notes = Query(filter: #Predicate<MeetingHumanNotes> { $0.meetingID == id })
        _generated = Query(filter: #Predicate<MeetingGeneratedNotes> { $0.meetingID == id },
                           sort: \MeetingGeneratedNotes.createdAt, order: .reverse)
    }
    private var isCurrent: Bool { controller.current?.id == meeting.id }
    private var live: Bool { isCurrent && controller.isActive }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if isCurrent && live {
                HStack(spacing: 20) {
                    ForEach(MeetingSource.allCases, id: \.self) { source in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(source.label) · \(controller.sourceStatus[source] ?? "Sem captura")").font(.sy(10.5))
                            ProgressView(value: Double(controller.levels[source] ?? 0)).tint(Sy.teal)
                                .frame(width: 100).accessibilityLabel("Nível de som de \(source.label)")
                        }
                    }
                }.foregroundStyle(Sy.t3)
                if !controller.liveText.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Ao vivo · Outros (transcrito no Mac)").font(.sy(10.5)).foregroundStyle(Sy.t3)
                        Text(controller.liveText).font(.sy(13)).lineLimit(2).truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if !meeting.issue.isEmpty { Text(meeting.issue).foregroundStyle(meeting.issue.hasPrefix("Recuperada:") ? Sy.t3 : Sy.mau) }
            if live {
                HSplitView {
                    humanNotes.frame(minWidth: 240, maxWidth: .infinity)
                    transcript.frame(minWidth: 270, idealWidth: 320)
                }
            } else {
                HStack {
                    ForEach(["Notas", "As tuas notas", "Transcrição"], id: \.self) { name in
                        Button(name) { tab = name }.buttonStyle(SyCapStyle())
                            .overlay(alignment: .bottom) {
                                if tab == name { Capsule().fill(Sy.teal).frame(height: 2) }
                            }
                    }
                }
                switch tab {
                case "As tuas notas": humanNotes
                case "Transcrição": transcript
                default: summary
                }
            }
        }
    }
    private var header: some View {
        HStack(spacing: 12) {
            TextField("Título da reunião", text: $meeting.title).font(.sy(22)).textFieldStyle(.plain)
                .onChange(of: meeting.title) { _, _ in save() }
            if live {
                SyPontoVivo(animating: controller.state == .recording)
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    Text(MeetingTimeline.time((meeting.endedAt ?? tick.date).timeIntervalSince(meeting.startedAt)))
                        .font(.sy(13, .medium)).monospacedDigit()
                }
                Text(controller.state.label).font(.sy(11)).foregroundStyle(Sy.t3)
                if controller.state == .recording { Button("Pausar") { Task { await controller.pause() } } }
                if controller.state == .paused { Button("Retomar") { Task { await controller.resume() } } }
                if controller.state != .finalizing { Button("Terminar") { Task { await controller.finish() } } }
            }
        }.buttonStyle(SyCapStyle()).disabled(controller.transitioning)
    }
    private var humanNotes: some View {
        VStack(alignment: .leading, spacing: 10) {
            SySectionTitle(title: "As tuas notas")
            if let note = notes.first {
                TextEditor(text: Binding(get: { note.text }, set: { note.text = $0; note.updatedAt = .now; save() }))
                    .scrollContentBackground(.hidden).font(.sy(15))
                    .accessibilityLabel("As tuas notas da reunião")
            }
            Text("Escreve o que queres guardar desta conversa.").font(.sy(11)).foregroundStyle(Sy.t3)
        }.padding(16).background(Sy.n1).frame(maxHeight: .infinity)
    }
    private var transcript: some View { MeetingTranscriptView(segments: segments, gaps: gaps) }
    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SySectionTitle(title: "Notas", trailing: "\(generated.count) versões")
                if let latest = selectedNotes {
                    Button("Copiar") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(latest.text, forType: .string) }
                        .buttonStyle(SyCapStyle())
                }
                Menu {
                    ForEach(MeetingPrompts.Template.allCases) { option in
                        Button { template = option } label: {
                            HStack {
                                Text(option.name)
                                if template == option { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: { Text("Variação") }
                .menuStyle(.borderlessButton).fixedSize()
                Button(generated.isEmpty ? "Gerar notas" : "Gerar nova versão") {
                    generate()
                }.buttonStyle(SyFilledStyle()).disabled(!controller.canStart)
            }
            if let latest = selectedNotes {
                ScrollView {
                    Text(.init(latest.text)).textSelection(.enabled).font(.sy(15))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    let name = MeetingPrompts.Template(rawValue: latest.templateID ?? "")?.name ?? "Notas"
                    Text("\(name) · \(latest.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    Spacer()
                    Button("Anterior") { versionIndex += 1 }.disabled(versionIndex + 1 >= generated.count)
                    Text("\(generated.count - versionIndex)/\(generated.count)")
                    Button("Seguinte") { versionIndex -= 1 }.disabled(versionIndex == 0)
                }.font(.sy(10.5)).foregroundStyle(Sy.t3).buttonStyle(SyCapStyle())
                HStack {
                    Button("Mais curto") { generate(template: .short, previous: latest.text, instruction: "Torna esta versão mais curta.") }
                    Button("Mais detalhado") { generate(template: .detailed, previous: latest.text, instruction: "Desenvolve os detalhes sustentados pela transcrição.") }
                    Button("Reescrever") { generate(previous: latest.text, instruction: "Reescreve esta versão com o mesmo foco.") }
                }.buttonStyle(SyCapStyle()).disabled(!controller.canStart)
            } else {
                Text("Gera as notas quando a transcrição estiver pronta.").foregroundStyle(Sy.t3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                TextField("Pedir alteração…", text: $revisionRequest).textFieldStyle(.plain)
                    .onSubmit { revise() }
                Button("Aplicar") { revise() }.buttonStyle(SyCapStyle())
                    .disabled(revisionRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !controller.canStart)
            }
        }.padding(16).background(Sy.n1)
        .onChange(of: generated.count) { _, _ in versionIndex = 0 }
    }
    private func generate(template chosen: MeetingPrompts.Template? = nil, previous: String = "", instruction: String = "") {
        let request = MeetingPrompts.Request(template: chosen ?? template, previous: previous, instruction: instruction)
        Task { await controller.finalizeSaved(meeting, request: request) }
    }
    private func revise() {
        guard controller.canStart, !revisionRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        generate(previous: selectedNotes?.text ?? "", instruction: revisionRequest)
    }
    private func save() {
        do { try context.save() }
        catch { meeting.issue = "Não foi possível guardar as alterações: \(error.localizedDescription)" }
    }
}

private struct MeetingScrollFrames: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct MeetingTranscriptView: View {
    let segments: [MeetingSegment]
    let gaps: [MeetingGap]
    @State private var following = true
    @State private var previousTop: CGFloat?
    private enum Row: Identifiable {
        case segment(MeetingSegment), gap(MeetingGap)
        var id: String {
            switch self {
            case .segment(let s): return "s:\(s.audioFile)"
            case .gap(let g): return "g:\(g.persistentModelID)"
            }
        }
        var start: Double { switch self { case .segment(let s): return s.start; case .gap(let g): return g.start } }
    }
    private var rows: [Row] {
        (segments.filter { $0.failure != "eco das colunas" }.map(Row.segment) + gaps.map(Row.gap)).sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }
    private var revision: String {
        segments.map { "\($0.audioFile):\($0.status):\($0.text.count)" }.joined(separator: "|") + "\(gaps.count)"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SySectionTitle(title: "Transcrição", trailing: "\(segments.filter { ["pending", "processing"].contains($0.status) }.count) na fila")
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 12) {
                            Sy.a1.frame(height: 1).background(GeometryReader { geometry in
                                Sy.a1.preference(key: MeetingScrollFrames.self, value: ["top": geometry.frame(in: .named("meeting-transcript")).minY])
                            })
                            ForEach(rows) { row in
                                switch row {
                                case .segment(let segment): MeetingBubble(segment: segment)
                                case .gap(let gap):
                                    Text("\(gap.reason == "Ditado" ? "Sem transcrição" : "Sem gravação") · \(MeetingTimeline.time(gap.start)) a \(gap.end.map(MeetingTimeline.time) ?? "agora") · \(gap.reason)\(gap.source == "microphone" ? " · Eu" : (gap.source == "system" ? " · Outros" : ""))")
                                        .font(.sy(11)).foregroundStyle(Sy.t3).frame(maxWidth: .infinity).padding(.vertical, 8)
                                }
                            }
                            Sy.a1.frame(height: 1).id("end").background(GeometryReader { geometry in
                                Sy.a1.preference(key: MeetingScrollFrames.self, value: ["bottom": geometry.frame(in: .named("meeting-transcript")).maxY])
                            })
                        }
                    }
                    .coordinateSpace(.named("meeting-transcript"))
                    .onPreferenceChange(MeetingScrollFrames.self) { frames in
                        if let top = frames["top"] {
                            if let old = previousTop, top > old + 1 { following = false }
                            previousTop = top
                        }
                        if let bottom = frames["bottom"], bottom <= viewport.size.height + 30 { following = true }
                    }
                    .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                    .onChange(of: revision) { _, _ in if following { proxy.scrollTo("end", anchor: .bottom) } }
                }
            }
        }.padding(16).background(Sy.n1).frame(maxHeight: .infinity)
    }
}

private struct MeetingBubble: View {
    let segment: MeetingSegment
    @ObservedObject private var controller = MeetingController.shared
    private var mine: Bool { segment.source == MeetingSource.microphone.rawValue }
    var body: some View {
        HStack {
            if mine { Spacer(minLength: 28) }
            VStack(alignment: .leading, spacing: 5) {
                Text("\(segment.item.source.label) · \(MeetingTimeline.time(segment.start)) · [s\(segment.number)]")
                    .font(.sy(10.5, .medium)).foregroundStyle(mine ? Sy.teal : Sy.t3)
                if segment.status == "done" {
                    Text(segment.text.isEmpty ? "Sem fala" : segment.text).textSelection(.enabled)
                } else if segment.status == "failed" {
                    Text("Falhou: \(segment.failure)").foregroundStyle(Sy.mau)
                    Button("Repetir este bloco") { controller.retry(segment) }.buttonStyle(SyCapStyle())
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(segment.status == "pending" ? "Na fila" : "A transcrever").foregroundStyle(Sy.t3)
                    }
                }
            }.font(.sy(13)).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Sy.rLinha).fill(mine ? Sy.teal.opacity(0.13) : Sy.a2))
                .overlay(RoundedRectangle(cornerRadius: Sy.rLinha).strokeBorder(mine ? Sy.teal.opacity(0.35) : Sy.l1))
            if !mine { Spacer(minLength: 28) }
        }
    }
}
