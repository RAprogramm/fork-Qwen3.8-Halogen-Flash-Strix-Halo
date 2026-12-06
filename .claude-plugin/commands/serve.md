---
category: Server
description: Serve only the NPU's small models — the big checkpoint stays on disk
order: 24
---

A hook normally answers this before it reaches you. If you see it, run "$HALOGEN_REPO_DIR/bin/npu.sh serve" with a 600000 ms timeout and report the "Served: ..." line: it starts the server with the small models named in config.env and no big checkpoint, on the same port, so search and voice work while the coding model sleeps. A full model already running holds that port, and the script says so instead of stopping it — only ./bin/run.sh or /halogen start takes the port back. If HALOGEN_REPO_DIR is unset, ask the user for the Halogen Flash repo folder and use it in its place.
