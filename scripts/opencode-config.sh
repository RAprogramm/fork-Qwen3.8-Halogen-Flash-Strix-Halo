#!/usr/bin/env bash
# opencode-config.sh — Register Halogen Flash models in OpenCode config.
#
# Adds/updates a local OpenAI-compatible provider ("halogen") pointing at this
# server, and registers installed models for selection. Existing unrelated config
# is preserved.
#
# Usage:
#   ./scripts/opencode-config.sh sync [model]
#   ./scripts/opencode-config.sh remove <model>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

ACTION="${1:-sync}"
TARGET="${2:-}"
SETTINGS="${OPENCODE_CONFIG:-$HOME/.config/opencode/opencode.json}"

PORT="$(server_setting PORT)"
API_KEY="$(server_setting HALOGEN_API_KEY)"
[ -n "$PORT" ] || { echo "Halogen Flash is not configured yet. Run ./bin/setup.sh first."; exit 1; }

BASE_URL="http://127.0.0.1:${PORT}/v1"

HFS_API_KEY="$API_KEY" python3 - "$SETTINGS" "$ACTION" "$TARGET" "$BASE_URL" "$PORT" <<'PY'
import json, os, sys

path, action, target, base_url, port = sys.argv[1:6]
api_key = os.environ.get("HFS_API_KEY", "")
os.makedirs(os.path.dirname(path), exist_ok=True)

try:
    data = json.load(open(path))
except FileNotFoundError:
    data = {"$schema": "https://opencode.ai/config.json"}
except Exception as e:
    print(f"Error: cannot read {path}: {e}")
    sys.exit(1)

data.setdefault("$schema", "https://opencode.ai/config.json")
providers = data.setdefault("providers", {})
halogen = providers.setdefault("halogen", {})
halogen["name"] = "Halogen Flash"
halogen.setdefault("package", "@opencode/ai/providers/openai-compatible")
settings = halogen.setdefault("settings", {})
settings["baseURL"] = base_url
headers = halogen.setdefault("headers", {})
if api_key:
    halogen["env"] = ["HALOGEN_API_KEY"]
    headers["Authorization"] = "Bearer {env:HALOGEN_API_KEY}"
else:
    halogen.pop("env", None)
    if headers.get("Authorization") == "Bearer {env:HALOGEN_API_KEY}":
        headers.pop("Authorization", None)
    if not headers:
        halogen.pop("headers", None)
models = halogen.setdefault("models", {})

# known local model metadata (safe defaults)
known = {
    "qwen": {"name": "Qwen3.8-Flash-Next (Halogen)", "limit": {"context": 262144, "output": 32768}},
    "inkling": {"name": "Inkling (Halogen)", "limit": {"context": 524288, "output": 32768}},
    "flint": {"name": "Flint (Halogen)", "limit": {"context": 131072, "output": 32768}},
}

if action == "remove":
    if target:
        models.pop(target, None)
        if data.get("model") == f"halogen/{target}":
            # pick another registered halogen model or leave unset
            rest = [k for k in models.keys()]
            data["model"] = f"halogen/{rest[0]}" if rest else None
            if data["model"] is None:
                del data["model"]
        print(f"Removed halogen/{target} from OpenCode config")
    else:
        print("Usage: opencode-config.sh remove <model>")
        sys.exit(1)
elif action == "sync":
    if target:
        meta = known.get(target, {"name": f"{target} (Halogen)"})
        entry = models.setdefault(target, {})
        entry.update(meta)
        data["model"] = f"halogen/{target}"
        print(f"Set OpenCode model: halogen/{target}")
    else:
        # sync base provider only
        print("Synced Halogen provider in OpenCode config")
else:
    print(f"Unknown action: {action}")
    sys.exit(1)

# backup before changing existing config
if os.path.exists(path):
    bak = path + ".bak"
    try:
        with open(bak, "w") as f:
            json.dump(json.load(open(path)), f, indent=2)
            f.write("\n")
        os.chmod(bak, 0o600)
        print(f"Backup: {bak}")
    except Exception:
        pass
tmp = path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
print(f"Config: {path}")
PY
