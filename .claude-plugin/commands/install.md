---
category: Models
description: Prepare an installed/ready model entry (does not start the model)
argument-hint: <model>
order: 22
---

A hook normally answers this before it reaches you. If you see it, run "$HALOGEN_REPO_DIR/bin/install.sh $ARGUMENTS" and present its output. Do not start a heavy model from this command. If HALOGEN_REPO_DIR is unset, ask the user for the Halogen Flash repo folder and use it in its place.
