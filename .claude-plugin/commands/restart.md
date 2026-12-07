---
category: Server
description: Restart the running (or last used) model so it picks up new settings
order: 22
aliases: reload
---

A hook normally answers this before it reaches you. If you see it, run the restart detached so your own answer survives the model going down: `setsid nohup "$HALOGEN_REPO_DIR/bin/use.sh" <model> --force </dev/null >/dev/null 2>&1 &` where `<model>` is the running model, or the last used model when nothing runs (see `"$HALOGEN_REPO_DIR/bin/status.sh"` / `"$HALOGEN_REPO_DIR/bin/models.sh"`). It stops the model, starts it again detached, and the model answers again in a few minutes; `/halogen status` shows when it is back. If HALOGEN_REPO_DIR is unset, ask the user for the Halogen Flash repo folder and use it in its place.
