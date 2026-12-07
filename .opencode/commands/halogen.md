---
description: Manage Halogen Flash server and models (status/start/stop/use/restart/serve/npu/models/installed/install/delete/init/help)
agent: build
---

Run this Halogen Flash command and report the result.

!`ROOT="${HALOGEN_REPO_DIR:-$(cat "$HOME/.config/halogen-flash/repo_root" 2>/dev/null)}"; if [ -z "$ROOT" ] || [ ! -x "$ROOT/bin/halogen.sh" ]; then echo "Halogen repo not found. Run ./scripts/integrations.sh --ask from the Halogen repo."; exit 1; fi; "$ROOT/bin/halogen.sh" $ARGUMENTS`

If no arguments were provided, show the status or help output and suggest the next command.
