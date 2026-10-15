#!/bin/bash
# O ensaio da fase 3 inclui o núcleo e a escrita de blocos que este comando já verificava.
set -euo pipefail
exec /bin/bash "$(dirname "$0")/test-phase3-local.sh"
