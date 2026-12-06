#!/usr/bin/env bash
# lib/common.sh — shared helpers sourced by setup.sh, run.sh, stop.sh and
# refresh.sh.

# Keys that may appear in config.env. load_config refuses anything else, so a
# hand-edited config can never overwrite shell-critical variables (PATH, HOME,
# ...) or trip over readonly ones (UID, ...).
# shellcheck disable=SC2034  # consumed via nameref in _key_in_list
CONFIG_ALLOWED_KEYS=(
    BIND_HOST PORT
    MODELS_DIR
    CHECKPOINT_SHA256 VISION_SHA256
    HALOGEN_IMAGE HALOGEN_MODEL_ID HALOGEN_CHECKPOINT
    HALOGEN_API_KEY
    HALOGEN_CTX HALOGEN_KV_SLOTS HALOGEN_KV_POOL_POSITIONS HALOGEN_KV8
    HALOGEN_VISION_TOWER
    HALOGEN_REASONING_EFFORT
    HALOGEN_NPU_MODELS HALOGEN_NPU_HOST_FLOOR_GIB
    HALOGEN_EXTRA_ENV
    HF_TOKEN
)

# The engine image. HALOGEN_RECOMMENDED_IMAGE is the single source of truth
# for the version this repo ships: setup.sh writes it into a new config.env,
# and refresh.sh offers it to an existing one.
HALOGEN_IMAGE_REPO="ghcr.io/peonist-ai/halogen-flash-server"
HALOGEN_RECOMMENDED_IMAGE="$HALOGEN_IMAGE_REPO:latest"

# The Hugging Face repo the engine's checkpoint ships in. The tree API lists
# every file with its sha256 (the LFS "oid"), which is what
# hf_remote_sha256() reads.
HF_REPO_ID="peonist-ai/halogen-qwen3.8-flash-next"
HF_TREE_API="https://huggingface.co/api/models/$HF_REPO_ID/tree/main"
HF_RESOLVE_URL="https://huggingface.co/$HF_REPO_ID/resolve/main"

# ── Model registry ───────────────────────────────────────────────────────────
# The models this repo runs: labels, container names, folders, and what each
# one needs to start. The registry is the single source of truth: run.sh
# starts any model named here from these values, and the scripts that list,
# switch, or delete models read the same ones, so nothing can drift.
HFS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# HFS_CONFIG_FALLBACK — the machine-level copy of config.env. A plugin cache
# copy is throwaway, so setup also writes its settings here, and any script
# whose own folder has no config.env reads this one instead of guessing.
HFS_CONFIG_FALLBACK="$HOME/.config/halogen-flash/config.env"

# HFS_SEARCH_DIR — the search service's own settings and secret, kept at
# machine level beside the config fallback: a plugin update replaces the
# script folder, and the service must survive it. One machine runs one
# search service, as it already shares one container name.
HFS_SEARCH_DIR="$HOME/.config/halogen-flash/search"
HFS_SEARCH_SECRET="$HOME/.config/halogen-flash/.search-secret"

MODEL_KEYS=(qwen inkling)
MODEL_LABEL_qwen="Qwen3.8-Flash-Next"
MODEL_LABEL_inkling="Inkling"
MODEL_CONTAINER_qwen="halogen-flash"
MODEL_CONTAINER_inkling="halogen-inkling"
# The image a model runs in. Empty means config.env decides: that image is
# the one setup.sh installs and refresh.sh updates. A model that ships only
# in its own build names it here instead.
MODEL_IMAGE_qwen=""
MODEL_IMAGE_inkling="ghcr.io/peonist-ai/halogen-flash-server:0.20.7-inkling-preview"
# The context a model needs. Empty means config.env decides.
MODEL_CTX_qwen=""
MODEL_CTX_inkling="524288"

model_dir() { # <key> — the folder the model's files live in
    # The main model's folder follows the settings: the environment wins over
    # the config file (MODELS_DIR=/somewhere ./run.sh), the config wins over
    # the default — the same precedence server_setting reads with.
    case "$1" in
        qwen)    server_setting MODELS_DIR "$HOME/models/halogen-models" ;;
        inkling) printf '%s' "$HOME/models/halogen-inkling" ;;
    esac
}

is_model_key() { # <key> — true when the registry knows this model
    local k
    for k in "${MODEL_KEYS[@]}"; do
        [ "$k" = "$1" ] && return 0
    done
    return 1
}

# HFS_GRACE — seconds a running model gets to finish its last turn on stop.
HFS_GRACE=60

# server_setting <KEY> [default] — one value from config.env, read as data
# (never executed). The environment wins over the config file:
#   PORT=9999 ./run.sh
# overrides what setup.sh wrote for this start. config.env is otherwise the
# only source: run.sh refuses to start without it, so a running server always
# has its port and key there. With no config.env and no default, the answer is
# empty and the caller says the server is not set up.
server_setting() {
    local key="$1" default="${2:-}" v="" src="$HFS_ROOT/config.env"
    if [[ -n "${!key+x}" && -n "${!key:-}" ]]; then
        printf '%s' "${!key}"
        return 0
    fi
    [ -f "$src" ] || src="$HFS_CONFIG_FALLBACK"
    if [ -f "$src" ]; then
        v=$(grep -m1 "^$key=" "$src" | cut -d= -f2- || true)
    fi
    printf '%s' "${v:-$default}"
}

# HFS_SEARCH_CONTAINER — the local search service (SearXNG) behind Halogen
# Flash's web search. It shares the running model's network, so nothing is
# published to the machine.
HFS_SEARCH_CONTAINER="halogen-search"

# publish_args <out-array-name> — the port publish arguments. The engine
# answers on 8731 inside the container, and BIND_HOST picks the interface the
# host port binds to: 0.0.0.0 is every interface, any other address is that
# one alone.
publish_args() {
    local -n hfs_publish_out="$1"
    local port
    port="$(server_setting PORT)"
    if [ "$(server_setting BIND_HOST)" = "0.0.0.0" ]; then
        hfs_publish_out+=(-p "$port:8731")
    else
        hfs_publish_out+=(-p "$(server_setting BIND_HOST):$port:8731")
    fi
}

# gpu_container_args <out-array-name> — the device and isolation arguments
# every engine container gets on this host: the GPU devices, the group that
# opens them, and the relaxation a rootless GPU container needs. A model that
# brings more devices adds them beside these.
gpu_container_args() {
    local -n hfs_gpu_out="$1"
    hfs_gpu_out+=(--device /dev/kfd --device /dev/dri)
    hfs_gpu_out+=(--group-add keep-groups)
    hfs_gpu_out+=(--security-opt seccomp=unconfined)
    hfs_gpu_out+=(--ipc=host)
    hfs_gpu_out+=(--ulimit memlock=-1:-1)
}

# container_env <name> — the env of a container, one KEY=value per line, read
# as data. Empty when podman or the container is gone.
container_env() {
    podman inspect "$1" --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null
}

# server_without_checkpoint <container> — the running server was started with the
# NPU's small models and no big checkpoint. One server, one port, one name:
# the checkpoint is a slot in it, and this says whether that slot is filled.
server_without_checkpoint() {
    container_env "$1" | grep -q '^_hg_npu_alone=1$'
}

# model_stop_name <container> <label> — how a model names itself while it is
# being stopped. The same container holds two shapes, and saying the big
# model's label while stopping the small models alone reads as a lie.
model_stop_name() {
    if server_without_checkpoint "$1"; then
        printf '%s' "the server that runs without a checkpoint"
    else
        printf '%s' "$2"
    fi
}

# stop_model <container> — stop one model container with the shared grace
# period. The search service goes first: it borrows the model's network, and
# podman refuses the stop while it lasts.
stop_model() {
    search_down
    podman stop -t "$HFS_GRACE" "$1"
}

# host_memory_gib — what the host can give a start right now, in GiB. The NPU's
# models pin their files in host memory, and pinned memory cannot be swapped,
# so this is the number a start of theirs is measured against.
host_memory_gib() {
    awk '/^MemAvailable:/ { printf "%d", $2 / 1048576 }' /proc/meminfo 2>/dev/null
}

# served_sidecars — the models the running server holds on the NPU, one id per
# line, in the order the server lists them. The server answers /v1/models with
# every model it serves and names the big one on /health, so anything else is a
# sidecar. A model config.env names is a sidecar whatever /health says: with no
# checkpoint loaded the big slot is empty, and /health then calls one of the
# small models the main one. Prints nothing and returns 1 when no server
# answers, so a caller can say so instead of printing an empty line.
served_sidecars() {
    local port key models health
    port="$(server_setting PORT)"
    key="$(server_setting HALOGEN_API_KEY)"
    [ -n "$port" ] || return 1
    models="$(curl -s -m 5 -H "Authorization: Bearer ${key:-none}" \
        "http://127.0.0.1:${port}/v1/models" 2>/dev/null)" || return 1
    [ -n "$models" ] || return 1
    health="$(curl -s -m 5 -H "Authorization: Bearer ${key:-none}" \
        "http://127.0.0.1:${port}/health" 2>/dev/null || true)"
    HFS_MODELS="$models" HFS_HEALTH="$health" HFS_NAMED="$(npu_models)" python3 -I - <<'PY' || return 1
import json, os
named = {i.strip() for i in os.environ["HFS_NAMED"].split(",") if i.strip()}
def field(blob, name):
    try:
        return json.loads(blob).get(name) or ""
    except Exception:
        return ""
main = field(os.environ["HFS_HEALTH"], "model")
try:
    ids = [d.get("id", "") for d in json.loads(os.environ["HFS_MODELS"]).get("data", [])]
except Exception:
    raise SystemExit(1)
for i in ids:
    if i and (i != main or i in named):
        print(i)
PY
}

# served_sidecars_line — served_sidecars as one comma-separated line, empty
# when nothing answers. Report scripts print this and add their own words.
served_sidecars_line() {
    local list
    list="$(served_sidecars | paste -sd, - | sed 's/,/, /g')" || list=""
    printf '%s' "$list"
}

# server_answers <port> [key] — the server answers /v1/models right now.
server_answers() {
    curl -sf -m 3 -H "Authorization: Bearer ${2:-none}" \
        "http://127.0.0.1:${1}/v1/models" >/dev/null 2>&1
}

# server_first_model <port> [key] — the id the server's model list names
# first. Empty when the server does not answer.
server_first_model() {
    curl -s -m 5 -H "Authorization: Bearer ${2:-none}" "http://127.0.0.1:${1}/v1/models" \
        | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"][0]["id"])' 2>/dev/null || true
}

# HFS_LOG_DIR — where the engine's start logs live. Machine level, like the
# config fallback: a plugin update replaces the script folder, and the log that
# explains a failed start has to outlive it.
HFS_LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/halogen-flash/logs"

# start_log_dir — the folder a start writes its log to, created on the way. When
# the state folder cannot be written, the temporary folder takes the log: a start
# with nowhere to record itself is worse than a log in an unusual place.
# Start logs can carry the full API key, so the folder and any new files are
# kept owner-only (0700 / 0600): no other local user can read them.
start_log_dir() {
    local old_umask
    old_umask="$(umask)"
    if mkdir -p "$HFS_LOG_DIR" 2>/dev/null; then
        chmod 700 "$HFS_LOG_DIR" 2>/dev/null || true
        umask 077
        printf '%s' "$HFS_LOG_DIR"
        umask "$old_umask"
        return 0
    fi
    umask "$old_umask"
    printf '%s' "${TMPDIR:-/tmp}"
}

# prune_start_logs — keep the newest ten start logs. One that failed is worth
# reading, a hundred are noise, and nothing else clears this folder. The names
# carry their own timestamp, so sorting the names sorts the time.
prune_start_logs() {
    local dir="$1" keep=10 n=0
    local -a logs=()
    [ -d "$dir" ] || return 0
    shopt -s nullglob
    logs=("$dir"/run-*.log "$dir"/serve-*.log "$dir"/start-*.log \
        "$dir"/restart-*.log "$dir"/setup-*.log)
    shopt -u nullglob
    n=$(( ${#logs[@]} - keep ))
    (( n > 0 )) || return 0
    printf '%s\n' "${logs[@]}" | sort | head -n "$n" | while IFS= read -r f; do
        rm -f "$f"
    done
    return 0
}

# new_start_log <prefix> — the file a start records itself in: machine level,
# named with its moment, and the old ones pruned so the newest ten stay.
# Prints the path.
new_start_log() {
    local file
    file="$(start_log_dir)/$1-$(date +%Y-%m-%d-%H-%M-%S).log"
    prune_start_logs "$(dirname "$file")"
    printf '%s' "$file"
}

# plugin_gate_record — one enabled Halogen Flash plugin as "<id>\t<gate>", its
# id and the gate script its copy holds. Empty and non-zero when no plugin is
# installed or none is enabled. Claude Code's own two records answer this, read
# as data and never executed. A plugin copy is the snapshot the marketplace last
# served, so it can be older than these scripts; every caller that has to know
# which copy answers reads it through here.
plugin_gate_record() {
    python3 - "$HOME/.claude/settings.json" "$HOME/.claude/plugins/installed_plugins.json" <<'PY'
import json, os, sys
def load(path):
    try:
        with open(path) as handle:
            return json.load(handle)
    except Exception:
        sys.exit(1)
enabled = load(sys.argv[1]).get("enabledPlugins") or {}
installed = load(sys.argv[2]).get("plugins") or {}
for name, entries in installed.items():
    if not name.startswith("halogen@") or not enabled.get(name):
        continue
    for entry in entries or []:
        gate = os.path.join(entry.get("installPath", ""), ".claude", "hooks", "hfs-gate.sh")
        if os.access(gate, os.X_OK):
            print(f"{name}\t{gate}")
            sys.exit(0)
sys.exit(1)
PY
}

# plugin_gate_copy — the gate script of that copy, on its own.
plugin_gate_copy() {
    plugin_gate_record | cut -f2
}

# plugin_gate_id — the plugin's own name, the way "claude plugin update" takes
# it, on its own.
plugin_gate_id() {
    plugin_gate_record | cut -f1
}

# plugin_copy_answers_everything — an enabled plugin's copy of the gate is here and predates
# the rule that leaves a repo prompt to the repo, so it answers every prompt it
# is given. The marker line is how a copy says it knows that rule.
plugin_copy_answers_everything() {
    local copy
    copy="$(plugin_gate_copy)" || return 1
    [ -n "$copy" ] || return 1
    ! grep -q 'gate-defers-inside-repo' "$copy"
}

# HFS_SEARCH_MIN_VERSION — the first Halogen Flash release that answers
# searches at all (its release notes call it "opt-in web search"). Older
# releases don't know the feature, so search.sh stays quiet about it there.
HFS_SEARCH_MIN_VERSION="0.21.0"

# search_configured — config.env already points the server at the service.
# This, not a live container, is what tells a restart to bring the service
# back: search_down removes the container on the way down, so after a stop
# there is never a container to find.
search_configured() {
    case "$(server_setting HALOGEN_EXTRA_ENV)" in
        *HALOGEN_WEB_SEARCH_URL=*) return 0 ;;
        *) return 1 ;;
    esac
}

# search_down — stop and remove the search service. It belongs to one model
# run, and the next start rebuilds it from the settings folder. Removing it
# also frees the model to stop: podman refuses to stop or remove a container
# another container borrows the network from.
search_down() {
    podman_container_exists "$HFS_SEARCH_CONTAINER" || return 0
    podman stop -t 5 "$HFS_SEARCH_CONTAINER" >/dev/null 2>&1 || true
    podman rm -f "$HFS_SEARCH_CONTAINER" >/dev/null 2>&1 || true
}

# search_url — the search service's base address inside the server's own
# network: the first free port after the server's port. The server keeps
# 8730 and 8731 there (run.sh publishes to 8731), so those are skipped.
# The base only: the server adds /search itself. Empty when config.env has
# no port — nothing is guessed.
search_url() {
    local p
    p="$(search_port)" || return 0
    printf 'http://127.0.0.1:%s' "$p"
}

# search_port — the number search_url is built on, on its own.
search_port() {
    local p
    p="$(server_setting PORT)"
    [ -n "$p" ] || return 0
    p=$(( p + 1 ))
    while [ "$p" -eq 8730 ] || [ "$p" -eq 8731 ]; do
        p=$(( p + 1 ))
    done
    printf '%s' "$p"
}

# search_up_beside <container> — bring the search service up beside a model that
# is still coming up, and say nothing when config.env asks for no search. The
# service borrows the model's network, so it can start the moment the container
# is there, and the server checks the search address once while it loads: a
# service that arrives after the load is a server with no searches. run.sh runs
# this in the background, because its own container start is the foreground.
search_up_beside() {
    local container="$1" tries=60
    search_configured || return 0
    while [ "$tries" -gt 0 ]; do
        podman_container_running "$container" && break
        sleep 1
        tries=$(( tries - 1 ))
    done
    podman_container_running "$container" || return 0
    "$HFS_ROOT/search.sh" start || echo "Web search did not start; run ./search.sh status to see why."
}

# detached_alive <pid> — a start this script left behind still runs. A process
# that has exited but was never reaped answers a plain kill -0 as a zombie, so
# the state is read too: a dead start has to look dead, or a caller waits
# minutes for a model that is never coming.
detached_alive() {
    kill -0 "$1" 2>/dev/null || return 1
    case "$(ps -o state= -p "$1" 2>/dev/null)" in
        Z*) return 1 ;;
        *)  return 0 ;;
    esac
}

# ── NPU sidecar ──────────────────────────────────────────────────────────────
# The small models that run on the Ryzen AI NPU beside the big one, behind the
# same port. config.env names them; the driver has to have published the
# device first, which needs the IOMMU on. Without the device the server would
# refuse to start at all, so every caller treats "no device" as "no sidecar"
# and the big model keeps serving.

# npu_device — the device node the container gets, empty when there is none.
# HALOGEN_NPU_DEVICE overrides the path: a test seam, and the way to a second
# node on a host that has one.
npu_device() {
    local dev="${HALOGEN_NPU_DEVICE:-/dev/accel/accel0}"
    [ -e "$dev" ] && printf '%s' "$dev"
    return 0
}

# npu_models — the list config.env names, empty when the sidecar is not asked
# for. Paths are allowed in it: a checkpoint of your own is named by its folder.
npu_models() {
    server_setting HALOGEN_NPU_MODELS
}

# npu_wanted — config.env asks for the sidecar.
npu_wanted() {
    [ -n "$(npu_models)" ]
}

# npu_ready — asked for and the device is there: run.sh passes it in.
npu_ready() {
    npu_wanted && [ -n "$(npu_device)" ]
}

# npu_dir — where the sidecar's files live, beside the big model's weights.
npu_dir() {
    printf '%s/npu' "$(model_dir "${MODEL_KEYS[0]}")"
}

# The weights the server needs, by name. Sizes and sha256s come live from
# the tree API, so a file the creators replace under the same name is still
# checked against what is current.
#
# Two quant generations exist in the weights repo, and a deployment runs one
# of them. HALOGEN_CHECKPOINT names which; unset means v2, the engine's own
# default since 0.15.0.
#
# v2 is the current quant: one checkpoint file with no sidecar, plus its
# lookup table beside it (~110 GiB together).
HF_CHECKPOINT_FILE="qwen38-flash-next-v2.hgn"
# ht43 is the smaller quant (~102 GiB together) that ./setup.sh --lowvram
# selects. It reads the same lookup table as v2 and holds about 8 GiB less
# in memory. Added in engine 0.16.
HF_HT43_CHECKPOINT_FILE="qwen38-flash-next-ht43.hgn"
HF_NGRAM_FILE="qwen38-flash-next-ngram.hgn"
# w4b is the 0.14 quant: the checkpoint plus its quality sidecar. Deprecated
# upstream since 0.16.2 and outside its release testing, though it still
# loads in current Halogen Flash releases. refresh.sh offers to replace it with v2 on a volume that
# still holds it.
HF_LEGACY_CHECKPOINT_FILE="qwen38-flash-next-w4b.hgn"
HF_LEGACY_OVERLAY_FILE="qwen38-flash-next-w4b.overlay.hgn"
# The vision sidecar is shared by both quants.
HF_VISION_FILE="qwen38-flash-next-vision.hgn"
# Never needed by this repo: the speed overlay is read only by
# HALOGEN_CK_OVERLAY, and the MTP head only a GGUF trunk reads — the .hgn
# checkpoints carry their own head.
HF_SPEED_OVERLAY_FILE="qwen38-flash-next-w4b.overlay-speed.hgn"
HF_MTP_FILE="qwen38-flash-next-mtp.hgn"

# The tokenizer is not LFS, so the tree API above does not list it. These
# names are used only by the last-resort curl fetch; the server cannot start
# without the first two.
HF_TOKENIZER_FILES=(
    tokenizer/chat_template.jinja
    tokenizer/generation_config.json
    tokenizer/merges.txt
    tokenizer/tokenizer.json
    tokenizer/tokenizer_config.json
    tokenizer/vocab.json
)
HF_TOKENIZER_REQUIRED=(
    tokenizer/tokenizer.json
    tokenizer/tokenizer_config.json
)

# Keys that may appear in run.sh's generated HALOGEN_* -e list. HALOGEN_EXTRA_ENV
# is passed through verbatim as extra `-e KEY=value` arguments, so the keys
# above plus this list describe everything config.env can reach.
config_key_allowed() {
    _key_in_list "$1" CONFIG_ALLOWED_KEYS
}

_key_in_list() {
    local needle="$1"
    local -n _keys="$2"
    local key
    for key in "${_keys[@]}"; do
        if [[ "$key" == "$needle" ]]; then
            return 0
        fi
    done
    return 1
}

# extra_env_args <raw-value> <out-array-name> — a HALOGEN_EXTRA_ENV value as
# one "-e KEY=value" argument per pair, filled into the named array. The pairs
# are space-separated by config.env's own convention. A pair without "=" would
# reach the engine malformed, so it ends the start here, where the reason can
# still be read.
extra_env_args() {
    local -n hfs_extra_out="$2"
    local hfs_pair
    [ -n "$1" ] || return 0
    for hfs_pair in $1; do
        if [[ "$hfs_pair" != *=* ]]; then
            echo "Error: HALOGEN_EXTRA_ENV entry '$hfs_pair' is not KEY=value." >&2
            exit 1
        fi
        hfs_extra_out+=(-e "$hfs_pair")
    done
}

info()  { echo -e "\033[1;34m[INFO]\033[0m  $*"; }
ok()    { echo -e "\033[1;32m[ OK ]\033[0m  $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m  $*"; }
err()   { echo -e "\033[1;31m[ERR ]\033[0m  $*" >&2; exit 1; }

have() { command -v "$1" &>/dev/null; }

# require_podman — stop with one line when podman is missing. Every script
# that talks to containers asks the same way.
require_podman() {
    have podman || err "podman is needed. Run ./setup.sh to install it."
}

# setup_running — an interactive setup.sh is working right now. Reports look
# at this instead of each keeping its own pgrep.
setup_running() {
    pgrep -f "$HFS_ROOT/setup.sh" >/dev/null 2>&1
}

# legacy_quant_files — the deprecated w4b era's files: the checkpoint, its
# quality sidecar, and the speed overlay only w4b reads. Everything a volume
# leaving w4b has no further use for.
legacy_quant_files() {
    printf '%s\n' "$HF_LEGACY_CHECKPOINT_FILE" "$HF_LEGACY_OVERLAY_FILE" "$HF_SPEED_OVERLAY_FILE"
}

# grub_rebuild_cmd — the command that rebuilds grub.cfg on this distro, read
# from /etc/os-release so every caller names the same one. Debian/Ubuntu ship
# update-grub; Fedora's family builds grub2.cfg; Arch ships grub-mkconfig
# under /boot/grub. Without an ID the tool is probed by name. The caller adds
# its own privilege (setup.sh prefixes sudo, npu.sh host-install runs as root).
grub_rebuild_cmd() {
    local id
    id="$(awk -F= '/^ID=/{gsub(/"/,"");print $2; exit}' /etc/os-release 2>/dev/null)"
    case "$id" in
        ubuntu|debian)
            if have update-grub; then
                printf 'update-grub'
            else
                printf 'grub-mkconfig -o /boot/grub/grub.cfg'
            fi ;;
        fedora|rhel|centos|rocky|almalinux)
            printf 'grub2-mkconfig -o /boot/grub2/grub.cfg' ;;
        arch)
            printf 'grub-mkconfig -o /boot/grub/grub.cfg' ;;
        *)
            if have update-grub; then
                printf 'update-grub'
            elif have grub2-mkconfig; then
                printf 'grub2-mkconfig -o /boot/grub2/grub.cfg'
            else
                printf 'grub-mkconfig -o /boot/grub/grub.cfg'
            fi ;;
    esac
}

# hfs_init_colors — ANSI styles for scripts that print reports. A terminal
# gets color; output captured by the hook or a pipe stays plain, and
# NO_COLOR is respected. Call it once at the start of a report script.
hfs_init_colors() {
    C_BOLD="" C_DIM="" C_GREEN="" C_YELLOW="" C_RED="" C_CYAN="" C_MAGENTA="" C_OFF=""
    if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
        C_BOLD=$'\033[1m' C_DIM=$'\033[2m' C_GREEN=$'\033[32m'
        C_YELLOW=$'\033[33m' C_RED=$'\033[31m' C_CYAN=$'\033[36m'
        C_MAGENTA=$'\033[35m' C_OFF=$'\033[0m'
    fi
}

# valid_ipv4_address <value> — true for a dotted-quad IPv4 address: four
# decimal octets 0-255. Names and IPv6 are rejected: a published port is
# bound to an address, and podman wants the address spelled in full.
# Octets with a leading zero are rejected too — 010 is not an address, and
# it would read as 10 here and fail at the port binding.
valid_ipv4_address() {
    local ip="$1" octet
    local -a octets
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    IFS='.' read -r -a octets <<<"$ip"
    for octet in "${octets[@]}"; do
        if [[ "$octet" != "0" && "$octet" == 0* ]]; then
            return 1
        fi
        if (( octet > 255 )); then
            return 1
        fi
    done
    return 0
}

# Regular user only — podman runs rootless, and the models directory and
# config.env must be owned by the user who runs the server.
require_not_root() {
    if [[ "$(id -u)" -eq 0 ]]; then
        err "Don't run this as root (sudo). Run as your normal user."
    fi
}

# True if path exists, is a regular file, and is not empty.
file_usable() {
    [[ -f "$1" && -s "$1" ]]
}

# All prompts tolerate EOF (Ctrl-D): read fails, the default is used instead
# of the script dying with a cryptic set -e failure.
ask() {
    local varname="$1" prompt="$2" default="$3" val
    read -rp "$prompt [$default]: " val || val=""
    val="${val:-$default}"
    printf -v "$varname" '%s' "$val"
}

ask_number() {
    local varname="$1" prompt="$2" default="$3" val
    while true; do
        read -rp "$prompt [$default]: " val || val=""
        val="${val:-$default}"
        if [[ "$val" =~ ^[0-9]+$ ]]; then break; fi
        echo "  Please enter a number." >&2
    done
    printf -v "$varname" '%s' "$val"
}

# ask_yes_no <prompt> [y|n] — returns 0 on yes
ask_yes_no() {
    local prompt="$1" default="${2:-y}" reply
    if [[ "$default" == "y" ]]; then
        read -rp "$prompt [Y/n]: " reply || reply=""
        [[ ! "$reply" =~ ^[Nn] ]]
    else
        read -rp "$prompt [y/N]: " reply || reply=""
        [[ "$reply" =~ ^[Yy] ]]
    fi
}

# ask_yes_no_strict <prompt> [y|n] — returns 0 on yes
# A yes/no prompt that accepts nothing else. ask_yes_no reads any answer
# that is not "n" as yes, which is fine for a casual prompt and wrong for
# the engine upgrade: a user who types a version number there means
# something this script will not do, and silently getting the recommended
# version reads as consent to their own input. Anything that is not a
# clear yes or no is rejected and asked again. A bare Enter or end of input
# takes the default, so a piped or closed stdin cannot hang the script.
ask_yes_no_strict() {
    local prompt="$1" default="${2:-y}" reply hint="[Y/n]"
    if [[ "$default" == "n" ]]; then
        hint="[y/N]"
    fi
    while true; do
        if ! read -rp "$prompt $hint: " reply; then
            if [[ "$default" == "n" ]]; then return 1; else return 0; fi
        fi
        case "${reply//[[:space:]]/}" in
            "") if [[ "$default" == "n" ]]; then return 1; else return 0; fi ;;
            [Yy]|[Yy][Ee][Ss]) return 0 ;;
            [Nn]|[Nn][Oo])        return 1 ;;
            *) echo "  Please enter y/n" >&2 ;;
        esac
    done
}

# Load KEY=value pairs from a data file into the environment.
#
# The file is treated as pure DATA: values are never evaluated, quoted or
# expanded — a hand-edited file cannot inject commands. Full-line comments
# (#) and blank lines are ignored; CRLF line endings are tolerated. The value
# is everything after the FIRST '=', so values may contain '=' and spaces.
#
# Strict: returns non-zero (and the caller should abort) on malformed lines.
_load_kv_file() {
    local file="$1" line key value lineno=0
    if [[ ! -r "$file" ]]; then
        echo "Error: config file not found: $file" >&2
        return 1
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        lineno=$((lineno + 1))
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        if [[ -z "$line" || "$line" == \#* ]]; then
            continue
        fi
        if [[ "$line" != *=* ]]; then
            echo "Error: $file:$lineno — expected KEY=value, got: $line" >&2
            return 1
        fi
        key="${line%%=*}"
        value="${line#*=}"
        if [[ ! "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]]; then
            echo "Error: $file:$lineno — invalid variable name: $key" >&2
            return 1
        fi
        if ! config_key_allowed "$key"; then
            echo "Error: unknown setting on line $lineno: $key. Remove it, or run ./setup.sh." >&2
            return 1
        fi
        # A key already set in the environment wins over the config file:
        #   HALOGEN_REASONING_EFFORT=low ./run.sh
        # overrides the value written by setup.sh for that start. (${var+x}
        # expands to "x" when set, even to the empty string.)
        if [[ -n "${!key+x}" ]]; then
            continue
        fi
        printf -v "$key" '%s' "$value"
    done < "$file"
    return 0
}

# Usage: load_config <file>
load_config() {
    _load_kv_file "$1"
}

# rewrite_config_key <KEY> <value> [config-file] [insert-after-key]
# Back up the config file, replace KEY= (or add the key), and keep
# everything else byte-for-byte. Prints the backup path. The file defaults to
# $CONFIG_FILE, which every entry script sets. Pure text rewriting plus a copy:
# the config is never executed, so this is safe from setup.sh, which reads the
# old config with grep for exactly that reason.
#
# A key the file does not have yet is appended at the end. Pass
# [insert-after-key] to land it directly below that key instead: a
# config.env written by an older setup.sh has no HALOGEN_CHECKPOINT, and
# appending it would drop it under the "# Advanced (uncomment to override)"
# header, where it reads as part of the commented-out block.
rewrite_config_key() {
    local key="$1" value="$2" file="${3:-${CONFIG_FILE:-}}" after="${4:-}"
    local backup_path tmp seen=0 inserted_after=0
    if [[ -z "$file" ]]; then
        echo "rewrite_config_key: no config file given and CONFIG_FILE is unset" >&2
        return 1
    fi
    local lib_dir backups_dir ts
    lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    backups_dir="$(dirname "$lib_dir")/backups"
    mkdir -p "$backups_dir"
    # Backups hold the whole config, API key included. cp -a keeps the file's
    # own 0600; the directory needs tightening too so it is not listable.
    chmod 700 "$backups_dir" 2>/dev/null || true
    ts="$(date +%Y-%m-%d-%H-%M)"
    backup_path="$backups_dir/config.env-$ts"
    if [[ -e "$backup_path" ]]; then
        backup_path="$backups_dir/config.env-$ts-$(date +%S)"
    fi
    cp -a "$file" "$backup_path"
    tmp="$(mktemp "$(dirname "$file")/.config.env.tmp.XXXXXX")"
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            "$key="*)
                seen=1
                printf '%s=%s\n' "$key" "$value"
                ;;
            *)
                printf '%s\n' "$line"
                if [[ -n "$after" && $inserted_after -eq 0 ]]; then
                    case "$line" in
                        "$after="*)
                            printf '%s=%s\n' "$key" "$value"
                            inserted_after=1
                            ;;
                    esac
                fi
                ;;
        esac
    done < "$file" > "$tmp"
    if (( seen == 0 && inserted_after == 0 )); then
        printf '%s=%s\n' "$key" "$value" >> "$tmp"
    fi
    mv -f "$tmp" "$file"
    printf '%s\n' "$backup_path"
}

# generate_api_key — a new API key in the shape this stack uses: hl-gn- plus
# 24 hex characters. od reads a fixed byte count, so no pipe is closed
# early and the function is safe under `set -o pipefail`.
generate_api_key() {
    printf 'hl-gn-%s\n' "$(od -An -N18 -tx1 /dev/urandom | tr -d ' \n' | cut -c1-24)"
}

# api_key_present <config-file> — true when the file carries a
# HALOGEN_API_KEY with a non-empty value. Read with grep, never executed:
# the config may hold a secret and must stay data. A commented
# "# HALOGEN_API_KEY=" placeholder does not count as configured.
api_key_present() {
    local file="$1" line value
    [[ -f "$file" ]] || return 1
    line="$(grep -E '^HALOGEN_API_KEY=' "$file" 2>/dev/null | tail -n1 || true)"
    [[ -n "$line" ]] || return 1
    value="${line#*=}"
    [[ -n "$value" ]]
}

# GiB free on the filesystem that contains $1 (walks up if the path does not
# exist yet). Prints an integer. Returns 1 if df fails.
disk_avail_gib() {
    local path="$1"
    local avail
    while [[ -n "$path" && "$path" != "/" && ! -e "$path" ]]; do
        path="$(dirname "$path")"
    done
    [[ -e "$path" ]] || path="/"
    avail="$(df -B1G --output=avail "$path" 2>/dev/null | awk 'NR==2 {print $1}')"
    avail="${avail%G}"
    avail="${avail%g}"
    if [[ ! "$avail" =~ ^[0-9]+$ ]]; then
        return 1
    fi
    printf '%s\n' "$avail"
}

# True if a container with the given name exists (any state).
podman_container_exists() {
    local names
    names="$(podman ps -a --format '{{.Names}}' 2>/dev/null | tr '\n' ' ')" || return 1
    [[ " $names " == *" $1 "* ]]
}

# True if the container with the given name is currently running.
podman_container_running() {
    local running
    running="$(podman ps --format '{{.Names}}' 2>/dev/null | tr '\n' ' ')" || return 1
    [[ " $running " == *" $1 "* ]]
}

# running_model_key — the registry key of the model whose container runs.
# Prints nothing and returns 1 when no model runs. Every script that asks
# "which model is up" goes through here, so none of them re-walks the
# registry on its own.
running_model_key() {
    local key
    for key in "${MODEL_KEYS[@]}"; do
        local -n hfs_candidate="MODEL_CONTAINER_$key"
        if podman_container_running "$hfs_candidate"; then
            unset -n hfs_candidate
            printf '%s' "$key"
            return 0
        fi
        unset -n hfs_candidate
    done
    return 1
}

# server_running — a model from the registry runs right now, in either shape:
# with a checkpoint loaded or with the small models alone. Scripts that ask
# "is the server up" use this instead of one container name of their own.
server_running() {
    running_model_key >/dev/null
}

# normalize_image <value>
# Turns what a user types into a full image reference. A bare tag (0.20.7,
# latest), a :tag, or a complete reference all work.
normalize_image() {
    local value="$1"
    if [[ "$value" == */* ]]; then
        printf '%s\n' "$value"
    elif [[ "$value" == :* ]]; then
        printf '%s\n' "${HALOGEN_IMAGE_REPO}${value}"
    else
        printf '%s\n' "${HALOGEN_IMAGE_REPO}:${value}"
    fi
}

# image_version_local <image-ref> — the version the image on disk reports, read
# from its own org.opencontainers.image.version label. Prints nothing and
# returns 1 when podman is missing, the image is not here, or it carries no
# label.
image_version_local() {
    local ref="$1" ver
    have podman || return 1
    ver="$(podman image inspect "$ref" \
        --format '{{ index .Config.Labels "org.opencontainers.image.version" }}' \
        2>/dev/null)" || return 1
    if [[ "$ver" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        printf '%s\n' "$ver"
        return 0
    fi
    return 1
}

# image_version <image-ref> — the version a reference names: the tag when it is
# already a number, otherwise the version of the image on disk. Returns 1 when
# neither answers, so a caller can tell "no version" from "version 0".
image_version() {
    local tag="${1##*:}"
    if [[ "$tag" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        printf '%s\n' "$tag"
        return 0
    fi
    image_version_local "$1"
}

# image_version_upstream <image-ref> — the version the registry reports for
# this tag, read from the image config its manifest points at. Public
# registries answer after a bearer token and say where to get one in a 401
# challenge. Needs curl and python3, the same tools the model checks use.
# Prints nothing and returns 1 when offline, a tool is missing, the tag is
# unknown, or the registry does not use this shape — the caller then keeps the
# tag it has.
image_version_upstream() {
    local ref="$1" host rest repo tag www realm service scope token digest ver
    local accept='application/vnd.oci.image.manifest.v1+json, application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json'
    have curl || return 1
    have python3 || return 1
    [[ "$ref" == */* ]] || return 1
    host="${ref%%/*}"
    [[ "$host" == *.* || "$host" == *:* ]] || return 1
    rest="${ref#*/}"
    [[ "$rest" == *:* ]] || return 1
    tag="${rest##*:}"
    repo="${rest%:*}"

    www="$(curl -sS -o /dev/null -D - --connect-timeout 5 --max-time 15 \
             -H "Accept: $accept" "https://$host/v2/$repo/manifests/$tag" 2>/dev/null \
             | tr -d '\r' \
             | awk 'tolower($1) == "www-authenticate:" { sub(/^[^ ]+ /, ""); print; exit }')" || return 1
    realm="$(sed -n 's/.*realm="\([^"]*\)".*/\1/p' <<<"$www")"
    service="$(sed -n 's/.*service="\([^"]*\)".*/\1/p' <<<"$www")"
    scope="$(sed -n 's/.*scope="\([^"]*\)".*/\1/p' <<<"$www")"
    [[ -n "$realm" ]] || realm="https://$host/token"
    [[ -n "$scope" ]] || scope="repository:$repo:pull"

    token="$(curl -fsSL --connect-timeout 5 --max-time 15 \
               "${realm}?service=${service}&scope=${scope}" 2>/dev/null \
               | python3 -c 'import json,sys; print(json.load(sys.stdin).get("token",""))' 2>/dev/null)" || return 1
    [[ -n "$token" ]] || return 1

    digest="$(curl -fsSL --connect-timeout 5 --max-time 15 \
                -H "Authorization: Bearer $token" -H "Accept: $accept" \
                "https://$host/v2/$repo/manifests/$tag" 2>/dev/null \
                | python3 -c 'import json,sys; print(json.load(sys.stdin).get("config",{}).get("digest",""))' 2>/dev/null)" || return 1
    [[ "$digest" == sha256:* ]] || return 1

    ver="$(curl -fsSL --connect-timeout 5 --max-time 15 \
             -H "Authorization: Bearer $token" \
             "https://$host/v2/$repo/blobs/$digest" 2>/dev/null \
             | python3 -c 'import json,sys; print((json.load(sys.stdin).get("config") or {}).get("Labels", {}).get("org.opencontainers.image.version", ""))' 2>/dev/null)" || return 1
    [[ "$ver" =~ ^[0-9]+(\.[0-9]+)*$ ]] || return 1
    printf '%s\n' "$ver"
}

# resolve_moving_tag <image-ref> — a `latest` reference with its tag replaced by
# the version the registry says `latest` is now. Everything else comes back
# unchanged, and so does `latest` when the registry cannot be reached: a
# version nobody could confirm is not worth writing down.
resolve_moving_tag() {
    local ref="$1" ver
    if [[ "${ref##*:}" == "latest" ]] && ver="$(image_version_upstream "$ref")"; then
        printf '%s\n' "${ref%:*}:$ver"
    else
        printf '%s\n' "$ref"
    fi
}

# image_display <image-ref> — a reference for a report line. A version tag is
# already the answer; a moving tag gains the version of the image on disk:
# `ghcr.io/…:latest (v0.20.7)`. Nothing is fetched to find it.
image_display() {
    local ref="$1" ver=""
    [[ "${ref##*:}" =~ ^[0-9] ]] || ver="$(image_version_local "$ref")" || ver=""
    if [[ -n "$ver" ]]; then
        printf '%s (v%s)' "$ref" "$ver"
    else
        printf '%s' "$ref"
    fi
}

# version_label <image-ref> — the tag for display, prefixed with "v" when it
# looks like a version number. `latest` and sha tags keep their own name, so
# a prompt never reads "vlatest".
version_label() {
    local tag="${1##*:}"
    if [[ "$tag" =~ ^[0-9] ]]; then
        printf 'v%s' "$tag"
    else
        printf '%s' "$tag"
    fi
}

# ── Quant selection ──────────────────────────────────────────────────────────
# A deployment runs one quant generation. Everything here takes the
# checkpoint's base name (as in HALOGEN_CHECKPOINT) and answers what that
# quant needs on disk.

# selected_checkpoint [config-value] [models-dir]
# The base name of the checkpoint this deployment actually runs. A set
# HALOGEN_CHECKPOINT decides it. Unset, this mirrors the engine's own
# auto-detect: a volume holding w4b and not v2 keeps serving w4b and
# downloads nothing, so w4b is the honest answer there; every other case
# runs v2, the engine's default since 0.15.0.
selected_checkpoint() {
    local cp="${1:-${HALOGEN_CHECKPOINT:-}}"
    local dir="${2:-${MODELS_DIR:-}}"
    if [[ -n "$cp" ]]; then
        printf '%s\n' "$(basename "$cp")"
        return 0
    fi
    if [[ -n "$dir" && -f "$dir/$HF_LEGACY_CHECKPOINT_FILE" \
          && ! -f "$dir/$HF_CHECKPOINT_FILE" ]]; then
        printf '%s\n' "$HF_LEGACY_CHECKPOINT_FILE"
        return 0
    fi
    printf '%s\n' "$HF_CHECKPOINT_FILE"
}

# quant_is_legacy <base-name> — true for the deprecated w4b quant.
quant_is_legacy() {
    [[ "$1" == "$HF_LEGACY_CHECKPOINT_FILE" ]]
}

# quant_files <base-name> — the .hgn files that quant needs, one per line.
# w4b is two files (the checkpoint and its quality sidecar); v2 and ht43 are
# one checkpoint each plus the lookup table they share.
quant_files() {
    if quant_is_legacy "$1"; then
        printf '%s\n' "$HF_LEGACY_CHECKPOINT_FILE" "$HF_LEGACY_OVERLAY_FILE"
    elif [[ "$1" == "$HF_HT43_CHECKPOINT_FILE" ]]; then
        printf '%s\n' "$HF_HT43_CHECKPOINT_FILE" "$HF_NGRAM_FILE"
    else
        printf '%s\n' "$HF_CHECKPOINT_FILE" "$HF_NGRAM_FILE"
    fi
}

# other_quant_files <base-name> — the .hgn files belonging to the quant this
# deployment does NOT run. Excluded from every download so one switch never
# pulls every checkpoint when only one is wanted. The lookup table is shared
# by v2 and ht43, so it is excluded only for w4b, which does not read it.
other_quant_files() {
    if quant_is_legacy "$1"; then
        printf '%s\n' "$HF_CHECKPOINT_FILE" "$HF_HT43_CHECKPOINT_FILE" "$HF_NGRAM_FILE"
    elif [[ "$1" == "$HF_HT43_CHECKPOINT_FILE" ]]; then
        printf '%s\n' "$HF_CHECKPOINT_FILE" "$HF_LEGACY_CHECKPOINT_FILE" "$HF_LEGACY_OVERLAY_FILE"
    else
        printf '%s\n' "$HF_HT43_CHECKPOINT_FILE" "$HF_LEGACY_CHECKPOINT_FILE" "$HF_LEGACY_OVERLAY_FILE"
    fi
}

# weights_fresh — "current" when every weight file this deployment runs
# matches the size the Hugging Face repo lists right now, "changed" when a
# size differs, and nothing when the repo cannot be reached: an offline
# report says nothing about freshness, so the caller drops the line. Sizes
# are compared, never hashes: the listing answers in a second, hashing a
# full weight set would take minutes.
weights_fresh() {
    local dir ck json f
    dir="$(model_dir qwen)"
    ck="$(selected_checkpoint "$(server_setting HALOGEN_CHECKPOINT)" "$dir")"
    json="$(curl -fsSL --connect-timeout 3 --max-time 5 "$HF_TREE_API" 2>/dev/null)" || return 1
    local -a files=()
    while read -r f; do
        [ -n "$f" ] && files+=("$f")
    done < <(quant_files "$ck")
    [ "$(server_setting HALOGEN_VISION_TOWER)" = "1" ] && files+=("$HF_VISION_FILE")
    HFS_WF_JSON="$json" HFS_WF_DIR="$dir" python3 - "${files[@]}" <<'PY'
import json, os, sys
tree = {e["path"]: (e.get("lfs") or {}).get("size") for e in json.loads(os.environ["HFS_WF_JSON"])}
d = os.environ["HFS_WF_DIR"]
for f in sys.argv[1:]:
    want = tree.get(f)
    if want is None:
        continue
    try:
        got = os.path.getsize(os.path.join(d, f))
    except OSError:
        print("changed")
        break
    if got != want:
        print("changed")
        break
else:
    print("current")
PY
}

# quant_floor_gib <file-name> — the local size floor in GiB, used only when
# the repo's live listing is unavailable. A file under its floor is treated
# as truncated. 0 means no floor beyond the empty-file check.
quant_floor_gib() {
    case "$1" in
        "$HF_LEGACY_CHECKPOINT_FILE") printf '110\n' ;;
        "$HF_CHECKPOINT_FILE")        printf '55\n'  ;;
        "$HF_HT43_CHECKPOINT_FILE")   printf '50\n'  ;;
        "$HF_NGRAM_FILE")            printf '42\n'  ;;
        "$HF_LEGACY_OVERLAY_FILE")   printf '2\n'   ;;
        *)                           printf '0\n'   ;;
    esac
}

# quant_download_gib <base-name> — the download this model needs on a fresh
# volume, in GiB, for prompts.
quant_download_gib() {
    case "$1" in
        "$HF_LEGACY_CHECKPOINT_FILE") printf '118\n' ;;
        "$HF_HT43_CHECKPOINT_FILE")   printf '102\n' ;;
        *)                            printf '110\n' ;;
    esac
}

# quant_expected_gib <file-name> — the file's published size in GiB, used
# only as the offline estimate by weights_remaining_gib. The repo's live
# listing wins whenever it is reachable.
quant_expected_gib() {
    case "$1" in
        "$HF_LEGACY_CHECKPOINT_FILE") printf '110\n' ;;
        "$HF_CHECKPOINT_FILE")        printf '62\n'  ;;
        "$HF_HT43_CHECKPOINT_FILE")   printf '54\n'  ;;
        "$HF_NGRAM_FILE")             printf '48\n'  ;;
        "$HF_LEGACY_OVERLAY_FILE")    printf '3\n'   ;;
        "$HF_VISION_FILE")            printf '1\n'   ;;
        *)                            printf '0\n'   ;;
    esac
}

# weights_remaining_gib <models-dir> <vision 0|1> <checkpoint-base-name>
# The GiB a download would actually fetch, rounded up to whole GiB: every
# missing file at its full size, every present-but-short file by its
# missing part, every complete file not at all. Sizes come from the repo's
# live listing when reachable, from quant_expected_gib otherwise. Tokenizer
# files are a few MB and never counted. Callers use this for download
# prompts so a volume that already holds the shared lookup table (or the
# vision sidecar) is never quoted the full download again.
weights_remaining_gib() {
    local dir="$1" vision="${2:-0}" ck="${3:-$HF_CHECKPOINT_FILE}"
    local table f path actual expected remaining=0
    table="$(hf_remote_table 2>/dev/null)" || table=""
    local -a files=()
    local qf
    while read -r qf; do
        if [[ -n "$qf" ]]; then
            files+=("$qf")
        fi
    done < <(quant_files "$ck")
    if [[ "$vision" == "1" ]]; then
        files+=("$HF_VISION_FILE")
    fi
    for f in "${files[@]}"; do
        path="$dir/$f"
        expected="$(awk -v f="$f" '$1 == f {print $3; exit}' <<<"$table")"
        if [[ ! "$expected" =~ ^[0-9]+$ ]]; then
            expected=$(( $(quant_expected_gib "$f") * 1073741824 ))
        fi
        if [[ -f "$path" ]]; then
            actual="$(stat -c '%s' "$path" 2>/dev/null || echo 0)"
            [[ "$actual" =~ ^[0-9]+$ ]] || actual=0
            if (( actual < expected )); then
                remaining=$(( remaining + expected - actual ))
            fi
        else
            remaining=$(( remaining + expected ))
        fi
    done
    printf '%s\n' $(( (remaining + 1073741823) / 1073741824 ))
}

# download_gib_estimate <dir> <vision> <ck> — the GiB a download would fetch,
# for a prompt: the live remaining size when it can be measured, otherwise the
# quant's whole fresh-volume size.
download_gib_estimate() {
    local n
    n="$(weights_remaining_gib "$1" "$2" "$3")"
    if (( n == 0 )); then
        n="$(quant_download_gib "$3")"
    fi
    printf '%s\n' "$n"
}

# print_weights_status <weights-check-output> — the listing behind a
# weights_check: what is missing and what is short as warnings, what is
# present as confirmations. One place, so every script reads the weights the
# same way.
print_weights_status() {
    local st file detail
    while read -r st file detail; do
        case "$st" in
            missing)    warn "missing:    $file" ;;
            incomplete) warn "incomplete: $file ($detail)" ;;
        esac
    done <<<"$1"
    while read -r st file detail; do
        case "$st" in
            ok|unverified) ok "present:    $file" ;;
        esac
    done <<<"$1"
}

# v2_installed [models-dir] — true when the v2 checkpoint is on disk and
# big enough to be a real file. The floor matters: a truncated or zero-byte
# v2 is not "already downloaded", and calling it that would skip a download
# that is genuinely needed. A volume holding both quants uses this to tell
# a real v2 from a half-written one. Apparent size (stat %s), not disk
# usage, so a sparse file measures correctly.
v2_installed() {
    local dir="${1:-${MODELS_DIR:-}}"
    local file size floor
    [[ -n "$dir" && -f "$dir/$HF_CHECKPOINT_FILE" ]] || return 1
    file="$dir/$HF_CHECKPOINT_FILE"
    size="$(stat -c '%s' "$file" 2>/dev/null || echo "")"
    [[ "$size" =~ ^[0-9]+$ ]] || return 1
    floor="$(quant_floor_gib "$HF_CHECKPOINT_FILE")"
    (( size >= floor * 1073741824 ))
}

# checkpoint_host_path <container-path> <models-dir> — the host file behind
# a HALOGEN_CHECKPOINT value. The volume is mounted at /models, so the path
# maps onto MODELS_DIR. A value outside /models/ cannot be checked locally:
# the base name in <models-dir> is used and a warning says so.
checkpoint_host_path() {
    local cp="$1" dir="$2" rel
    if [[ "$cp" == /models/* && "$cp" != /models ]]; then
        rel="${cp#/models/}"
        printf '%s/%s\n' "$dir" "$rel"
        return 0
    fi
    warn "HALOGEN_CHECKPOINT is outside the model folder. Checking $(basename "$cp") in $dir instead."
    printf '%s/%s\n' "$dir" "$(basename "$cp")"
}

# image_tag_ge <image-ref> <min-version> — true when the image's tag is at
# or above <min-version>. A non-numeric tag (latest, a digest) counts as
# capable, so newer behaviour is never skipped for it.
image_tag_ge() {
    local ref="$1" min="$2" tag
    tag="${ref##*:}"
    if [[ ! "$tag" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        return 0
    fi
    [[ "$(printf '%s\n%s\n' "$tag" "$min" | sort -V | head -n1)" == "$min" ]]
}

# ── Hugging Face helpers ─────────────────────────────────────────────────────

# sha256 of a file; prints nothing when the file cannot be hashed. The `|| true`
# keeps a failed sha256sum from aborting a caller under `set -o pipefail`.
file_sha256() {
    sha256sum "$1" 2>/dev/null | cut -d' ' -f1 || true
}

# hf_remote_table — one API call, one line per LFS file in the weights repo:
#   <path> <sha256> <size-bytes>
# Returns 1 when the repo is unreachable, and 2 when curl or python3 is
# missing — so a caller can tell "no network" from "no tooling".
# Never cached: every call is the repo's current state.
hf_remote_table() {
    local json
    if ! have curl; then
        echo "hf_remote_table: curl not found" >&2
        return 2
    fi
    if ! have python3; then
        echo "hf_remote_table: python3 not found" >&2
        return 2
    fi
    if ! json="$(curl -fsSL --connect-timeout 5 --max-time 20 "$HF_TREE_API" 2>/dev/null)"; then
        echo "hf_remote_table: could not reach the HF API (offline?)" >&2
        return 1
    fi
    python3 -c '
import json, sys
for entry in json.load(sys.stdin):
    if "lfs" in entry:
        print(entry["path"], entry["lfs"]["oid"], entry["lfs"]["size"])
' <<<"$json"
}

# hf_remote_sha256 <filename>
# Prints the sha256 the HF repo currently lists for the file (the LFS "oid"
# in the tree API). Returns 1 when offline or when the file is not in the
# repo, 2 when curl or python3 is missing.
hf_remote_sha256() {
    local file="$1" table oid rc=0
    table="$(hf_remote_table 2>/dev/null)" || rc=$?
    if (( rc == 2 )); then
        echo "hf_remote_sha256: reading the repo's file list needs python3" >&2
        return 2
    fi
    oid="$(awk -v f="$file" '$1 == f {print $2; exit}' <<<"$table")"
    if [[ ! "$oid" =~ ^[0-9a-f]{64}$ ]]; then
        echo "hf_remote_sha256: $file not found in $HF_REPO_ID (or offline)" >&2
        return 1
    fi
    printf '%s\n' "$oid"
}

# Bytes as GiB with one decimal, for the size reports. 1073741824 -> 1.0
bytes_gib() {
    awk -v b="${1:-0}" 'BEGIN { printf "%.1f", b / 1073741824 }'
}

# _weights_check_pass <models-dir> <vision> <table> [checkpoint-base-name]
# The core pass. With a non-empty <table> (from hf_remote_table) sizes are
# compared exactly; with an empty one the local floors from quant_floor_gib
# are used. The files checked are the ones the named quant needs (see
# quant_files), plus the tokenizer and, when vision is on, the sidecar.
# Prints one line per file: "<status> <file> <detail>". Status is
#   ok         present, and the size matches the repo's current listing
#   unverified present, size plausible, no listing available
#   missing    not on disk
#   incomplete present but the wrong size (truncated / partial)
# Sizes in <detail> are GiB, for display.
_weights_check_pass() {
    local dir="$1" vision="$2" table="$3" ck="${4:-$HF_CHECKPOINT_FILE}" rc=0
    local -a files=()
    local qf
    while read -r qf; do
        if [[ -n "$qf" ]]; then
            files+=("$qf")
        fi
    done < <(quant_files "$ck")
    if [[ "$vision" == "1" ]]; then
        files+=("$HF_VISION_FILE")
    fi

    local f path actual expected floor
    for f in "${files[@]}"; do
        path="$dir/$f"
        if [[ ! -f "$path" ]]; then
            printf 'missing %s -\n' "$f"
            rc=1
            continue
        fi
        actual="$(stat -c '%s' "$path" 2>/dev/null || echo "")"
        if [[ ! "$actual" =~ ^[0-9]+$ ]]; then
            printf 'missing %s -\n' "$f"
            rc=1
            continue
        fi
        expected="$(awk -v f="$f" '$1 == f {print $3; exit}' <<<"$table")"
        if [[ -n "$expected" ]]; then
            if [[ "$actual" == "$expected" ]]; then
                printf 'ok %s %s GiB\n' "$f" "$(bytes_gib "$actual")"
            else
                printf 'incomplete %s %s GiB of %s GiB\n' "$f" "$(bytes_gib "$actual")" "$(bytes_gib "$expected")"
                rc=1
            fi
        else
            floor="$(quant_floor_gib "$f")"
            if (( actual < floor * 1073741824 )); then
                # No listing: the local size floor for this file.
                printf 'incomplete %s %s GiB\n' "$f" "$(bytes_gib "$actual")"
                rc=1
            elif (( actual == 0 )); then
                printf 'incomplete %s %s GiB\n' "$f" "$(bytes_gib "$actual")"
                rc=1
            else
                printf 'unverified %s %s GiB\n' "$f" "$(bytes_gib "$actual")"
            fi
        fi
    done

    local tf
    for tf in "${HF_TOKENIZER_REQUIRED[@]}"; do
        if [[ ! -s "$dir/$tf" ]]; then
            printf 'missing %s -\n' "$tf"
            rc=1
        fi
    done
    return $rc
}

# weights_check <models-dir> [vision 0|1] [mode auto|remote|local] [checkpoint-base-name]
# One line per file this repo needs: "<status> <file> <detail>" (see
# _weights_check_pass). Returns 0 when every required file is ok or
# unverified, 1 otherwise.
#
# mode auto (default): local floors first. The repo's exact byte sizes are
#   consulted only when the local pass already found a problem, so a complete
#   tree costs no network call and an offline start is not delayed. run.sh
#   uses this.
# mode remote: always compare against the repo's live exact sizes, so a
#   truncated file is caught by size alone. setup.sh uses this.
# mode local: never touch the network.
weights_check() {
    local dir="$1" vision="${2:-0}" mode="${3:-auto}" ck
    ck="$(selected_checkpoint "${4:-}")"

    if [[ "$mode" == "local" ]]; then
        _weights_check_pass "$dir" "$vision" "" "$ck"
        return $?
    fi

    if [[ "$mode" == "auto" ]]; then
        local first
        if first="$(_weights_check_pass "$dir" "$vision" "" "$ck")"; then
            printf '%s\n' "$first"
            return 0
        fi
    fi

    local table
    table="$(hf_remote_table 2>/dev/null)" || table=""
    _weights_check_pass "$dir" "$vision" "$table" "$ck"
}

# hf_download_excludes [vision 0|1] [checkpoint-base-name]
# Prints, one per line, the weights-repo files this deployment does not need:
#   - the files of the quant generation this deployment does not run, so a
#     v2 volume never pulls w4b and its sidecar (~118 GiB) and a w4b
#     volume never pulls v2 and its lookup table (~110 GiB)
#   - the vision sidecar, unless vision is enabled (0.84 GiB)
#   - the speed overlay, which only HALOGEN_CK_OVERLAY names (2.5 GiB)
#   - the MTP head, which only a GGUF trunk reads — the .hgn checkpoint
#     carries its own head (1.5 GiB)
# Skipping them is safe: the engine's own HALOGEN_DOWNLOAD fires only when the
# checkpoint is absent, and its sidecar refresh only ever touches
# <checkpoint>.overlay.hgn, so nothing re-fetches an excluded file. Turning
# vision on and re-running setup fetches the sidecar then.
hf_download_excludes() {
    local vision="${1:-0}" ck
    ck="$(selected_checkpoint "${2:-}")"
    printf '%s\n' "$HF_SPEED_OVERLAY_FILE" "$HF_MTP_FILE"
    other_quant_files "$ck"
    if [[ "$vision" != "1" ]]; then
        printf '%s\n' "$HF_VISION_FILE"
    fi
}

# hf_cli_fetch <dir> <hf-download-args...> — fetch through the host 'hf' CLI,
# then the PyPI 'uvx hf', with the two failure rules both downloads share: a
# failing host CLI ends the attempt, a failing uvx does not — its first run
# resolves the package from PyPI, so a network failure there is not a failed
# download. Offline mode is cleared so a download is always a download.
# On return HF_CLI_FETCHED says what happened: "yes" (something downloaded),
# "failed" (the host CLI ran and failed — the caller stops),
# "failed-uvx" (uvx ran and failed — the caller falls through),
# "none" (neither CLI is installed).
hf_cli_fetch() {
    HF_CLI_FETCHED=none
    local dir="$1"
    shift
    if have hf; then
        info "Downloading with the host 'hf' CLI (resumes if interrupted)..."
        if HF_HUB_OFFLINE=0 hf download "$HF_REPO_ID" "$@" --local-dir "$dir"; then
            HF_CLI_FETCHED=yes
        else
            HF_CLI_FETCHED=failed
        fi
        return 0
    fi
    if have uvx; then
        info "Downloading with 'uvx hf' (resumes if interrupted)..."
        if HF_HUB_OFFLINE=0 uvx hf download "$HF_REPO_ID" "$@" --local-dir "$dir"; then
            HF_CLI_FETCHED=yes
        else
            HF_CLI_FETCHED=failed-uvx
            warn "'uvx hf' failed (PyPI unreachable?) — falling back."
        fi
    fi
}

# hf_download_models <dest-dir> [image] [vision 0|1] [checkpoint-base-name]
# Fetch the weights repo into <dest-dir> with the same command the engine's
# entrypoint runs for HALOGEN_DOWNLOAD:
#   HF_HUB_OFFLINE=0 hf download <repo> --local-dir <dir>
# minus the files hf_download_excludes() names, so a config pays only for the
# quant it runs and, if vision is off, not for the sidecar. Resumable.
# Preference: host `hf`, then `uvx hf` (the same CLI, no install beyond uv),
# then the engine image's own `hf` (podman; no GPU needed, so this works
# before a kernel-param reboot), then resumable curl. Returns non-zero on
# failure; whatever arrived is left in place so a re-run resumes.
hf_download_models() {
    local dir="$1" image="${2:-}" vision="${3:-0}" ck
    ck="$(selected_checkpoint "${4:-}")"
    mkdir -p "$dir"

    # Built once; both the host and the container path use it.
    local -a excludes=()
    local pat
    while read -r pat; do
        if [[ -n "$pat" ]]; then
            excludes+=(--exclude "$pat")
        fi
    done < <(hf_download_excludes "$vision" "$ck")

    # The host CLIs first — one ladder, shared with hf_fetch_file.
    hf_cli_fetch "$dir" "${excludes[@]}"
    case "$HF_CLI_FETCHED" in
        yes)    return 0 ;;
        failed) return 1 ;;
        # failed-uvx and none fall through: the image, then curl.
    esac

    if have podman && [[ -n "$image" ]] && podman image exists "$image" 2>/dev/null; then
        info "Downloading the weights with the engine image's own 'hf' (resumes if interrupted)..."
        local -a args=(run --rm --entrypoint /usr/local/bin/hf -e HF_HUB_OFFLINE=0)
        # Give hf a tty when we have one, so its progress bars render; without
        # one it goes quiet for the length of a 110 GiB transfer.
        if [[ -t 1 ]]; then
            args+=(-t)
        fi
        if [[ -n "${HF_TOKEN:-}" ]]; then
            args+=(-e "HF_TOKEN=$HF_TOKEN")
        fi
        args+=(-v "$dir:/models")
        args+=("$image" download "$HF_REPO_ID" --local-dir /models)
        args+=("${excludes[@]}")
        podman "${args[@]}"
        return $?
    fi

    if have curl; then
        warn "Neither 'hf' nor the engine image is usable — falling back to resumable curl."
        _hf_curl_fetch_tree "$dir" "$vision" "$ck"
        return $?
    fi

    warn "No download tool found. Install uv or curl, then try again."
    return 1
}

# _hf_curl_fetch_tree <dest-dir> [vision 0|1] [checkpoint-base-name]
# Last-resort fetch with curl: every LFS file the repo lists (or the names
# this repo knows for the selected quant, when offline), then the tokenizer.
# Single connection per file, resumable with -C -. The engine never uses this
# path; it exists so a host with neither `hf` nor a usable image can still
# get the weights.
_hf_curl_fetch_tree() {
    local dir="$1" vision="${2:-0}" ck
    ck="$(selected_checkpoint "${3:-}")"
    local rc=0 f expected actual
    local table table_rc=0
    table="$(hf_remote_table 2>/dev/null)" || table_rc=$?

    local -a excluded=()
    local x
    while read -r x; do
        if [[ -n "$x" ]]; then
            excluded+=("$x")
        fi
    done < <(hf_download_excludes "$vision" "$ck")

    local -a names=()
    if [[ -n "$table" ]]; then
        while read -r f _ _; do
            if [[ -n "$f" ]]; then
                names+=("$f")
            fi
        done <<<"$table"
    else
        if (( table_rc == 2 )); then
            warn "python3 is missing. Fetching the known files only."
        else
            warn "Offline. Fetching the known files only."
        fi
        names=()
        local qf
        while read -r qf; do
            if [[ -n "$qf" ]]; then
                names+=("$qf")
            fi
        done < <(quant_files "$ck")
        if [[ "$vision" == "1" ]]; then
            names+=("$HF_VISION_FILE")
        fi
    fi

    for f in "${names[@]}"; do
        if _key_in_list "$f" excluded; then
            info "Skipping $f (not needed by this configuration)."
            continue
        fi
        expected="$(awk -v f="$f" '$1 == f {print $3; exit}' <<<"$table")"
        actual="$(stat -c '%s' "$dir/$f" 2>/dev/null || echo 0)"
        if [[ -n "$expected" && "$actual" == "$expected" ]]; then
            ok "Already downloaded: $f"
            continue
        fi
        echo "  Downloading $f (resumable) ..."
        mkdir -p "$dir/$(dirname "$f")"
        if ! curl -fL -C - --retry 3 --retry-delay 5 -o "$dir/$f" "$HF_RESOLVE_URL/$f"; then
            warn "Download failed: $f"
            rc=1
            continue
        fi
        if [[ -n "$expected" ]]; then
            actual="$(stat -c '%s' "$dir/$f" 2>/dev/null || echo 0)"
            if [[ "$actual" != "$expected" ]]; then
                warn "Size mismatch for $f: got $actual, expected $expected"
                rc=1
            fi
        fi
    done

    for f in "${HF_TOKENIZER_FILES[@]}"; do
        if [[ -s "$dir/$f" ]]; then
            continue
        fi
        mkdir -p "$dir/$(dirname "$f")"
        echo "  Downloading $f ..."
        if ! curl -fL --retry 3 -o "$dir/$f" "$HF_RESOLVE_URL/$f"; then
            warn "Download failed: $f"
            rc=1
        fi
    done
    return $rc
}

# hf_fetch_file <filename> <expected-sha256> <dest-dir>
# Downloads one small file from the weights repo and verifies its sha256.
# Uses `hf download` when the CLI is present, then `uvx hf`, then curl with
# resume (-C -). For small files (the vision sidecar); the ~110 GiB weights
# tree goes through hf_download_models().
hf_fetch_file() {
    local file="$1" expected="$2" dir="$3"
    local fpath="$dir/$file" actual
    local fetched=false

    mkdir -p "$dir"
    # Already here and correct? Skip. Here but wrong? Delete and re-download.
    if [[ -f "$fpath" ]]; then
        actual="$(file_sha256 "$fpath")"
        if [[ "$actual" == "$expected" ]]; then
            ok "Already downloaded and verified: $file"
            return 0
        fi
        warn "Existing $file does not match the repo's sha256 — re-downloading."
        rm -f "$fpath"
    fi

    # The host CLIs first — one ladder, shared with hf_download_models.
    hf_cli_fetch "$dir" "$file"
    case "$HF_CLI_FETCHED" in
        yes)    fetched=true ;;
        failed) warn "Download failed: $file"; return 1 ;;
        # failed-uvx and none fall through to curl.
    esac

    if [[ "$fetched" != "true" ]]; then
        if have curl; then
            echo "  Downloading $file (no working hf CLI; resumable curl) ..."
            if ! curl -fL -C - --retry 3 -o "$fpath" "$HF_RESOLVE_URL/$file"; then
                warn "Download failed: $file"
                return 1
            fi
        else
            warn "Can't download $file. Install curl, hf, or uvx, then try again."
            return 1
        fi
    fi
    actual="$(file_sha256 "$fpath")"
    if [[ "$actual" != "$expected" ]]; then
        warn "CHECKSUM MISMATCH for $file: got $actual, expected $expected"
        return 1
    fi
    ok "Downloaded and verified: $file"
}
