#!/bin/bash
# Compila LocalRules real. Só lê a cópia indicada; nunca abre a base da app.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/sva-nv07.XXXXXX")
# Artefactos temporários preservados para inspeção.
echo "ARTEFACTOS=$work"
cat > "$work/CorrectionLearner.swift" <<'SWIFT'
// A guarda não usa aprendizagem. Falhar se o ensaio chegar a essa dependência.
enum CorrectionLearner {
    static func words(_ text: String) -> [String] { fatalError("Fora do ensaio") }
    static func fold(_ text: String) -> String { fatalError("Fora do ensaio") }
    static func similarity(_ a: String, _ b: String) -> Double { fatalError("Fora do ensaio") }
}
SWIFT
swiftc -swift-version 5 -module-cache-path "$work/cache" \
    Sources/Processing/LocalRules.swift "$work/CorrectionLearner.swift" \
    Scripts/Support/CleanupGuardTests.swift -o "$work/test"
python3 - "$work/test" <<'PY'
import hashlib
import json
from pathlib import Path
import sqlite3
import subprocess
import sys

copy = Path('/Users/rodrigosilva/syntec-system/otimizacao_2026-10-25/execucao/medicoes/NV-07/dados_copia.store')
before = hashlib.sha256(copy.read_bytes()).hexdigest()
with sqlite3.connect(copy.as_uri() + '?mode=ro', uri=True) as db:
    db.execute('PRAGMA query_only=ON')
    rows = [dict(zip(('id', 'raw', 'final', 'mode'), row)) for row in db.execute(
        'SELECT Z_PK, ZRAWTEXT, ZFINALTEXT, ZMODE FROM ZHISTORYENTRY ORDER BY Z_PK')]
result = subprocess.run([sys.argv[1]], input=json.dumps(rows).encode(), check=False)
after = hashlib.sha256(copy.read_bytes()).hexdigest()
assert before == after, 'A cópia foi alterada durante o ensaio'
print('COPIA_SHA256=' + after + ' INALTERADA', flush=True)
sys.exit(result.returncode)
PY
