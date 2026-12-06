---
category: Server
description: Manage NPU sidecar models (status/list/check/fetch/update/probe/serve/autostart)
argument-hint: [status|list|check|fetch|update|probe|host-check|serve|autostart ...]
order: 25
---

A hook normally answers this before it reaches you. If you see it, run "$HALOGEN_REPO_DIR/bin/npu.sh $ARGUMENTS" and present its output. Never start or stop the main model from this form unless the subcommand is serve and the user asked for it. If HALOGEN_REPO_DIR is unset, ask the user for the Halogen Flash repo folder and use it in its place.
