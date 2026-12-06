#!/usr/bin/env bash
# help.sh — Build the Halogen Flash command listing from the plugin files.
#
# Every command is one markdown file in .claude-plugin/commands with a
# frontmatter block: description, optional argument-hint, optional aliases,
# optional order. The listing is generated from those files, so a new or
# edited command file changes the help by itself and the help can never
# drift from what the menu offers.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

COMMANDS_DIR="${1:-$SCRIPT_DIR/../.claude-plugin/commands}"
if [ "${1:-}" = "--markdown" ]; then
    shift
    COMMANDS_DIR="${1:-$SCRIPT_DIR/../.claude-plugin/commands}"
    HFS_HELP_FORMAT=markdown
else
    HFS_HELP_FORMAT=plain
fi
HFS_MODEL_KEYS="${MODEL_KEYS[*]}"
HFS_EXAMPLE_MODEL="${MODEL_KEYS[1]:-${MODEL_KEYS[0]}}"
export HFS_HELP_FORMAT HFS_MODEL_KEYS HFS_EXAMPLE_MODEL

python3 - "$COMMANDS_DIR" <<'PY'
import glob, os, re, sys

commands_dir = sys.argv[1]
models = os.environ["HFS_MODEL_KEYS"].split()
rows = []
for path in glob.glob(os.path.join(commands_dir, "*.md")):
    name = os.path.basename(path)[:-3]
    text = open(path, encoding="utf-8").read()
    front = re.match(r"^---\n(.*?)\n---", text, re.S)
    fields = dict(re.findall(r"^([A-Za-z-]+):[ \t]*(.*)$", front.group(1), re.M)) if front else {}
    cmd = f"/halogen:{name}"
    if fields.get("argument-hint"):
        cmd += " " + fields["argument-hint"]
    if fields.get("aliases"):
        cmd += f" ({fields['aliases']})"
    rows.append((int(fields.get("order", 50)), name, cmd, fields.get("description", ""),
                 fields.get("category", "Other")))
# The categories read in one stable order, so neither the table nor the
# plain listing ever mixes them.
cat_rank = {c: i for i, c in enumerate(["Server", "Models", "Setup", "Help"])}
rows.sort(key=lambda r: (cat_rank.get(r[4], 50), r[0], r[1]))

def cell(s):
    return s.replace("|", "\\|").replace("\n", " ")

if os.environ["HFS_HELP_FORMAT"] == "markdown":
    print("| Category | Command | Description |")
    print("|---|---|---|")
    for _, _, cmd, desc, cat in rows:
        print(f"| {cell(cat)} | `{cell(cmd)}` | {cell(desc) or '-'} |")
    raise SystemExit

width = max([len(r[2]) for r in rows] + [len("/halogen")]) + 2
print("Commands:")
previous_cat = None
for _, _, cmd, desc, cat in rows:
    if cat != previous_cat:
        print(f"\n{cat}:")
        previous_cat = cat
    print(f"  {cmd.ljust(width)}{desc}")
print()
print("  Bare /halogen shows what runs now; /halogen <command> works too")
print("  (answered by the hook, so it has no completion menu).")
print(f"  <model> is one of: {' '.join(models)}")
print(f"Example: /halogen:use {os.environ['HFS_EXAMPLE_MODEL']}")
PY
