# shellcheck shell=bash
# shellcheck disable=SC2034  # read by the scripts that source this part

# registry.sh — the single source of truth for the models: names,
# labels, containers, folders, and the running-state helpers every
# script shares. The NPU sidecar's knobs live here too.

MODEL_KEYS=(qwen inkling flint)
MODEL_LABEL_qwen="Qwen3.8-Flash-Next"
MODEL_LABEL_inkling="Inkling"
MODEL_LABEL_flint="Flint"
MODEL_CONTAINER_qwen="halogen-flash"
MODEL_CONTAINER_inkling="halogen-inkling"
MODEL_CONTAINER_flint="halogen-flash-flint"
# The image a model runs in. Empty means config.env decides: that image is
# the one setup.sh installs and refresh.sh updates. A model that ships only
# in its own build names it here instead.
MODEL_IMAGE_qwen=""
MODEL_IMAGE_inkling="ghcr.io/peonist-ai/halogen-flash-server:0.20.7-inkling-preview"
MODEL_IMAGE_flint="ghcr.io/peonist-ai/halogen-flash-server:0.21.0-flint-preview"
# The context a model needs. Empty means config.env decides.
MODEL_CTX_qwen=""
MODEL_CTX_inkling="524288"
MODEL_CTX_flint=""
MODEL_SERVE_qwen=""
MODEL_SERVE_inkling=""
MODEL_SERVE_flint="flint"
MODEL_MOUNT_RW_qwen=0
MODEL_MOUNT_RW_inkling=0
MODEL_MOUNT_RW_flint=1
MODEL_CREATE_DIR_qwen=0
MODEL_CREATE_DIR_inkling=0
MODEL_CREATE_DIR_flint=1

model_dir() { # <key> — the folder the model's files live in
    # The main model's folder follows the settings: the environment wins over
    # the config file (MODELS_DIR=/somewhere ./bin/run.sh), the config wins over
    # the default — the same precedence server_setting reads with.
    case "$1" in
        qwen)
            local d
            d="$(server_setting MODELS_DIR "$HOME/models/halogen/qwen")"
            if [ ! -d "$d" ] && [ -d "$HOME/models/halogen-models" ] && [ -z "$(server_setting MODELS_DIR)" ]; then
                d="$HOME/models/halogen-models"
            fi
            printf '%s' "$d"
            ;;
        inkling)
            local d="$HOME/models/halogen/inkling"
            if [ ! -d "$d" ] && [ -d "$HOME/models/halogen-inkling" ]; then
                d="$HOME/models/halogen-inkling"
            fi
            printf '%s' "$d"
            ;;
        flint)
            local d="$HOME/models/halogen/flint"
            if [ ! -d "$d" ] && [ -d "$HOME/models/halogen-flint" ]; then
                d="$HOME/models/halogen-flint"
            fi
            printf '%s' "$d"
            ;;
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
#   PORT=9999 ./bin/run.sh
# overrides what setup.sh wrote for this start. config.env is otherwise the
# only source: run.sh refuses to start without it, so a running server always
# has its port and key there. With no config.env and no default, the answer is
# empty and the caller says the server is not set up.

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

# container_env <name> — the env of a container, one KEY=value per line, read
# as data. Empty when podman or the container is gone.
container_env() {
    podman inspect "$1" --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null
}

# server_without_checkpoint <container> — the running server was started with the
# NPU's small models and no big checkpoint. One server, one port, one name:
# the checkpoint is a slot in it, and this says whether that slot is filled.

# server_without_checkpoint <container> — the running server was started with the
# NPU's small models and no big checkpoint. One server, one port, one name:
# the checkpoint is a slot in it, and this says whether that slot is filled.
server_without_checkpoint() {
    container_env "$1" | grep -q '^_hg_npu_alone=1$'
}

# model_stop_name <container> <label> — how a model names itself while it is
# being stopped. The same container holds two shapes, and saying the big
# model's label while stopping the small models alone reads as a lie.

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

# served_sidecars_line — served_sidecars as one comma-separated line, empty
# when nothing answers. Report scripts print this and add their own words.
served_sidecars_line() {
    local list
    list="$(served_sidecars | paste -sd, - | sed 's/,/, /g')" || list=""
    printf '%s' "$list"
}

# server_answers <port> [key] — the server answers /v1/models right now.

# server_answers <port> [key] — the server answers /v1/models right now.
server_answers() {
    curl -sf -m 3 -H "Authorization: Bearer ${2:-none}" \
        "http://127.0.0.1:${1}/v1/models" >/dev/null 2>&1
}

# server_first_model <port> [key] — the id the server's model list names
# first. Empty when the server does not answer.

# server_first_model <port> [key] — the id the server's model list names
# first. Empty when the server does not answer.
server_first_model() {
    curl -s -m 5 -H "Authorization: Bearer ${2:-none}" "http://127.0.0.1:${1}/v1/models" \
        | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"][0]["id"])' 2>/dev/null || true
}

# HFS_LOG_DIR — where the engine's start logs live. Machine level, like the
# config fallback: a plugin update replaces the script folder, and the log that
# explains a failed start has to outlive it.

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

# npu_models — the list config.env names, empty when the sidecar is not asked
# for. Paths are allowed in it: a checkpoint of your own is named by its folder.
npu_models() {
    server_setting HALOGEN_NPU_MODELS
}

# npu_wanted — config.env asks for the sidecar.

# npu_wanted — config.env asks for the sidecar.
npu_wanted() {
    [ -n "$(npu_models)" ]
}

# npu_ready — asked for and the device is there: run.sh passes it in.

# npu_ready — asked for and the device is there: run.sh passes it in.
npu_ready() {
    npu_wanted && [ -n "$(npu_device)" ]
}

# npu_dir — where the sidecar's files live, beside the big model directories.

# npu_dir — where the sidecar's files live, beside the big model directories.
npu_dir() {
    local d="$HOME/models/halogen/npu"
    if [ -d "$d" ]; then
        printf '%s' "$d"
        return 0
    fi
    local legacy
    legacy="$(model_dir "${MODEL_KEYS[0]}")/npu"
    if [ -d "$legacy" ]; then
        printf '%s' "$legacy"
        return 0
    fi
    if [ -d "$HOME/models/halogen-models/npu" ]; then
        printf '%s' "$HOME/models/halogen-models/npu"
        return 0
    fi
    printf '%s' "$d"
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

# True if a container with the given name exists (any state).
podman_container_exists() {
    local names
    names="$(podman ps -a --format '{{.Names}}' 2>/dev/null | tr '\n' ' ')" || return 1
    [[ " $names " == *" $1 "* ]]
}

# True if the container with the given name is currently running.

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

# server_running — a model from the registry runs right now, in either shape:
# with a checkpoint loaded or with the small models alone. Scripts that ask
# "is the server up" use this instead of one container name of their own.
server_running() {
    running_model_key >/dev/null
}

# normalize_image <value>
# Turns what a user types into a full image reference. A bare tag (0.20.7,
# latest), a :tag, or a complete reference all work.
