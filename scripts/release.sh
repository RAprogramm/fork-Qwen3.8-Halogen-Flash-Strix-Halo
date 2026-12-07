#!/usr/bin/env bash
# release.sh — Bump plugin version, regenerate changelog/README, run checks.
#
# Usage: ./scripts/release.sh <patch|minor|major|x.y.z>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUMP="${1:-}"

[ -n "$BUMP" ] || { echo "Usage: ./scripts/release.sh <patch|minor|major|x.y.z>" >&2; exit 1; }

current="$(python3 -c 'import json; print(json.load(open("'"$ROOT/.claude-plugin/plugin.json"'"))["version"])')"
IFS='.' read -r major minor patch <<<"$current"
case "$BUMP" in
  patch) patch=$((patch + 1)) ;;
  minor) minor=$((minor + 1)); patch=0 ;;
  major) major=$((major + 1)); minor=0; patch=0 ;;
  *.*.*) major="${BUMP%%.*}"; rest="${BUMP#*.}"; minor="${rest%%.*}"; patch="${rest#*.}" ;;
  *) echo "Unknown bump: $BUMP" >&2; exit 1 ;;
esac
new="$major.$minor.$patch"

python3 - "$ROOT/.claude-plugin/plugin.json" "$new" <<'PY'
import json, sys
path, version = sys.argv[1], sys.argv[2]
data = json.load(open(path))
data["version"] = version
open(path, "w").write(json.dumps(data, indent=2) + "\n")
PY

"$ROOT/scripts/readme.sh"
"$ROOT/scripts/changelog.sh"
"$ROOT/scripts/check.sh"
echo "Version: $current -> $new"
