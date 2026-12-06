#!/usr/bin/env bash
# readme.sh — regenerate the /halogen command table inside README.md from the
# plugin's command files, the same source bin/help.sh reads. The section
# between the markers is generated; everything around it is the author's.
# With --check it fails when the committed section no longer matches, so the
# README cannot drift from what the commands actually are — the changelog
# gate's rule, applied to the command table.
#
# Usage: scripts/readme.sh [--check]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MODE="write"
[ "${1:-}" = "--check" ] && MODE="check"

MARK_OPEN="<!-- commands:start -->"
MARK_CLOSE="<!-- commands:end -->"

table="$("$ROOT/bin/help.sh" --markdown)"

python3 - "$ROOT/README.md" "$table" "$MODE" "$MARK_OPEN" "$MARK_CLOSE" <<'PY'
import sys

path, table, mode, mark_open, mark_close = sys.argv[1:6]
text = open(path, encoding="utf-8").read()
section = f"{mark_open}\n{table}\n{mark_close}"

i = text.find(mark_open)
j = text.find(mark_close)
if i == -1 or j == -1 or j < i:
    print(f"readme.sh: the {mark_open} ... {mark_close} markers are missing in {path}")
    sys.exit(1)

current = text[i:j + len(mark_close)]
if mode == "check":
    if current == section:
        sys.exit(0)
    print("README command table is stale — run ./scripts/readme.sh and commit it.")
    sys.exit(1)

open(path, "w", encoding="utf-8").write(text[:i] + section + text[j + len(mark_close):])
PY
