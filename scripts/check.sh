#!/usr/bin/env bash
# check.sh — Run every check this repo has, from one place.
#
# The pre-commit hook, a terminal, and CI all call this script, so a check that
# passes here has passed everywhere, and a check added here is a check the hook
# and CI run the same day. Nothing here starts or stops the server: the suite
# works against the stand-ins in tests/fakebin.
#
# Usage: ./scripts/check.sh [--online] [--full]
#   --online  also check the Hugging Face listing, which needs the network
#   --full    also run the changelog gate. It rewrites CHANGELOG.md from the
#             committed history and fails when the file disagrees, so it belongs
#             on a clean tree; CI uses it, the commit hook does not.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The checks walk the repo, so the working directory is the repo root.
cd "$SCRIPT_DIR/.." || exit 1

ONLINE=0
FULL=0
for arg in "$@"; do
    case "$arg" in
        --online) ONLINE=1 ;;
        --full)   FULL=1 ;;
        *) echo "Usage: ./scripts/check.sh [--online] [--full]" >&2; exit 1 ;;
    esac
done

# The files every check walks, in one list: a script added to the repo joins
# every check with it, and none of them can be missed by one check alone.
SHELL_FILES=()
while IFS= read -r f; do
    SHELL_FILES+=("$f")
done < <(
    {
        find ./bin ./scripts ./lib ./tests ./.claude/hooks ./.githooks ./tests/fakebin -maxdepth 1 -type f \
            \( -name '*.sh' -o -name 'pre-commit' -o -name 'pre-push' -o -name 'podman' -o -name 'curl' \) 2>/dev/null
    } | sed 's|^\./||' | sort -u
)

fail=0
step() { printf '\n== %s\n' "$1"; }

step "syntax (${#SHELL_FILES[@]} files)"
for f in "${SHELL_FILES[@]}"; do
    if ! bash -n "$f"; then
        echo "FAIL bash -n $f"
        fail=1
    fi
done
[ "$fail" -eq 0 ] && echo "ok   every script parses"

step "shellcheck"
if ! command -v shellcheck >/dev/null 2>&1; then
    echo "FAIL shellcheck is not installed — install it (sudo apt-get install shellcheck or equivalent)"
    fail=1
elif ! shellcheck -S warning "${SHELL_FILES[@]}"; then
    fail=1
else
    echo "ok   no warnings"
fi

step "test suite"
suite_args=()
[ "$ONLINE" -eq 1 ] && suite_args+=(--online)
if "$SCRIPT_DIR/../tests/run-tests.sh" "${suite_args[@]}"; then
    echo "ok   the suite passed"
else
    fail=1
fi

if [ "$FULL" -eq 1 ]; then
    step "changelog matches the committed history"
    if ! command -v git-cliff >/dev/null 2>&1; then
        echo "skipped: git-cliff is not installed here"
    elif ! "$SCRIPT_DIR/changelog.sh"; then
        fail=1
    elif ! git diff --exit-code CHANGELOG.md; then
        echo "FAIL CHANGELOG.md is stale — run ./scripts/changelog.sh and commit it"
        fail=1
    else
        echo "ok   CHANGELOG.md matches the history"
    fi

    step "README command table matches the command files"
    if ! command -v python3 >/dev/null 2>&1; then
        echo "skipped: python3 is not installed here"
    elif ! "$SCRIPT_DIR/readme.sh" --check; then
        echo "FAIL the command table is stale — run ./scripts/readme.sh and commit it"
        fail=1
    else
        echo "ok   the command table matches"
    fi
fi

echo ""
if [ "$fail" -ne 0 ]; then
    echo "Checks failed — nothing should be committed on top of this."
    exit 1
fi
echo "All checks passed."
