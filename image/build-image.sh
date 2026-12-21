#!/bin/bash
# Runs inside the build container (see image/build.sh): repo read-only at
# /src, work volume at /work, results to /out.
set -euo pipefail
SRC=/src IMG=/src/image WORK=/work OUT=/out

log() { printf '\033[1m== %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

step_test() { cd "$SRC" && python3 -B -m unittest discover -s tests; }

step_preview() { cd "$SRC" && python3 -B landevil.py --preview "$OUT/preview"; }

case ${1:-} in
    preview) step_preview ;;
    test) step_test ;;
    shell) exec bash ;;
    *) die "unknown step: ${1:-}" ;;
esac
