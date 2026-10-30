import Foundation

@main
enum CleanupGuardTests {
    struct Entry: Decodable {
        let id: Int
        let raw: String
        let final: String
        let mode: String
    }

    static func main() throws {
        let raw = String(repeating: "palavra ", count: 30)
        let markers = ["Texto final", "Ditado", "Mantenho", "Preciso de ver o que", "Vou manter", "Aqui está", "Segue o texto"]
        var markerCases = 0
        for marker in markers {
            for final in [marker + ": conteúdo", "Primeira linha.\n  " + marker.uppercased() + " conteúdo", "Primeira linha.\n" + marker.lowercased() + ": conteúdo"] {
                let result = LocalRules.guardaLimpeza(transcricao: raw, final: final)
                precondition(result.recusado && result.texto == raw && result.motivo == "meta_comentario", "Marca não detetada")
                markerCases += 1
            }
        }
        let inline = LocalRules.guardaLimpeza(transcricao: raw, final: "Resposta: Texto final: conteúdo")
        precondition(inline.recusado && inline.motivo == "meta_comentario")
        precondition(!LocalRules.guardaLimpeza(transcricao: raw, final: "O ditado ficou editado.").recusado)
        let boundary = LocalRules.guardaLimpeza(transcricao: "12345", final: "123456")
        precondition(!boundary.recusado && boundary.texto == "123456")
        let expanded = LocalRules.guardaLimpeza(transcricao: "12345", final: "1234567")
        precondition(expanded.recusado && expanded.texto == "12345" && expanded.motivo == "crescimento")
        let shorter = LocalRules.guardaLimpeza(transcricao: raw, final: "Texto curto.")
        precondition(!shorter.recusado && shorter.texto == "Texto curto.")
        precondition(!LocalRules.guardaLimpeza(transcricao: "", final: "").recusado)
        precondition(LocalRules.guardaLimpeza(transcricao: "", final: "a").recusado)
        let unicode = LocalRules.guardaLimpeza(transcricao: "á👨‍👩‍👧‍👦123", final: "á👨‍👩‍👧‍👦1234")
        precondition(!unicode.recusado, "Contar caracteres Swift, não bytes")
        print("OK sintéticos: \(markerCases) variantes de marcas; marca no meio; limite 1,2; excesso; mais curto; vazios; Unicode")

        let entries = try JSONDecoder().decode([Entry].self, from: FileHandle.standardInput.readDataToEndOfFile())
        // IDs fixos, escolhidos por inspeção, não por filtragem do resultado da guarda.
        let normal = entries.filter { (7...26).contains($0.id) }
        precondition(normal.count == 20)
        for entry in normal {
            let result = LocalRules.guardaLimpeza(transcricao: entry.raw, final: entry.final)
            precondition(!result.recusado && result.texto == entry.final, "Entrada normal recusada: \(entry.id)")
        }
        print("OK 20 entradas normais Z_PK=7...26: finais preservados")
        guard let bad = entries.first(where: { $0.id == 453 }) else { fatalError("Falta Z_PK=453") }
        precondition(bad.final.range(of: #"(?i)preciso\s+de\s+ver\s+o\s+que|texto\s+final\s*:"#, options: .regularExpression) != nil)
        let rejected = LocalRules.guardaLimpeza(transcricao: bad.raw, final: bad.final)
        precondition(rejected.recusado && rejected.texto == bad.raw && rejected.motivo == "crescimento+meta_comentario")
        print("OK entrada má Z_PK=453: recusada; transcrição recuperada integralmente")

        var count = 0, commands = 0
        print("Z_PK MOTIVO TRANSCRICAO FINAL MODO")
        for entry in entries {
            let result = LocalRules.guardaLimpeza(transcricao: entry.raw, final: entry.final)
            if result.recusado {
                precondition(result.texto == entry.raw)
                count += 1
                if entry.mode == "command" { commands += 1 }
                print("\(entry.id) \(result.motivo) \(entry.raw.count) \(entry.final.count) \(entry.mode)")
            } else { precondition(result.texto == entry.final) }
        }
        print("TOTAL=\(entries.count) RECUSADAS=\(count) ACEITES=\(entries.count - count) COMANDO=\(commands)")
        print("NV-07: TODOS OS ENSAIOS PASSARAM")
    }
}
