#!/usr/bin/env python3
"""MCP do Syntec Voice Assistant: deixa o Claude ler e ensinar a app de ditado.

Lê a base da app (só leitura) e escreve através dos ficheiros importar-*.txt, que a app importa
sozinha em poucos segundos. Sem dependências: protocolo MCP por stdio (JSON-RPC, uma mensagem por linha).

Instalar no Claude Code:  claude mcp add --scope user syntec-voice -- python3 /caminho/mcp/syntec_voice_mcp.py
"""
import json, os, plistlib, sqlite3, subprocess, sys, time
from datetime import datetime, timedelta
from pathlib import Path

PASTA = Path.home() / "Library/Application Support/Syntec Voice Assistant"
BASE = PASTA / "dados.store"
REGISTO = PASTA / "diagnostico.log"
AUDIOS = PASTA / "Audios"
DOMINIO = "agency.syntec.VoiceAssistant"
EPOCA_APPLE = 978307200  # 2001-01-01 em segundos Unix


def db():
    return sqlite3.connect(f"file:{BASE}?mode=ro", uri=True)


def quando(z):
    return datetime.fromtimestamp(z + EPOCA_APPLE)


def definicoes():
    out = subprocess.run(["defaults", "export", DOMINIO, "-"], capture_output=True).stdout
    return plistlib.loads(out) if out else {}


def acrescentar(nome, linhas):
    """Acrescenta linhas ao ficheiro de importação; a app lê-o e renomeia-o em até 3 s."""
    f = PASTA / nome
    with open(f, "a", encoding="utf-8") as h:
        for l in linhas:
            h.write(l.rstrip("\n") + "\n")
    for _ in range(40):
        time.sleep(0.25)
        if not f.exists():
            return "importado pela app"
    return "gravado; a app importa assim que estiver aberta"


# --- ferramentas -------------------------------------------------------------

def ditados(horas=24, limite=20, procurar=""):
    desde = (datetime.now() - timedelta(hours=float(horas))).timestamp() - EPOCA_APPLE
    q = """select ZDATE, ZAPPNAME, ZMODE, ZRAWTEXT, ZFINALTEXT, ZTRANSCRIPTIONENGINE, ZCLEANUPENGINE,
                  ZAUDIOSECONDS, ZPROCESSINGSECONDS, ZTRANSCRIBESECONDS, ZCOSTUSD, ZAUDIOFILE
           from ZHISTORYENTRY where ZDATE >= ? order by ZDATE desc"""
    with db() as c:
        rows = c.execute(q, (desde,)).fetchall()
    out = []
    for r in rows:
        if procurar and procurar.lower() not in ((r[3] or "") + " " + (r[4] or "")).lower():
            continue
        audio = AUDIOS / r[11] if r[11] else None
        out.append({
            "quando": quando(r[0]).strftime("%Y-%m-%d %H:%M:%S"), "app": r[1], "modo": r[2],
            "transcricao": r[3], "final": r[4] or None, "erro": None if r[4] else r[6],
            "motores": f"{r[5]} + {r[6]}", "audio_s": round(r[7] or 0, 1),
            "transcricao_s": round(r[9] or 0, 2), "total_s": round(r[8] or 0, 2), "custo_usd": round(r[10] or 0, 6),
            "audio": str(audio) if audio and audio.exists() else None,
        })
        if len(out) >= int(limite):
            break
    return out


def gasto():
    agora = datetime.now()
    hoje = datetime(agora.year, agora.month, agora.day).timestamp() - EPOCA_APPLE
    mes = datetime(agora.year, agora.month, 1).timestamp() - EPOCA_APPLE
    with db() as c:
        h = c.execute("select count(*), coalesce(sum(ZCOSTUSD),0) from ZHISTORYENTRY where ZDATE>=?", (hoje,)).fetchone()
        m = c.execute("select count(*), coalesce(sum(ZCOSTUSD),0) from ZHISTORYENTRY where ZDATE>=?", (mes,)).fetchone()
    return {"hoje": {"ditados": h[0], "usd": round(h[1], 4)}, "mes": {"ditados": m[0], "usd": round(m[1], 4)},
            "nota": "ditados de antes da versão com custo contam 0"}


def registo(linhas=60):
    t = REGISTO.read_text(encoding="utf-8", errors="ignore").splitlines() if REGISTO.exists() else []
    return "\n".join(t[-int(linhas):])


def audios():
    if not AUDIOS.exists():
        return []
    fs = sorted(AUDIOS.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True)
    return [{"ficheiro": str(p), "kb": p.stat().st_size // 1024,
             "quando": datetime.fromtimestamp(p.stat().st_mtime).strftime("%Y-%m-%d %H:%M:%S")} for p in fs]


def dicionario(procurar=""):
    with db() as c:
        rows = c.execute("select ZTERM, ZSPOKENAS from ZDICTIONARYENTRY order by ZTERM collate nocase").fetchall()
    return [{"termo": t, "variantes": v} for t, v in rows if not procurar or procurar.lower() in (t + " " + (v or "")).lower()]


def adicionar_termo(termo, variantes=""):
    termo = termo.replace("|", " ").strip()
    if not termo:
        return "termo vazio"
    linha = termo + (f" | {variantes}" if variantes.strip() else "")
    return acrescentar("importar-dicionario.txt", [linha])


def snippets():
    with db() as c:
        return [{"gatilho": g, "texto": t} for g, t in c.execute("select ZTRIGGER, ZEXPANSION from ZSNIPPET order by ZTRIGGER")]


def adicionar_snippet(gatilho, texto):
    gatilho = gatilho.replace("|", " ").strip()
    if not gatilho or not texto.strip():
        return "gatilho e texto são obrigatórios"
    return acrescentar("importar-snippets.txt", [f"{gatilho} | {texto.strip().replace(chr(10), chr(92) + 'n')}"])


def estilo():
    d = definicoes()
    return {"preferencias": d.get("personalStyle", ""),
            "exemplos_de_correcoes": [{"antes": e[0], "depois": e[1]} for e in d.get("styleExamples", []) if len(e) == 2]}


def definir_estilo(texto):
    f = PASTA / "importar-estilo.txt"
    f.write_text(texto.strip() + "\n", encoding="utf-8")
    for _ in range(40):
        time.sleep(0.25)
        if not f.exists():
            return "preferências de estilo atualizadas na app"
    return "gravado; a app aplica assim que estiver aberta"


S = {"type": "string"}
N = {"type": "number"}
FERRAMENTAS = {
    "ditados": (ditados, "Ditados recentes da app de voz: transcrição, texto final, app de destino, erros, tempos, custo e caminho do áudio.",
                {"horas": N, "limite": N, "procurar": S}, []),
    "gasto": (gasto, "Gasto do OpenRouter na app de voz hoje e este mês.", {}, []),
    "registo": (registo, "Últimas linhas do registo de diagnóstico da app de voz (tempos, erros, aprendizagem).", {"linhas": N}, []),
    "audios": (audios, "Áudios guardados dos ditados (apagados ao fim de 24 h por omissão), com caminho para ouvir ou transcrever.", {}, []),
    "dicionario": (dicionario, "Termos do dicionário da app de voz (grafia certa e formas como a transcrição os escreve).", {"procurar": S}, []),
    "adicionar_termo": (adicionar_termo, "Acrescenta um termo ao dicionário da app de voz. variantes: formas erradas separadas por vírgulas.",
                        {"termo": S, "variantes": S}, ["termo"]),
    "snippets": (snippets, "Snippets da app de voz (dizes o gatilho, cola o texto).", {}, []),
    "adicionar_snippet": (adicionar_snippet, "Cria ou atualiza um snippet da app de voz.", {"gatilho": S, "texto": S}, ["gatilho", "texto"]),
    "estilo": (estilo, "Preferências de estilo e últimas correções que a pessoa fez a textos colados (o que a limpeza imita).", {}, []),
    "definir_estilo": (definir_estilo, "Substitui as preferências de estilo usadas pela limpeza da app de voz.", {"texto": S}, ["texto"]),
}


def responder(id_, result=None, error=None):
    msg = {"jsonrpc": "2.0", "id": id_}
    if error:
        msg["error"] = error
    else:
        msg["result"] = result
    sys.stdout.write(json.dumps(msg, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def main():
    for linha in sys.stdin:
        try:
            m = json.loads(linha)
        except Exception:
            continue
        metodo, id_ = m.get("method"), m.get("id")
        if id_ is None:
            continue  # notificações
        if metodo == "initialize":
            responder(id_, {"protocolVersion": m.get("params", {}).get("protocolVersion", "2025-06-18"),
                            "capabilities": {"tools": {}},
                            "serverInfo": {"name": "syntec-voice", "version": "1.0"}})
        elif metodo == "tools/list":
            responder(id_, {"tools": [{"name": n, "description": d,
                                       "inputSchema": {"type": "object", "properties": p, "required": r}}
                                      for n, (_, d, p, r) in FERRAMENTAS.items()]})
        elif metodo == "tools/call":
            nome = m["params"]["name"]
            args = m["params"].get("arguments") or {}
            try:
                res = FERRAMENTAS[nome][0](**args)
                texto = res if isinstance(res, str) else json.dumps(res, ensure_ascii=False, indent=1)
                responder(id_, {"content": [{"type": "text", "text": texto}]})
            except Exception as e:
                responder(id_, {"content": [{"type": "text", "text": f"erro: {e}"}], "isError": True})
        elif metodo == "ping":
            responder(id_, {})
        else:
            responder(id_, error={"code": -32601, "message": f"método desconhecido: {metodo}"})


if __name__ == "__main__":
    main()
