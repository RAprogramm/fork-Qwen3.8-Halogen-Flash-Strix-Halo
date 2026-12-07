#!/usr/bin/env bash
# lib/common.sh — the one entry every script sources. It only finds the repo
# root and pulls the parts in; no caller has to know which part holds the
# helper it calls.
#
#   output.sh    what the scripts say and ask
#   config.sh    config.env as data, the search service's settings
#   registry.sh  the model registry, containers, running state
#   logs.sh      start logs, detached processes
#   claude.sh    the installed plugin's copy of these scripts
#   images.sh    image references and versions
#   weights.sh   the Hugging Face weights

HFS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=lib/output.sh
. "$HFS_ROOT/lib/output.sh"

# shellcheck source=lib/config.sh
. "$HFS_ROOT/lib/config.sh"

# shellcheck source=lib/registry.sh
. "$HFS_ROOT/lib/registry.sh"

# shellcheck source=lib/state.sh
. "$HFS_ROOT/lib/state.sh"

# shellcheck source=lib/model_ui.sh
. "$HFS_ROOT/lib/model_ui.sh"

# shellcheck source=lib/preflight.sh
. "$HFS_ROOT/lib/preflight.sh"

# shellcheck source=lib/logs.sh
. "$HFS_ROOT/lib/logs.sh"

# shellcheck source=lib/claude.sh
. "$HFS_ROOT/lib/claude.sh"

# shellcheck source=lib/images.sh
. "$HFS_ROOT/lib/images.sh"

# shellcheck source=lib/weights.sh
. "$HFS_ROOT/lib/weights.sh"

# shellcheck source=lib/update_check.sh
. "$HFS_ROOT/lib/update_check.sh"

