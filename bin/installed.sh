#!/usr/bin/env bash
# installed.sh — Show models installed on this machine.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

echo "Installed models:"
echo ""
print_models_table installed
print_npu_models_table installed
