---
category: Server
description: Start the last used model and wait until it answers
aliases: run
order: 20
---

A hook normally answers this before it reaches you. If you see it, run "$HALOGEN_REPO_DIR/bin/models.sh" to see choices when no model was selected before, then run "$HALOGEN_REPO_DIR/bin/use.sh" with the last used installed model (see state/status) with a 600000 ms timeout and report the "Live: ..." line it prints. If HALOGEN_REPO_DIR is unset, ask the user for the Halogen Flash repo folder and use it in its place.
