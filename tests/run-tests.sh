#!/usr/bin/env bash
# tests/run-tests.sh — Checks the Halogen Flash scripts without touching the
# server. Read-only scripts run as themselves; the start/stop/switch paths
# run against the stand-in podman and curl in tests/fakebin, so the real
# server never notices the tests. Pass --online to also check the Hugging
# Face listing.
#
# Usage: ./tests/run-tests.sh [--online]
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/common.sh
. "$ROOT/lib/common.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

pass=0
fail=0

ok()  { echo "ok   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

# check <name> <expected-substring> <command...>
check() {
    local name="$1" want="$2"
    shift 2
    local out
    out=$("$@" 2>&1)
    if printf '%s' "$out" | grep -qF "$want"; then
        ok "$name"
    else
        bad "$name — expected to contain: $want"
        printf '%s\n' "$out" | sed 's/^/       | /'
    fi
}

# check_rc <name> <expected-code> <command...>
check_rc() {
    local name="$1" want="$2"
    shift 2
    "$@" >/dev/null 2>&1
    local rc=$?
    if [ "$rc" -eq "$want" ]; then
        ok "$name"
    else
        bad "$name — expected exit $want, got $rc"
    fi
}

echo "== syntax"
for f in "$ROOT"/bin/*.sh "$ROOT"/scripts/*.sh "$ROOT"/lib/*.sh "$ROOT/.claude/hooks/hfs-gate.sh" "$SCRIPT_DIR/run-tests.sh"; do
    check_rc "bash -n ${f#"$ROOT"/}" 0 bash -n "$f"
done

echo "== one source of checks"
[ -x "$ROOT/scripts/check.sh" ] && ok "check.sh is here and runnable" || bad "check.sh is missing or not executable"
[ -x "$ROOT/.githooks/pre-commit" ] && ok "the commit hook is runnable" || bad "the commit hook is not executable"
grep -q 'check\.sh' "$ROOT/.githooks/pre-commit" \
    && ok "the commit hook runs check.sh" || bad "the commit hook runs something else"
grep -q 'check\.sh' "$ROOT/.github/workflows/ci.yml" \
    && ok "CI runs the same script" || bad "CI keeps its own list of checks"
grep -q 'shellcheck -S\|run-tests' "$ROOT/.github/workflows/ci.yml" \
    && bad "CI still runs a check of its own" || ok "CI runs no check outside that script"

echo "== pre-push hook (a bare origin and two clones in the sandbox)"
[ -x "$ROOT/.githooks/pre-push" ] \
    && ok "the pre-push hook is runnable" || bad "the pre-push hook is missing or not executable"
PP="$SANDBOX/push"
git init -q --bare -b main "$PP/origin"
git init -q -b main "$PP/one"
git -C "$PP/one" config user.email t@t
git -C "$PP/one" config user.name t
git -C "$PP/one" remote add origin "$PP/origin"
printf 'one\n' >"$PP/one/f.txt"
git -C "$PP/one" add f.txt
git -C "$PP/one" commit -qm base
git -C "$PP/one" push -q -u origin main
git clone -q "$PP/origin" "$PP/two"
git -C "$PP/two" config user.email t@t
git -C "$PP/two" config user.name t
cp "$ROOT/.githooks/pre-push" "$PP/one/.git/hooks/pre-push"
printf 'changelog\n' >"$PP/two/CHANGELOG.md"
git -C "$PP/two" add CHANGELOG.md
git -C "$PP/two" commit -qm changelog
git -C "$PP/two" push -q origin main
printf 'two\n' >"$PP/one/f.txt"
git -C "$PP/one" commit -qam mine
if git -C "$PP/one" push origin main >/dev/null 2>&1; then
    bad "the push behind a changelog commit was not stopped"
else
    ok "the push behind a changelog commit is stopped with the branch rebased"
fi
[ "$(git -C "$PP/one" log --format=%s -2 | head -1)" = "mine" ] \
    && [ "$(git -C "$PP/one" log --format=%s -2 | tail -1)" = "changelog" ] \
    && ok "the branch sits on the changelog commit now" || bad "the rebase did not land the branch on origin"
git -C "$PP/one" push -q origin main \
    && ok "the second push is a fast-forward and lands" || bad "the second push was refused"
git -C "$PP/two" pull -q --rebase origin main
printf 'foreign\n' >"$PP/two/foreign.txt"
git -C "$PP/two" add foreign.txt
git -C "$PP/two" commit -qm other
git -C "$PP/two" push -q origin main
printf 'three\n' >"$PP/one/f.txt"
git -C "$PP/one" commit -qam mine2
if git -C "$PP/one" push origin main >/dev/null 2>&1; then
    bad "a push behind someone else's work went through"
else
    ok "a foreign commit stops the push without a rebase"
fi
[ "$(git -C "$PP/one" log --format=%s -2 | head -1)" = "mine2" ] \
    && [ "$(git -C "$PP/one" log --format=%s -2 | tail -1)" = "mine" ] \
    && ok "the branch stayed where it was" || bad "the hook rebased over foreign work"

echo "== registry (single source of truth)"
if [ "${#MODEL_KEYS[@]}" -ge 1 ]; then
    ok "MODEL_KEYS lists ${#MODEL_KEYS[@]} models"
else
    bad "MODEL_KEYS is empty"
fi
for key in "${MODEL_KEYS[@]}"; do
    declare -n c="MODEL_CONTAINER_$key"
    declare -n l="MODEL_LABEL_$key"
    declare -n i="MODEL_IMAGE_$key"
    [ -n "$c" ] && ok "container for $key: $c" || bad "container for $key is empty"
    [ -n "$l" ] && ok "label for $key: $l" || bad "label for $key is empty"
    [ -n "$(model_dir "$key")" ] && ok "folder for $key resolves" || bad "folder for $key is empty"
    is_model_key "$key" && ok "$key is a known model key" || bad "$key is not recognized"
    unset -n c l i
done
is_model_key nosuchmodel && bad "an invented key was accepted" || ok "an invented key is rejected"
spelled="$(grep -lnE '"halogen-flash"|"halogen-inkling"' "$ROOT"/bin/*.sh "$ROOT"/scripts/*.sh | tr '\n' ' ')"
[ -z "$spelled" ] && ok "no script outside the registry spells a container name" \
    || bad "container names spelled outside the registry: $spelled"
grep -q 'CONTAINER_NAME=' "$ROOT/bin/refresh.sh" \
    && bad "refresh.sh names a container of its own" || ok "refresh.sh asks the registry what runs"

echo "== config reading"
if [ -f "$ROOT/config.env" ]; then
    want_port="$(grep -m1 '^PORT=' "$ROOT/config.env" | cut -d= -f2-)"
    [ "$(server_setting PORT)" = "$want_port" ] && ok "port comes from config.env" || bad "port does not match config.env"
else
    [ -z "$(server_setting PORT)" ] && ok "no config.env means no port (no guessing)" || bad "port invented without config.env"
fi

echo "== machine-level config fallback"
FALLBACK_HOME="$SANDBOX/fbhome"
mkdir -p "$FALLBACK_HOME/.config/halogen-flash" "$SANDBOX/nocfg/lib"
cp -r "$ROOT/lib/." "$SANDBOX/nocfg/lib/"
printf 'PORT=7777\n' > "$FALLBACK_HOME/.config/halogen-flash/config.env"
fb_port=$(HOME="$FALLBACK_HOME" bash -c ". '$SANDBOX/nocfg/lib/common.sh'; server_setting PORT")
[ "$fb_port" = "7777" ] && ok "server_setting falls back to the machine config" || bad "fallback port wrong: $fb_port"
cp -r "$ROOT/bin" "$ROOT/scripts" "$SANDBOX/nocfg/"
cp -r "$ROOT/.claude" "$SANDBOX/nocfg/"
nocfg_status=$(env -u HALOGEN_REPO_DIR HOME="$FALLBACK_HOME" bash -c "printf '{\"prompt\":\"/halogen status\"}' | '$SANDBOX/nocfg/.claude/hooks/hfs-gate.sh'")
printf '%s' "$nocfg_status" | grep -qF "not set up on this machine" && bad "status ignores the machine config" || ok "status counts the machine config as set up"

echo "== error paths (nothing is started or stopped)"
check "run.sh rejects an unknown argument" "unknown argument" "$ROOT/bin/run.sh" nosuchmodel
check_rc "run.sh unknown argument exits 1" 1 "$ROOT/bin/run.sh" nosuchmodel
check "use.sh rejects an unknown model" "Unknown model" "$ROOT/bin/use.sh" nosuchmodel
check_rc "use.sh unknown exits 1" 1 "$ROOT/bin/use.sh" nosuchmodel
check "delete.sh without a name shows usage" "Usage:" "$ROOT/bin/delete.sh"
check_rc "delete.sh without a name exits 1" 1 "$ROOT/bin/delete.sh"
check "delete.sh rejects an unknown model" "Usage:" "$ROOT/bin/delete.sh" nosuchmodel

echo "== gate (answers without a model)"
# gate_prompt <prompt> — the gate's answer for one prompt. Claude Code's own
# records stay out of the way: the sandbox home holds no plugin install, so the
# copy under test is the one that answers.
GATE_HOME="$SANDBOX/gatehome"
mkdir -p "$GATE_HOME"
gate_prompt() {
    printf '{"prompt":"%s"}' "$1" | HOME="$GATE_HOME" "$ROOT/.claude/hooks/hfs-gate.sh"
}
gate_out=$(gate_prompt "hello there")
[ -z "$gate_out" ] && ok "an ordinary prompt passes through" || bad "ordinary prompt was blocked: $gate_out"
check "gate help lists the commands" "Commands:" gate_prompt "/halogen help"
help_gate_out=$(gate_prompt "/halogen help")
for key in "${MODEL_KEYS[@]}"; do
    printf '%s' "$help_gate_out" | grep -q "$key" && ok "gate help names the model key $key" || bad "gate help omits $key"
done
check "gate help offers restart" "/halogen:restart" gate_prompt "/halogen help"
check "gate help shows argument levels" "[confirm]" gate_prompt "/halogen help"

echo "== help generator"
help_out="$("$ROOT/bin/help.sh")"
missing=""
for f in "$ROOT"/.claude-plugin/commands/*.md; do
    stem="$(basename "$f" .md)"
    printf '%s' "$help_out" | grep -q "/halogen:$stem" || missing="$missing $stem"
done
[ -z "$missing" ] && ok "help lists every command file" || bad "help is missing:$missing"
check "help shows aliases" "(reload)" "$ROOT/bin/help.sh"
check "help shows argument hints" "[confirm]" "$ROOT/bin/help.sh"
check "gate rejects an unknown command" "Unknown command" gate_prompt "/halogen nosuch"
check "gate passes a wildcard as a plain name" "Unknown model" gate_prompt "/halogen use *"
check "the namespaced status form works" "Halogen Flash" gate_prompt "/halogen:status"
colon_out=$(gate_prompt "/halogen:help")
space_out=$(gate_prompt "/halogen help")
[ "$colon_out" = "$space_out" ] && ok "colon and space forms answer identically" || bad "colon and space forms differ"
hfs_out=$(gate_prompt "hfs help")
[ -z "$hfs_out" ] && ok "hfs is no longer intercepted" || bad "hfs still intercepted a prompt"
check "the doubled legacy form is rejected" "Unknown command" gate_prompt "/halogen:halogen help"
ts_spaced=$(gate_prompt "/halogen help ")
ts_plain=$(gate_prompt "/halogen help")
[ "$ts_spaced" = "$ts_plain" ] && ok "a trailing space does not break a command" || bad "a trailing space changed the answer"
stale_out=$(HALOGEN_REPO_DIR="$SANDBOX/does-not-exist" HOME="$GATE_HOME" bash -c "printf '{\"prompt\":\"/halogen status\"}' | '$ROOT/.claude/hooks/hfs-gate.sh'")
printf '%s' "$stale_out" | grep -qF "folder is missing" && ok "a stale repo pointer is reported, not crashed on" || { bad "stale repo pointer crashed silently"; printf '%s\n' "$stale_out" | sed 's/^/       | /'; }
check "a word starting like use is rejected" "Unknown command" gate_prompt "/halogen used"
check "a word starting like delete is rejected" "Unknown command" gate_prompt "/halogen deleteX qwen"

echo "== gate (one answer for one prompt)"
# Two copies of the gate can be registered for one prompt: this folder's own
# settings and an installed plugin. Exactly one may answer. The sandbox holds a
# plugin install whose copy of the gate is old (no marker) and one that is new.
mkdir -p "$SANDBOX/oldgate/.claude/hooks" "$SANDBOX/newgate/.claude/hooks"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SANDBOX/oldgate/.claude/hooks/hfs-gate.sh"
cp "$ROOT/.claude/hooks/hfs-gate.sh" "$SANDBOX/newgate/.claude/hooks/hfs-gate.sh"
chmod +x "$SANDBOX/oldgate/.claude/hooks/hfs-gate.sh"
mkdir -p "$GATE_HOME/.claude/plugins"
printf '{"enabledPlugins":{"halogen@ra":true}}\n' > "$GATE_HOME/.claude/settings.json"
write_plugin_record() {
    printf '{"plugins":{"halogen@ra":[{"installPath":"%s"}]}}\n' "$1" \
        > "$GATE_HOME/.claude/plugins/installed_plugins.json"
}
write_plugin_record "$SANDBOX/oldgate"
old_copy=$(gate_prompt "/halogen help")
[ -z "$old_copy" ] && ok "the repo copy leaves the prompt to an older plugin copy" \
    || bad "both copies answer while the plugin copy is old"
write_plugin_record "$SANDBOX/newgate"
new_copy=$(gate_prompt "/halogen help")
printf '%s' "$new_copy" | grep -qF "Commands:" \
    && ok "the repo copy answers once the plugin copy defers" \
    || { bad "nobody answered once the plugin copy defers"; printf '%s\n' "$new_copy" | sed 's/^/       | /'; }
new_copy_out=$(printf '{"prompt":"/halogen help","cwd":"%s"}' "$ROOT" \
    | HOME="$GATE_HOME" CLAUDE_PLUGIN_ROOT="$SANDBOX/newgate" "$ROOT/.claude/hooks/hfs-gate.sh")
[ -z "$new_copy_out" ] && ok "a plugin copy with the marker leaves a repo prompt to the repo" \
    || bad "the plugin copy answered a prompt the repo was to answer"
else_home=$(printf '{"prompt":"/halogen help","cwd":"/tmp"}' \
    | HOME="$GATE_HOME" CLAUDE_PLUGIN_ROOT="$SANDBOX/newgate" "$ROOT/.claude/hooks/hfs-gate.sh")
printf '%s' "$else_home" | grep -qF "Commands:" \
    && ok "the plugin copy answers outside the repo folder" \
    || bad "the plugin copy left a prompt from another folder to nobody"

echo "== search service"
[ -n "$HFS_SEARCH_CONTAINER" ] && ok "search service has a name" || bad "search service name is empty"
if [ -n "$(server_setting PORT)" ]; then
    case "$(search_url)" in
        http://127.0.0.1:*) ok "search url follows the server's port" ;;
        *) bad "search url wrong: $(search_url)" ;;
    esac
else
    [ -z "$(search_url)" ] && ok "no config.env means no search url (no guessing)" || bad "search url invented without config.env"
fi
check "search.sh status reports" "Search service:" "$ROOT/bin/search.sh" status
check "search.sh rejects an unknown action" "Usage:" bash -c "'$ROOT/bin/search.sh' nosuch 2>&1"
check_rc "search.sh unknown exits 1" 1 bash -c "'$ROOT/bin/search.sh' nosuch 2>&1"

echo "== lifecycle (stand-in podman and curl; the real server is untouched)"
FAKEBIN="$SCRIPT_DIR/fakebin"
# The scripts under test run from a copy of the repo so their side effects
# (settings folders, logs) land in the sandbox; config.env is copied so the
# scripts read the same settings they would at home.
REPO="$SANDBOX/repo"
mkdir -p "$REPO"
cp -r "$ROOT/bin" "$ROOT/scripts" "$ROOT/lib" "$ROOT/.claude" "$ROOT/.claude-plugin" "$ROOT/config.env" "$REPO/"
export FAKE_PODMAN_STATE="$SANDBOX/state"
export FAKE_PODMAN_LOG="$SANDBOX/log"
export HFS_SKIP_UPDATE_CHECK=1
# Scripts that start the search service write their settings at machine
# level; the lifecycle tests get a sandbox home so nothing lands in the
# real one. The models folder is there too for runs without a config.env.
mkdir -p "$SANDBOX/lifehome/models/halogen/qwen"
# fakes <command> — the command with the stand-in podman and curl first on its
# path, and with the state and cache folders inside the sandbox: a start log or
# a manifest copy belongs to the test, not to the machine.
fakes() {
    env PATH="$FAKEBIN:$PATH" XDG_STATE_HOME="$SANDBOX/lifehome/.local/state" \
        XDG_CACHE_HOME="$SANDBOX/lifehome/.cache" HFS_SKIP_PREFLIGHT=1 "$@"
}
fake_reset() { : > "$FAKE_PODMAN_STATE"; : > "$FAKE_PODMAN_LOG"; }
fake_state() { printf '%s\n' "$@" > "$FAKE_PODMAN_STATE"; }

fake_reset; fake_state "halogen-flash running" "halogen-search running"
check "stop clears the search service first" "Stopping the search service" fakes "$REPO/bin/stop.sh"
if grep -m1 '^podman stop' "$FAKE_PODMAN_LOG" | grep -q halogen-search; then
    ok "the search service goes down before the model"
else
    bad "the model was stopped first — podman would refuse and block"
fi
grep -q '^halogen-flash exited' "$FAKE_PODMAN_STATE" \
    && ok "the model stops once the dependent is gone" || bad "the model never stopped"

fake_reset; fake_state "halogen-flash exited"
check "stop clears a stopped leftover" "Removing stopped" fakes "$REPO/bin/stop.sh"

fake_reset
check "stop with nothing running says so" "No running Halogen Flash" fakes "$REPO/bin/stop.sh"

fake_reset; fake_state "halogen-flash running rm alone"
check "status names the small models served alone" "the NPU models alone" fakes "$REPO/bin/status.sh"

# The device seam stands in for /dev/accel/accel0: a CI runner has no NPU,
# and these two checks test the port rules, not the device gate.
fake_reset; fake_state "halogen-flash running rm alone"
check "serve says the small models are served already" "served already" \
    fakes env HALOGEN_NPU_DEVICE=/dev/null "$REPO/bin/npu.sh" serve

fake_reset; fake_state "halogen-flash running"
check "serve yields the port to a full model" "Run ./bin/stop.sh first" \
    fakes env HALOGEN_NPU_DEVICE=/dev/null "$REPO/bin/npu.sh" serve

fake_reset; fake_state "halogen-flash running rm alone" "halogen-search running -"
check "a bare start fills the empty slot" "runs without a checkpoint" \
    fakes env HOME="$SANDBOX/lifehome" "$REPO/bin/run.sh"

fake_reset; fake_state "halogen-flash running rm alone" "halogen-search running -"
check "use fills the empty slot instead of calling it already running" \
    "runs without a checkpoint" \
    fakes env HOME="$SANDBOX/lifehome" READY_TIMEOUT=60 "$REPO/bin/use.sh" qwen
sleep 2
grep -q '^halogen-flash running rm' "$FAKE_PODMAN_STATE" \
    && ok "the model took the port the small models held" || bad "the model never took the port"

fake_reset; fake_state "halogen-flash running rm alone"
check "status lists every small model, not the one /health calls main" \
    "qwen3-asr-0.6b" \
    fakes env FAKE_MODELS="decider-0.8b,qwen3-asr-0.6b" FAKE_HEALTH="decider-0.8b" "$REPO/bin/status.sh"

fake_reset; fake_state "halogen-flash running"
check "gate serve reaches the serve command" "Run ./bin/stop.sh first" \
    fakes env HOME="$SANDBOX/lifehome" HALOGEN_NPU_DEVICE=/dev/null bash -c \
    "printf '{\"prompt\":\"/halogen serve\"}' | '$REPO/.claude/hooks/hfs-gate.sh'"

fake_reset
check "switch.sh hands the work to use.sh" "Unknown model" fakes "$REPO/bin/switch.sh" nosuchmodel

fake_reset; fake_state "halogen-flash running rm" "halogen-search running -"
check "use --force restarts the same model" "Live:" fakes env HOME="$SANDBOX/lifehome" READY_TIMEOUT=60 "$REPO/bin/use.sh" qwen --force
sleep 2
grep -q '^halogen-flash running' "$FAKE_PODMAN_STATE" \
    && ok "the model is up again" || bad "the model never came back"
# The service comes up beside the model, while it loads: run.sh starts it, so it
# arrives on every start path, not only the one that goes through use.sh.
for _ in $(seq 10); do
    grep -q 'run -d --name halogen-search' "$FAKE_PODMAN_LOG" && break
    sleep 1
done
grep -q '^halogen-search running' "$FAKE_PODMAN_STATE" \
    && ok "the search service comes back with the model" || bad "the search service stayed down"

fake_reset
check "a start that dies names the log its reason is in" "stopped before the model answered" \
    fakes env HOME="$SANDBOX/lifehome" READY_TIMEOUT=30 FAKE_CURL_FAIL=1 \
    FAKE_PODMAN_NO_RUN=1 "$REPO/bin/use.sh" qwen --force
check_rc "a dead start exits 1" 1 \
    fakes env HOME="$SANDBOX/lifehome" READY_TIMEOUT=30 FAKE_CURL_FAIL=1 \
    FAKE_PODMAN_NO_RUN=1 "$REPO/bin/use.sh" qwen --force
ls "$SANDBOX/lifehome/.local/state/halogen-flash/logs"/start-*.log >/dev/null 2>&1 \
    && ok "a detached start keeps its output where it can be read" \
    || bad "the detached start wrote no log"

# A start that is still working must not be mistaken for a dead one: the fake
# holds the container open, so use.sh waits and then gives up on the clock.
fake_reset
check "a start that never answers gives up when the clock runs out" "did not answer" \
    fakes env HOME="$SANDBOX/lifehome" READY_TIMEOUT=2 FAKE_CURL_FAIL=1 \
    FAKE_PODMAN_HOLD=20 "$REPO/bin/use.sh" qwen --force
check "a start still coming up says where to watch it" "still coming up" \
    fakes env HOME="$SANDBOX/lifehome" READY_TIMEOUT=2 FAKE_CURL_FAIL=1 \
    FAKE_PODMAN_HOLD=20 "$REPO/bin/use.sh" qwen --force

fake_reset
check "use refuses to start without a port to wait on" "no port in config.env" \
    fakes env HOME="$SANDBOX/lifehome" bash -c \
    "mkdir -p '$SANDBOX/noport' && cp -r '$ROOT/bin' '$ROOT/scripts' '$ROOT/lib' '$SANDBOX/noport/' && \
     grep -v '^PORT=' '$REPO/config.env' > '$SANDBOX/noport/config.env' && \
     '$SANDBOX/noport/bin/use.sh' qwen"
check_rc "no port means no start, not a stopped server" 1 \
    fakes env HOME="$SANDBOX/lifehome" bash -c \
    "grep -v '^PORT=' '$REPO/config.env' > '$SANDBOX/noport/config.env' && \
     '$SANDBOX/noport/bin/use.sh' qwen"

fake_reset; fake_state "halogen-flash running rm" "halogen-search running -"
check "search.sh start leaves a running service alone" "up." \
    fakes env HOME="$SANDBOX/lifehome" "$REPO/bin/search.sh" start
if grep -q '^podman run' "$FAKE_PODMAN_LOG"; then
    bad "a second start rebuilt a service that was already up"
else
    ok "a second start rebuilds nothing"
fi

fake_reset
# run.sh owns the search service: whatever starts the model brings it up, so a
# search configured in config.env is never silently missing.
fakes env HOME="$SANDBOX/lifehome" "$REPO/bin/run.sh" >/dev/null 2>&1
for _ in $(seq 10); do
    grep -q 'run -d --name halogen-search' "$FAKE_PODMAN_LOG" && break
    sleep 1
done
grep -q 'run -d --name halogen-search' "$FAKE_PODMAN_LOG" \
    && ok "a bare ./bin/run.sh brings the search service up beside the model" \
    || bad "a bare ./bin/run.sh left the search service down"

echo "== start logs"
LOGBOX="$SANDBOX/logbox"
mkdir -p "$LOGBOX"
for i in $(seq -w 1 14); do printf 'x\n' > "$LOGBOX/start-2026-01-01-00-$i.log"; done
bash -c ". '$ROOT/lib/common.sh'; prune_start_logs '$LOGBOX'"
left=$(ls "$LOGBOX" 2>/dev/null | wc -l)
[ "$left" -eq 10 ] && ok "only the newest ten start logs are kept" || bad "$left logs left instead of 10"
bash -c ". '$ROOT/lib/common.sh'; prune_start_logs '$SANDBOX/no-such-folder'" \
    && ok "pruning a folder that is not there says nothing" || bad "pruning a missing folder failed"
MIXBOX="$SANDBOX/mixbox"
mkdir -p "$MIXBOX"
for i in $(seq -w 1 4); do printf 'x\n' > "$MIXBOX/start-2026-01-01-00-$i.log"; done
for i in $(seq -w 1 4); do printf 'x\n' > "$MIXBOX/restart-2026-01-01-01-$i.log"; done
for i in $(seq -w 1 4); do printf 'x\n' > "$MIXBOX/setup-2026-01-01-02-$i.log"; done
bash -c ". '$ROOT/lib/common.sh'; prune_start_logs '$MIXBOX'"
left=$(ls "$MIXBOX" 2>/dev/null | wc -l)
[ "$left" -eq 10 ] && ok "restart and setup logs are pruned with the rest" || bad "$left logs left instead of 10"
for kind in start restart setup; do
    kept="$(find "$MIXBOX" -name "${kind}-*.log" | wc -l)"
    [ "$kept" -gt 0 ] && ok "the newest ${kind} log survives the prune" \
        || bad "no ${kind} log survived"
done

echo "== the scripts agree with each other"
# A command the plugin offers and the dispatcher does not know answers "Unknown
# command" — the one gap a new command file can open on its own.
gate_missing="$(python3 - "$ROOT/bin/halogen.sh" "$ROOT/.claude-plugin/commands" <<'PY'
import glob, os, re, sys
patterns = set()
for line in open(sys.argv[1]):
    m = re.match(r"^    ([^)=]*)\)", line)
    if not m:
        continue
    for part in m.group(1).split("|"):
        if re.fullmatch(r"[a-z]+", part.strip().strip('"')):
            patterns.add(part.strip().strip('"'))
missing = []
for path in sorted(glob.glob(os.path.join(sys.argv[2], "*.md"))):
    name = os.path.basename(path)[:-3]
    if name not in patterns:
        missing.append(name)
print(" ".join(missing))
PY
)"
[ -z "$gate_missing" ] && ok "every command file has a branch in the dispatcher" \
    || bad "commands the dispatcher never answers:$gate_missing"
no_desc=""
for f in "$ROOT"/.claude-plugin/commands/*.md; do
    grep -q '^description: ' "$f" || no_desc="$no_desc $(basename "$f")"
done
[ -z "$no_desc" ] && ok "every command file says what it does" \
    || bad "command files with no description:$no_desc"

# The login unit must ask for the network, not merely order itself after it,
# and a start that fails at boot has to be tried again.
grep -q 'Wants=network-online.target' "$ROOT/bin/npu.sh" \
    && ok "the login unit asks for the network" \
    || bad "the login unit can run before the network exists"
grep -q 'Restart=on-failure' "$ROOT/bin/npu.sh" \
    && ok "the login unit retries a start that failed" \
    || bad "the login unit fails once and stays down"

# setup.sh and npu.sh must want the same IOMMU state: amd_iommu=off is the same
# GPU speed with the NPU hidden from its driver, so asking for it breaks the
# small models on every machine that follows setup's advice.
expected_block="$(sed -n '/^EXPECTED_PARAMS=(/,/^)/p' "$ROOT/bin/setup.sh")"
printf '%s' "$expected_block" | grep -q 'iommu.passthrough=1' \
    && ok "setup asks for the IOMMU state the NPU needs" \
    || bad "setup does not ask for iommu.passthrough=1"
printf '%s' "$expected_block" | grep -q 'amd_iommu=off' \
    && bad "setup still asks for the param that hides the NPU" \
    || ok "setup never asks for amd_iommu=off"

echo "== machine-level settings"
# A plugin cache folder holds no config.env, and the settings setup wrote there
# live on at machine level. Every script reads them the same way, run.sh
# included: it is the one that starts the server.
FBCOPY="$SANDBOX/fbcopy"
mkdir -p "$FBCOPY" "$SANDBOX/fbhome2/.config/halogen-flash" "$SANDBOX/fbmodels"
cp -r "$ROOT/bin" "$ROOT/scripts" "$ROOT/lib" "$FBCOPY/"
{
    printf 'BIND_HOST=127.0.0.1\nPORT=8731\n'
    printf 'MODELS_DIR=%s\n' "$SANDBOX/fbmodels"
    printf 'HALOGEN_IMAGE=halogen:test\n'
} > "$SANDBOX/fbhome2/.config/halogen-flash/config.env"
fake_reset
fb_out="$(fakes env HOME="$SANDBOX/fbhome2" "$FBCOPY/bin/run.sh" qwen 2>&1)"
if printf '%s' "$fb_out" | grep -qF "config.env not found"; then
    bad "run.sh ignores the machine-level settings"
else
    ok "run.sh reads the machine-level settings when its folder has none"
fi
printf '%s' "$fb_out" | grep -qF "Endpoint:" \
    && ok "the machine-level settings are enough to start" \
    || { bad "run.sh did not start from the machine-level settings"; printf '%s\n' "$fb_out" | sed 's/^/       | /'; }

fake_reset
check "run.sh rejects a weights folder it cannot mount" "must be an absolute path" \
    fakes env HOME="$SANDBOX/lifehome" bash -c \
    "mkdir -p '$SANDBOX/relrepo' && cp -r '$ROOT/bin' '$ROOT/scripts' '$ROOT/lib' '$SANDBOX/relrepo/' && \
     sed 's|^MODELS_DIR=.*|MODELS_DIR=models|' '$REPO/config.env' > '$SANDBOX/relrepo/config.env' && \
     '$SANDBOX/relrepo/bin/run.sh' qwen"

echo "== the NPU knobs reach both shapes"
# The memory floor config.env sets guards the host either way, so serve must
# pass it on and not only let run.sh do it.
FLOOR_REPO="$SANDBOX/floorrepo"
mkdir -p "$FLOOR_REPO"
cp -r "$ROOT/bin" "$ROOT/scripts" "$ROOT/lib" "$FLOOR_REPO/"
{
    printf 'BIND_HOST=127.0.0.1\nPORT=8731\n'
    printf 'MODELS_DIR=%s\n' "$SANDBOX/lifehome/models/halogen/qwen"
    printf 'HALOGEN_IMAGE=halogen:test\nHALOGEN_NPU_MODELS=decider-0.8b\n'
    printf 'HALOGEN_NPU_HOST_FLOOR_GIB=40\n'
} > "$FLOOR_REPO/config.env"
fake_reset
fakes env HOME="$SANDBOX/lifehome" HALOGEN_NPU_DEVICE=/dev/null \
    "$FLOOR_REPO/bin/npu.sh" serve >/dev/null 2>&1
grep -qF 'HALOGEN_NPU_HOST_FLOOR_GIB=40' "$FAKE_PODMAN_LOG" \
    && ok "the memory floor reaches a server with no checkpoint" \
    || bad "serve dropped the memory floor config.env names"
# A name the image's manifest does not carry is a folder of your own: its size
# is measured, not guessed, and the start goes on.
grep -q '^halogen-flash running' "$FAKE_PODMAN_STATE" \
    && ok "a model the manifest does not list does not stop the start" \
    || bad "serve gave up on a model named outside the manifest"

echo "== search settings survive a plugin update"
SEARCH_HOME="$SANDBOX/searchhome"
SEARCH_REPO="$SANDBOX/searchrepo"
mkdir -p "$SEARCH_HOME" "$SEARCH_REPO"
cp -r "$ROOT/bin" "$ROOT/scripts" "$ROOT/lib" "$SEARCH_REPO/"
printf 'PORT=8081\n' > "$SEARCH_REPO/config.env"
fake_reset; fake_state "halogen-flash running"
fakes env HOME="$SEARCH_HOME" "$SEARCH_REPO/bin/search.sh" start >/dev/null 2>&1
if [ -f "$SEARCH_HOME/.config/halogen-flash/search/settings.yml" ]; then
    ok "the search settings live in the machine folder"
else
    bad "the search settings landed in the script folder instead"
fi
[ ! -e "$SEARCH_REPO/search" ] \
    && ok "nothing search-related lands in the script folder" \
    || bad "the search settings still land in the script folder"
[ -f "$SEARCH_HOME/.config/halogen-flash/.search-secret" ] \
    && ok "the secret lives beside the machine config" \
    || bad "the secret is not beside the machine config"
if grep -m1 '^podman run' "$FAKE_PODMAN_LOG" | grep -qF "$SEARCH_HOME/.config/halogen-flash/search"; then
    ok "the service mounts the machine folder"
else
    bad "the service still mounts the script folder"
fi

fake_reset; fake_state "halogen-flash running" "halogen-search running"
OLD_HOME="$SANDBOX/oldhome"
OLD_REPO="$SANDBOX/oldrepo"
mkdir -p "$OLD_HOME" "$OLD_REPO/search"
cp -r "$ROOT/bin" "$ROOT/scripts" "$ROOT/lib" "$OLD_REPO/"
printf 'PORT=8081\n' > "$OLD_REPO/config.env"
printf 'old settings\n' > "$OLD_REPO/search/settings.yml"
printf 'oldsecret\n' > "$OLD_REPO/.search-secret"
fakes env HOME="$OLD_HOME" "$OLD_REPO/bin/search.sh" start >/dev/null 2>&1
if grep -q "old settings" "$OLD_HOME/.config/halogen-flash/search/settings.yml" 2>/dev/null; then
    ok "settings left in an old folder are carried to the machine folder"
else
    bad "old settings were not carried over"
fi
if [ ! -e "$OLD_REPO/search" ] && [ ! -e "$OLD_REPO/.search-secret" ]; then
    ok "the old copies are gone"
else
    bad "old copies remain behind"
fi

fake_reset; fake_state "halogen-flash running rm"
mkdir -p "$SANDBOX/home/models/halogen/inkling"
check "run.sh starts a second registry model" "Starting Inkling" \
    fakes env HOME="$SANDBOX/home" "$REPO/bin/run.sh" inkling
grep -q '^halogen-flash ' "$FAKE_PODMAN_STATE" \
    && bad "the port was left contested" || ok "the running model leaves before the second starts"
grep -q '^halogen-inkling running' "$FAKE_PODMAN_STATE" \
    && ok "the second model is up" || bad "the second model never started"

fake_reset
mkdir -p "$SANDBOX/emptyhome"
check "run.sh refuses a model without weights" "weights are not in" \
    fakes env HOME="$SANDBOX/emptyhome" "$REPO/bin/run.sh" inkling

fake_reset
check "run.sh creates a missing flint dir and starts it" "Starting Flint" \
    fakes env HOME="$SANDBOX/emptyhome2" "$REPO/bin/run.sh" flint
[ -d "$SANDBOX/emptyhome2/models/halogen/flint" ] && ok "flint dir was created" || bad "flint dir was not created"
grep -qF 'HALOGEN_SERVE_MODEL=flint' "$FAKE_PODMAN_LOG" \
    && ok "flint serve model is passed" || bad "flint serve model missing"
grep -qF "$SANDBOX/emptyhome2/models/halogen/flint:/models:ro" "$FAKE_PODMAN_LOG" \
    && bad "flint mount is read-only" || ok "flint mount is writable"
grep -qF -- '-e HALOGEN_CTX=' "$FAKE_PODMAN_LOG" \
    && bad "empty flint ctx was passed" || ok "empty flint ctx is not passed"

echo "== NPU sidecar"
# The sidecar rides along only when the driver has published its device. Named
# without it, the server refuses to start at all, so run.sh drops the sidecar
# and the big model still comes up. HALOGEN_NPU_DEVICE stands in for the node.
NPU_REPO="$SANDBOX/npurepo"
mkdir -p "$NPU_REPO"
cp -r "$ROOT/bin" "$ROOT/scripts" "$ROOT/lib" "$NPU_REPO/"
{
    printf 'BIND_HOST=127.0.0.1\nPORT=8731\n'
    printf 'MODELS_DIR=%s\n' "$SANDBOX/lifehome/models/halogen/qwen"
    printf 'HALOGEN_IMAGE=halogen:test\nHALOGEN_NPU_MODELS=decider-0.8b\n'
} > "$NPU_REPO/config.env"
fake_reset
fakes env HOME="$SANDBOX/lifehome" HALOGEN_NPU_DEVICE=/dev/null "$NPU_REPO/bin/run.sh" qwen >/dev/null 2>&1
grep -qF -- '--device /dev/null' "$FAKE_PODMAN_LOG" \
    && ok "the device is passed when the driver published one" \
    || bad "the device never reached the container"
grep -qF 'HALOGEN_NPU_MODELS=decider-0.8b' "$FAKE_PODMAN_LOG" \
    && ok "the named models reach the container" \
    || bad "the model list never reached the container"
fake_reset
check "a named sidecar with no device is skipped, not fatal" "starting without them" \
    fakes env HOME="$SANDBOX/lifehome" HALOGEN_NPU_DEVICE="$SANDBOX/no-such-node" "$NPU_REPO/bin/run.sh" qwen
grep -qF "$SANDBOX/no-such-node" "$FAKE_PODMAN_LOG" \
    && bad "the missing device was still passed" || ok "the missing device is left out"

fake_reset
mkdir -p "$SANDBOX/lifehome/models/halogen/npu/decider-0.8b"
fakes env HOME="$SANDBOX/lifehome" HALOGEN_NPU_DEVICE=/dev/null "$NPU_REPO/bin/run.sh" qwen >/dev/null 2>&1
grep -qF "$SANDBOX/lifehome/models/halogen/npu:/models/npu:ro" "$FAKE_PODMAN_LOG" \
    && ok "sibling NPU dir is mounted into /models/npu" \
    || bad "sibling NPU dir was not mounted"

fake_reset
fakes env HOME="$SANDBOX/lifehome" HALOGEN_NPU_DEVICE=/dev/null "$NPU_REPO/bin/npu.sh" serve >/dev/null 2>&1
grep -qF "$SANDBOX/lifehome/models/halogen/npu:/models/npu:ro" "$FAKE_PODMAN_LOG" \
    && ok "serve mounts sibling NPU dir into /models/npu" \
    || bad "serve did not mount sibling NPU dir"

fake_reset; fake_state "halogen-flash running rm alone"
check "npu status lists every model served alone" "qwen3-asr-0.6b" \
    fakes env HOME="$SANDBOX/lifehome" FAKE_MODELS="decider-0.8b,qwen3-asr-0.6b" \
    FAKE_HEALTH="decider-0.8b" "$NPU_REPO/bin/npu.sh" status

fake_reset; fake_state "halogen-flash running rm"
check "use on the running model changes nothing" "already running" fakes "$REPO/bin/use.sh" qwen
if grep -q '^podman stop' "$FAKE_PODMAN_LOG"; then
    bad "the no-op still stopped a container"
else
    ok "the no-op touches no container"
fi

fake_reset; fake_state "halogen-flash running rm"
restart_log="$SANDBOX/restart.log"
check "gate restart answers at once" "Restarting" \
    bash -c "printf '{\"prompt\":\"/halogen restart\"}' | HOME='$SANDBOX/lifehome' HFS_RESTART_LOG='$restart_log' PATH='$FAKEBIN:$PATH' '$REPO/.claude/hooks/hfs-gate.sh'"
for _ in $(seq 20); do
    grep -q "Live:" "$restart_log" 2>/dev/null && break
    sleep 1
done
grep -q "Live:" "$restart_log" \
    && ok "the detached restart brings the model back" || bad "the detached restart never finished"

fake_reset
check "gate start waits for the model" "Live:" \
    bash -c "printf '{\"prompt\":\"/halogen start\"}' | HOME='$SANDBOX/lifehome' PATH='$FAKEBIN:$PATH' '$REPO/.claude/hooks/hfs-gate.sh'"

printf '{"env":{"FOO":"bar"},"model":"something-else"}\n' > "$SANDBOX/settings.json"
check "claude-config points Claude at the server" "ANTHROPIC_BASE_URL" \
    fakes env CLAUDE_SETTINGS="$SANDBOX/settings.json" "$REPO/scripts/claude-config.sh"
grep -q '"FOO": "bar"' "$SANDBOX/settings.json" \
    && ok "claude-config keeps foreign keys" || bad "claude-config dropped foreign keys"
[ -f "$SANDBOX/settings.json.bak" ] && ok "claude-config keeps a backup" || bad "no backup was kept"
check "claude-config is idempotent" "Nothing changed" \
    fakes env CLAUDE_SETTINGS="$SANDBOX/settings.json" "$REPO/scripts/claude-config.sh"

fake_reset; fake_state "halogen-flash running"
check "init wires the Claude settings" "ANTHROPIC_BASE_URL" \
    fakes env CLAUDE_SETTINGS="$SANDBOX/settings-init.json" "$REPO/bin/init.sh"
grep -q ANTHROPIC_BASE_URL "$SANDBOX/settings-init.json" \
    && ok "init wrote the Claude settings file" || bad "init left the Claude settings unwritten"

echo "== init with no config.env"
NOCONF="$SANDBOX/noconf"
mkdir -p "$NOCONF"
cp -r "$ROOT/bin" "$ROOT/scripts" "$ROOT/lib" "$ROOT/.claude" "$ROOT/.claude-plugin" "$NOCONF/"
printf '#!/usr/bin/env bash\necho fake setup\n' > "$NOCONF/bin/setup.sh"
chmod +x "$NOCONF/bin/setup.sh"
fake_reset
mkdir -p "$SANDBOX/home/models/halogen/qwen"
noconf_out=$(fakes env HOME="$SANDBOX/home" CLAUDE_SETTINGS="$SANDBOX/settings-noconf.json" "$NOCONF/bin/init.sh" 2>&1)
if printf '%s' "$noconf_out" | grep -qF "No config.env yet"; then
    ok "init names the missing config.env"
else
    bad "init did not report the missing config.env"
    printf '%s\n' "$noconf_out" | sed 's/^/       | /'
fi
if printf '%s' "$noconf_out" | grep -qF "110 GiB"; then
    bad "init promised a download although the model is installed"
else
    ok "init promises no download when the model is installed"
fi
fake_reset
check "init with no model announces the download" "110 GiB" \
    fakes env HOME="$SANDBOX/emptyhome" CLAUDE_SETTINGS="$SANDBOX/settings-noconf2.json" "$NOCONF/bin/init.sh"

echo "== claude-config from a plugin cache copy"
CCOPY="$SANDBOX/cachehome/.claude/plugins/cache/ra/halogen/abc123"
mkdir -p "$CCOPY"
cp -r "$ROOT/bin" "$ROOT/scripts" "$ROOT/lib" "$ROOT/.claude" "$ROOT/.claude-plugin" "$ROOT/config.env" "$CCOPY/"
fake_reset; fake_state "halogen-flash running"
check "claude-config from a cache copy still wires the server" "ANTHROPIC_BASE_URL" \
    fakes env HOME="$SANDBOX/cachehome" CLAUDE_SETTINGS="$SANDBOX/settings-cache.json" "$CCOPY/scripts/claude-config.sh"
if grep -q HALOGEN_REPO_DIR "$SANDBOX/settings-cache.json"; then
    bad "a cache copy recorded itself as the repo"
else
    ok "a cache copy does not record itself as the repo"
fi

echo "== live log"
fake_reset; fake_state "halogen-flash running rm"
check "log.sh follows the running model" "halogen-flash" fakes "$REPO/bin/log.sh"
check "log.sh names the model it follows" "Following" fakes "$REPO/bin/log.sh"
check "log.sh --all drops the tail limit" "fake engine line" fakes "$REPO/bin/log.sh" --all
if fakes "$REPO/bin/log.sh" 2>&1 | grep -q -- "--tail 50"; then
    ok "the default shows the last 50 lines first"
else
    bad "the default did not ask for the last 50 lines"
fi
if fakes "$REPO/bin/log.sh" --all 2>&1 | grep -q -- "--tail"; then
    bad "--all still passed a tail limit"
else
    ok "--all starts from the first line"
fi
fake_reset
check "log.sh with no model running says so" "No model is running" fakes "$REPO/bin/log.sh"
check_rc "log.sh with no model exits 1" 1 fakes "$REPO/bin/log.sh"
check "log.sh rejects an unknown argument" "unknown argument" fakes "$REPO/bin/log.sh" nosuch

echo "== read-only reports"
check "status.sh reports the server" "Halogen Flash" "$ROOT/bin/status.sh"
check "installed.sh lists models" "Installed models" "$ROOT/bin/installed.sh"
check "init.sh runs the setup check" "setup check" env CLAUDE_SETTINGS="$SANDBOX/settings-check.json" "$ROOT/bin/init.sh"
write_plugin_record "$SANDBOX/oldgate"
check "init names the plugin update when its copy is old" "older than this folder" \
    env CLAUDE_SETTINGS="$SANDBOX/settings-old.json" HOME="$GATE_HOME" "$ROOT/bin/init.sh"
write_plugin_record "$SANDBOX/newgate"
check "init says the plugin's copy is current" "copy of these commands is current" \
    env CLAUDE_SETTINGS="$SANDBOX/settings-new.json" HOME="$GATE_HOME" "$ROOT/bin/init.sh"

echo "== the README command table is generated (its own throwaway copies)"
RG="$SANDBOX/readme"
mkdir -p "$RG/scripts" "$RG/bin" "$RG/.claude-plugin/commands"
cp "$ROOT/scripts/readme.sh" "$RG/scripts/"
cp "$ROOT/bin/help.sh" "$RG/bin/"
cp -r "$ROOT/lib" "$RG/lib"
cp "$ROOT/cliff.toml" "$RG/" 2>/dev/null || true
cp "$ROOT"/.claude-plugin/commands/status.md "$RG/.claude-plugin/commands/"
cat >"$RG/README.md" <<'MD'
## Command reference

<!-- commands:start -->
<!-- commands:end -->
MD
"$RG/scripts/readme.sh" >/dev/null 2>&1 \
    && grep -qF 'Server | `/halogen:status`' "$RG/README.md" \
    && ok "the table is built from the command files" || bad "the generated table is empty"
sed -i 's/Show which model runs right now.*/WRONG/' "$RG/.claude-plugin/commands/status.md"
"$RG/scripts/readme.sh" --check >/dev/null 2>&1 \
    && bad "a stale table passed the check" || ok "a stale table fails the check"
"$RG/scripts/readme.sh" >/dev/null 2>&1
"$RG/scripts/readme.sh" --check >/dev/null 2>&1 \
    && ok "a rebuilt table passes again" || bad "the rebuild did not settle the check"

echo "== help --markdown (the same source, one row per command)"
"$ROOT/bin/help.sh" --markdown 2>/dev/null | grep -qF 'Server | `/halogen:status`' \
    && ok "the markdown table names every command by category" || bad "the markdown table is empty"
"$ROOT/bin/help.sh" --markdown 2>/dev/null | grep -qF 'status\|list' \
    && ok "argument hints keep their pipe escaped" || bad "a pipe broke a table row"

echo "== autostart drift (the unit names the script by its path)"
SD="$SANDBOX/autostart"
mkdir -p "$SD/.config/systemd/user"
cat >"$SD/.config/systemd/user/halogen-flash.service" <<EOF
[Service]
ExecStart=$SD/vanished/npu.sh serve
EOF
out="$(env HOME="$SD" "$ROOT/bin/npu.sh" autostart status 2>&1)"
printf '%s\n' "$out" | grep -q "is not there anymore" \
    && ok "a stale unit path is named on status" || bad "a stale unit looked healthy: $out"

echo "== changelog generator (its own throwaway history)"
command -v git-cliff >/dev/null || { ok "git-cliff not installed here, skipping"; }
if command -v git-cliff >/dev/null; then
    CL="$SANDBOX/cl"
    mkdir -p "$CL"
    mkdir -p "$CL/scripts"
    cp "$ROOT/scripts/changelog.sh" "$CL/scripts/"
    cp "$ROOT/cliff.toml" "$CL/"
    chmod +x "$CL/scripts/changelog.sh"
    git -C "$CL" init -q
    echo one > "$CL/a.txt"
    git -C "$CL" add a.txt
    git -C "$CL" -c user.email=t@t -c user.name=t commit -q -m "feat: first thing"
    check "changelog.sh compiles a fresh history" "first thing" bash -c "cd '$CL' && ./scripts/changelog.sh && cat CHANGELOG.md"
    echo two > "$CL/b.txt"
    git -C "$CL" add b.txt
    git -C "$CL" -c user.email=t@t -c user.name=t commit -q -m "fix: second thing"
    check "changelog.sh lists the new commit" "second thing" bash -c "cd '$CL' && ./scripts/changelog.sh && cat CHANGELOG.md"
    grep -q "first thing" "$CL/CHANGELOG.md" \
        && ok "the earlier entry survives the update" || bad "the earlier entry was lost"
    cp "$CL/CHANGELOG.md" "$CL/before"
    bash -c "cd '$CL' && ./scripts/changelog.sh" >/dev/null
    cmp -s "$CL/before" "$CL/CHANGELOG.md" \
        && ok "a rebuild without new commits is identical" || bad "the rebuild was not deterministic"
    echo three > "$CL/CHANGELOG.md"
    git -C "$CL" add CHANGELOG.md
    git -C "$CL" -c user.email=t@t -c user.name=t commit -q -m "docs: refresh the changelog"
    bash -c "cd '$CL' && ./scripts/changelog.sh" >/dev/null
    cmp -s "$CL/before" "$CL/CHANGELOG.md" \
        && ok "a changelog-only commit stays out of the changelog" || bad "the refresh listed itself"
fi

echo "== hf CLI ladder (fake hf and uvx decide the outcome)"
# The ladder's own PATH, so the machine's real hf/uvx cannot vote.
HFBIN="$SANDBOX/hfbin"
HFDIR="$SANDBOX/hfdir"
mkdir -p "$HFBIN" "$HFDIR"
hf_outcome() {
    (
        PATH="$HFBIN"
        hf_cli_fetch "$HFDIR" --exclude some.file >/dev/null 2>&1
        printf '%s' "$HF_CLI_FETCHED"
    )
}
cat >"$HFBIN/hf" <<'EOF'
#!/bin/bash
exit "${HFS_FAKE_HF_RC:-0}"
EOF
chmod +x "$HFBIN/hf"
HFS_FAKE_HF_RC=0 hf_outcome >"$SANDBOX/hf-out"
[ "$(cat "$SANDBOX/hf-out")" = "yes" ] \
    && ok "a working host hf CLI counts as the download" || bad "a working hf was not trusted: $(cat "$SANDBOX/hf-out")"
HFS_FAKE_HF_RC=3 hf_outcome >"$SANDBOX/hf-out"
[ "$(cat "$SANDBOX/hf-out")" = "failed" ] \
    && ok "a failing host hf stops the attempt" || bad "a failing hf was waved through: $(cat "$SANDBOX/hf-out")"
rm "$HFBIN/hf"
cat >"$HFBIN/uvx" <<'EOF'
#!/bin/bash
[ "$1" = hf ] || exit 64
exit "${HFS_FAKE_UVX_RC:-0}"
EOF
chmod +x "$HFBIN/uvx"
HFS_FAKE_UVX_RC=0 hf_outcome >"$SANDBOX/hf-out"
[ "$(cat "$SANDBOX/hf-out")" = "yes" ] \
    && ok "a working uvx hf counts as the download" || bad "a working uvx was not trusted: $(cat "$SANDBOX/hf-out")"
HFS_FAKE_UVX_RC=3 hf_outcome >"$SANDBOX/hf-out"
[ "$(cat "$SANDBOX/hf-out")" = "failed-uvx" ] \
    && ok "a failing uvx falls through instead of ending the attempt" || bad "a failing uvx ended the attempt: $(cat "$SANDBOX/hf-out")"
rm "$HFBIN/uvx"
hf_outcome >"$SANDBOX/hf-out"
[ "$(cat "$SANDBOX/hf-out")" = "none" ] \
    && ok "no CLI on the path falls through" || bad "a missing ladder claimed a download: $(cat "$SANDBOX/hf-out")"

echo "== model selection UX"
models_out="$("$REPO/bin/models.sh" 2>&1)"
printf '%s' "$models_out" | grep -q "MODEL" && ok "models.sh shows table header" || bad "models.sh missing table header"
printf '%s' "$models_out" | grep -q "INSTALLED" && ok "models.sh shows installed column" || bad "models.sh missing installed column"
printf '%s' "$models_out" | grep -q "LAST_USED" && ok "models.sh shows last-used column" || bad "models.sh missing last-used column"
check "models.sh rejects unknown filter" "Usage:" bash -c "'$REPO/bin/models.sh' nosuch 2>&1"
check_rc "models.sh unknown filter exits 1" 1 bash -c "'$REPO/bin/models.sh' nosuch 2>&1"

use_noarg="$("$REPO/bin/use.sh" 2>&1)"
printf '%s' "$use_noarg" | grep -q "Choose:" && ok "use.sh with no arg shows choice hint" || bad "use.sh no-arg missing choice hint"
printf '%s' "$use_noarg" | grep -q "MODEL" && ok "use.sh with no arg shows table" || bad "use.sh no-arg missing table"

# last-used state is stored separately and read back
STATE_HOME="$SANDBOX/statehome"
mkdir -p "$STATE_HOME"
env HOME="$STATE_HOME" bash -c ". '$REPO/lib/common.sh'; set_last_used_model '${MODEL_KEYS[0]}'; last_used_model" >"$SANDBOX/last"
[ "$(cat "$SANDBOX/last")" = "${MODEL_KEYS[0]}" ] && ok "last used model is stored and read back" || bad "last used model mismatch: $(cat "$SANDBOX/last")"
env HOME="$STATE_HOME" bash -c ". '$REPO/lib/common.sh'; set_last_used_model nosuch" >/dev/null 2>&1 \
    && bad "invalid last used model accepted" || ok "invalid last used model rejected"

# run.sh with no selected model shows table and exits 1 (no heavy start)
nomodel_home="$SANDBOX/nomodelhome"
mkdir -p "$nomodel_home/models/halogen/qwen"
fake_reset
nomodel_out=$(env HOME="$nomodel_home" PATH="$FAKEBIN:$PATH" XDG_STATE_HOME="$nomodel_home/.local/state" XDG_CACHE_HOME="$nomodel_home/.cache" FAKE_PODMAN_STATE="$FAKE_PODMAN_STATE" HFS_SKIP_PREFLIGHT=1 "$REPO/bin/run.sh" 2>&1) && bad "run.sh with no model should fail" || ok "run.sh with no selected model exits non-zero"
printf '%s' "$nomodel_out" | grep -q "No model selected yet" && ok "run.sh with no model explains selection" || bad "run.sh no-model message missing"

# gate start with no last-used model does not start a heavy model; it shows choices
fake_reset
gate_nomodel=$(printf '{"prompt":"/halogen start"}' | env PATH="$FAKEBIN:$PATH" HOME="$nomodel_home" FAKE_PODMAN_STATE="$FAKE_PODMAN_STATE" "$REPO/.claude/hooks/hfs-gate.sh")
printf '%s' "$gate_nomodel" | grep -q "No last used model selected" && ok "gate start without last-used asks to choose" || bad "gate start without last-used did not ask to choose"
printf '%s' "$gate_nomodel" | grep -q "MODEL" && ok "gate start without last-used shows table" || bad "gate start without last-used missing table"

echo "== weights freshness (fake Hugging Face listing)"
WF="$SANDBOX/wf"
mkdir -p "$WF/models"
cp -r "$ROOT/bin" "$ROOT/scripts" "$WF/"
cp -r "$ROOT/lib" "$WF/"
{ grep -v '^MODELS_DIR=' "$ROOT/config.env"; echo "MODELS_DIR=$WF/models"; } > "$WF/config.env"
wf_ck="$(selected_checkpoint "$(server_setting HALOGEN_CHECKPOINT)" "$WF/models")"
wf_files=()
while read -r f; do
    wf_files+=("$f")
done < <(quant_files "$wf_ck")
[ "$(server_setting HALOGEN_VISION_TOWER)" = "1" ] && wf_files+=("$HF_VISION_FILE")
tree="$SANDBOX/tree.json"
python3 - "$tree" "$WF/models" "${wf_files[@]}" <<'PY'
import json, os, sys
entries = []
for i, f in enumerate(sys.argv[3:]):
    size = 1024 * (i + 1)
    entries.append({"path": f, "lfs": {"size": size}})
    with open(os.path.join(sys.argv[2], f), "wb") as fh:
        fh.truncate(size)
json.dump(entries, open(sys.argv[1], "w"))
PY
wf_fresh() {
    env PATH="$FAKEBIN:$PATH" FAKE_TREE_FILE="$tree" \
        bash -c '. "$1/lib/common.sh"; weights_fresh' _ "$WF" 2>/dev/null
}
[ "$(wf_fresh)" = "current" ] && ok "matching sizes read as current" || bad "matching sizes: $(wf_fresh)"
truncate -s 2048 "$WF/models/$wf_ck"
[ "$(wf_fresh)" = "changed" ] && ok "a different size reads as changed" || bad "changed size: $(wf_fresh)"
[ -z "$(env PATH="$FAKEBIN:$PATH" FAKE_CURL_FAIL=1 bash -c '. "$1/lib/common.sh"; weights_fresh' _ "$WF" 2>/dev/null)" ] \
    && ok "an unreachable listing says nothing" || bad "offline freshness claimed something"
if "$ROOT/bin/status.sh" | grep -q $'\033'; then
    bad "status colours a captured pipe"
else
    ok "status stays plain when captured"
fi
script -qec "$ROOT/bin/status.sh" /dev/null > "$SANDBOX/pty.out" 2>&1
if grep -q $'\033' "$SANDBOX/pty.out"; then
    ok "status colours a real terminal"
else
    bad "status stayed colourless on a terminal"
fi

if [ "${1:-}" = "--online" ]; then
    echo "== online"
    check "models.sh lists the author's models" "on Hugging Face" "$ROOT/bin/models.sh"
fi

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
