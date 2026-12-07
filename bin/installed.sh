#!/usr/bin/env bash
# installed.sh — Compatibility wrapper: show installed models.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$SCRIPT_DIR/models.sh" installed
