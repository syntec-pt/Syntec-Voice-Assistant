import Foundation

/// Só sinais e tempos. Não abre painéis nem inicia gravações.
enum MeetingDetection {
    static let meetingApps = [
        "us.zoom.xos": "Zoom", "com.microsoft.teams2": "Teams", "com.apple.FaceTime": "FaceTime",
        "net.whatsapp.WhatsApp": "WhatsApp", "com.tinyspeck.slackmacgap": "Slack",
        "com.hnc.Discord": "Discord", "Cisco-Systems.Spark": "Webex"
    ]
    static let browsers: Set<String> = ["com.google.Chrome", "com.brave.Browser", "com.apple.Safari",
        "company.thebrowser.Browser", "com.microsoft.edgemac", "org.mozilla.firefox"]
    enum Prompt: Equatable {
        case start(String), end(String)
        var app: String { switch self { case .start(let id), .end(let id): return id } }
        var title: String {
            switch self {
            case .start(let id):
                return MeetingDetection.browsers.contains(id)
                    ? "Reunião detetada no browser. Queres transcrever?"
                    : "Reunião detetada no \(MeetingDetection.meetingApps[id] ?? "browser"). Queres transcrever?"
            case .end: return "A reunião terminou? Terminar a gravação"
            }
        }
    }
    struct State {
        var since: [String: Date] = [:]
        var silenced = Set<String>()
        var absentSince: Date?
        var endDismissed = false
        var prompt: Prompt?
        var presentedAt: Date?
    }
    static func normalized(_ ids: Set<String>, ownID: String) -> Set<String> {
        let known = Set(meetingApps.keys).union(browsers)
        return Set(ids.compactMap { id in
            guard id != ownID, !id.hasPrefix(ownID + ".") else { return nil }
            return known.sorted().first { id == $0 || id.hasPrefix($0 + ".") }
        })
    }
    static func update(_ previous: State, ids: Set<String>, ownID: String, now: Date,
                       recording: Bool, detectedApp: String?) -> State {
        var state = previous
        let active = normalized(ids, ownID: ownID)
        state.silenced.formIntersection(active)
        state.since = state.since.filter { active.contains($0.key) }
        for id in active where state.since[id] == nil { state.since[id] = now }
        if let prompt = state.prompt {
            let expired = now.timeIntervalSince(state.presentedAt ?? now) >= 60
            let irrelevant: Bool
            switch prompt {
            case .start(let id): irrelevant = recording || !active.contains(id)
            case .end: irrelevant = !recording || detectedApp == nil || active.contains(prompt.app)
            }
            if expired || irrelevant {
                if expired {
                    if case .start(let id) = prompt { state.silenced.insert(id) }
                    else { state.endDismissed = true }
                }
                state.prompt = nil; state.presentedAt = nil
            }
        }
        if recording, let app = detectedApp {
            if active.contains(app) { state.absentSince = nil; state.endDismissed = false }
            else {
                if state.absentSince == nil { state.absentSince = now }
                if !state.endDismissed, now.timeIntervalSince(state.absentSince ?? now) >= 20, state.prompt == nil {
                    state.prompt = .end(app); state.presentedAt = now
                }
            }
        } else {
            state.absentSince = nil; state.endDismissed = false
            if !recording, state.prompt == nil,
               let id = active.sorted().first(where: { !state.silenced.contains($0) && now.timeIntervalSince(state.since[$0] ?? now) >= 5 }) {
                state.prompt = .start(id); state.presentedAt = now
            }
        }
        return state
    }
    static func dismiss(_ previous: State) -> State {
        var state = previous
        if let prompt = state.prompt {
            switch prompt { case .start(let id): state.silenced.insert(id); case .end: state.endDismissed = true }
        }
        state.prompt = nil; state.presentedAt = nil
        return state
    }
}

/// Relógios da gravação, independentes de rede, transcrição e dos painéis de sugestões.
enum MeetingAutoFinish {
    static func reason(now: Date, started: Date, lastSpeech: Date?, lastSpeechBlock: Date?,
                       absentSince: Date?, detectedApp: String?) -> String? {
        if now.timeIntervalSince(lastSpeechBlock ?? started) >= 30 * 60 {
            return "30 min sem blocos com fala"
        }
        if detectedApp != nil, let absentSince,
           now.timeIntervalSince(absentSince) >= 120,
           now.timeIntervalSince(lastSpeech ?? started) >= 120 {
            return "app sem microfone e sem fala há 2 min"
        }
        return nil
    }
}
