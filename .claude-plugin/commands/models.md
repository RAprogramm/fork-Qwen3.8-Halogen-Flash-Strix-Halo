---
category: Models
description: Show model table (installed/running/last used) or remote Hugging Face catalog
argument-hint: [list|installed|available|running|remote]
order: 30
---

A hook normally answers this before it reaches you. If you see it, run "$HALOGEN_REPO_DIR/bin/models.sh $ARGUMENTS" and present its output. Default is the local model table; `remote` shows models published on Hugging Face. If HALOGEN_REPO_DIR is unset, ask the user for the Halogen Flash repo folder and use it in its place.
