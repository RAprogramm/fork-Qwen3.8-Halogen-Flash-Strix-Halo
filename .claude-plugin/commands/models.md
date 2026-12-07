---
category: Models
description: List main and NPU models with installed/running/last-used status
argument-hint: [list|installed|available|running|remote]
order: 30
---

A hook normally answers this before it reaches you. If you see it, run "$HALOGEN_REPO_DIR/bin/models.sh $ARGUMENTS" and present its output. Use `remote` to show the Hugging Face catalog. If HALOGEN_REPO_DIR is unset, ask the user for the Halogen Flash repo folder and use it in its place.
