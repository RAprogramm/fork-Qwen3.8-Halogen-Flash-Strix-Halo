#!/usr/bin/env bash
# run.sh — Start a registry model via halogen-flash-server using config.env.
# Runs in the foreground. Use stop.sh from another terminal to stop it.
#
# Usage: ./bin/run.sh [model] [--log] [--lowvram]
#   model      a model from the registry in lib/common.sh; the first one
#              (Qwen3.8-Flash-Next) runs when no model is named
#   --log      also save everything the engine prints to a run-<timestamp>.log
#   --lowvram  use the 8-bit KV cache for this start, whatever model is configured
#
# A bare start while the main model already runs shows its status instead.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"
# This folder's settings first, the machine-level copy after: a plugin update
# replaces the folder it was installed in, and the settings setup wrote there
# live on in the machine copy. Every other script reads them the same way.
CONFIG_FILE="$SCRIPT_DIR/../config.env"
if [[ ! -f "$CONFIG_FILE" ]]; then
    CONFIG_FILE="$HFS_CONFIG_FALLBACK"
fi

# ── Arguments ────────────────────────────────────────────────────────────────
# A bare start uses the last used installed model (or the running one).
# If no model was selected before, show the model table and exit.
# --log duplicates everything the engine prints into logs/. Off by default.
# --lowvram forces the 8-bit KV cache for this start (main qwen model).
MODEL_KEY=""
EXPLICIT_MODEL=false
LOG=false
LOWVRAM=false
for arg in "$@"; do
    case "$arg" in
        --log) LOG=true ;;
        --lowvram) LOWVRAM=true ;;
        *)
            if is_model_key "$arg"; then
                MODEL_KEY="$arg"
                EXPLICIT_MODEL=true
            else
                echo "Error: unknown argument: $arg (usage: ./bin/run.sh [model] [--log] [--lowvram])" >&2
                exit 1
            fi
            ;;
    esac
done

if [[ -z "$MODEL_KEY" ]]; then
    MODEL_KEY="$(preferred_start_model 2>/dev/null || true)"
    if [[ -t 0 && -t 1 ]]; then
        echo "Select what to start:"
        echo ""
        print_models_table all
        echo ""
        echo "NPU sidecars only: ./bin/npu.sh serve"
        echo ""
        if [[ -n "$MODEL_KEY" ]]; then
            read -r -p "Model key [${MODEL_KEY}]: " picked || true
        else
            read -r -p "Model key: " picked || true
        fi
        picked="${picked//[[:space:]]/}"
        if [[ -n "$picked" ]]; then
            MODEL_KEY="$picked"
        fi
    fi
    if [[ -z "$MODEL_KEY" ]]; then
        echo "No model selected yet. Pick an installed model:"
        echo ""
        print_models_table all
        echo ""
        echo "Start with: ./bin/run.sh <model>"
        echo "Or switch with: ./bin/use.sh <model>"
        exit 1
    fi
    if ! is_model_key "$MODEL_KEY"; then
        echo "Error: unknown model: $MODEL_KEY" >&2
        echo "Known models: ${MODEL_KEYS[*]}" >&2
        exit 1
    fi
fi

if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Error: config.env not found. Run ./bin/setup.sh first." >&2
    exit 1
fi

require_not_root
load_config "$CONFIG_FILE"
MODELS_DIR="${MODELS_DIR:-$(model_dir qwen)}"
# The weights folder is mounted into the container by name, so podman needs it
# spelled in full; a relative one fails inside the engine, far from here.
if [[ "$MODELS_DIR" != /* ]]; then
    echo "Error: MODELS_DIR must be an absolute path, got '$MODELS_DIR' in config.env." >&2
    exit 1
fi

# Validate required vars
for var in BIND_HOST PORT HALOGEN_IMAGE; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: $var not set in config.env. Re-run ./bin/setup.sh." >&2
        exit 1
    fi
done

# Numeric vars — a hand-edited config must not pass garbage to the engine
for var in PORT HALOGEN_KV_SLOTS HALOGEN_KV_POOL_POSITIONS HALOGEN_CTX HALOGEN_KV8; do
    val="${!var:-}"
    if [[ -n "$val" && ! "$val" =~ ^[0-9]+$ ]]; then
        echo "Error: $var must be a number, got '$val' in config.env." >&2
        exit 1
    fi
done

if ! valid_ipv4_address "$BIND_HOST"; then
    echo "Error: BIND_HOST must be an IPv4 address — 0.0.0.0 for every interface, 127.0.0.1 for this machine only, got '${BIND_HOST}' in config.env." >&2
    exit 1
fi

# The published address must belong to this machine now, or the port cannot
# be bound. An interface that comes up later (a VPN, Tailscale) is worth
# starting anyway, so this only warns and names what is here.
if [[ "$BIND_HOST" != "0.0.0.0" && "$BIND_HOST" != "127.0.0.1" ]]; then
    HOST_ADDRESSES="$(hostname -I 2>/dev/null || true)"
    if [[ -n "$HOST_ADDRESSES" ]] && ! tr ' ' '\n' <<<"$HOST_ADDRESSES" | grep -qx "$BIND_HOST"; then
        warn "$BIND_HOST is not an address on this machine, so the port can't be published on it."
        warn "Addresses here: ${HOST_ADDRESSES// /  }"
        warn "Fix BIND_HOST in config.env, or bring that interface up before ./bin/run.sh."
    fi
fi

PUBLISH=()
publish_args PUBLISH

# Value ranges — same rules setup.sh enforces, for a hand-edited config
# Value ranges — same rules setup.sh enforces, for a hand-edited config
if [[ -n "${PORT:-}" ]] && (( 10#$PORT < 1024 || 10#$PORT > 65535 )); then
    echo "Error: PORT must be between 1024 and 65535 (root ports 1-1023 are never used), got '$PORT' in config.env." >&2
    exit 1
fi
if [[ -n "${HALOGEN_KV_SLOTS:-}" ]] && (( 10#$HALOGEN_KV_SLOTS < 1 || 10#$HALOGEN_KV_SLOTS > 64 )); then
    echo "Error: HALOGEN_KV_SLOTS must be between 1 and 64, got '$HALOGEN_KV_SLOTS' in config.env." >&2
    exit 1
fi
if [[ -n "${HALOGEN_KV_SLOTS:-}" ]] && (( 10#$HALOGEN_KV_SLOTS > 8 )); then
    warn "More than 8 slots: past 8 total throughput stops growing — each stream gets slower."
fi
if [[ -n "${HALOGEN_KV_POOL_POSITIONS:-}" ]] && (( 10#$HALOGEN_KV_POOL_POSITIONS < 1 )); then
    echo "Error: HALOGEN_KV_POOL_POSITIONS must be at least 1, got '$HALOGEN_KV_POOL_POSITIONS' in config.env." >&2
    exit 1
fi

# ── Registry models other than the main one ──────────────────────────────────
# Each starts from its own registry entry: image, context, and folder. The
# config.env tuning (slots, KV, vision, key) belongs to the main model, so
# these start with the engine's own defaults plus what the entry names.
if [[ "$MODEL_KEY" != "${MODEL_KEYS[0]}" ]]; then
    declare -n m_label="MODEL_LABEL_$MODEL_KEY"
    declare -n m_container="MODEL_CONTAINER_$MODEL_KEY"
    declare -n m_image="MODEL_IMAGE_$MODEL_KEY"
    declare -n m_ctx="MODEL_CTX_$MODEL_KEY"
    declare -n m_serve="MODEL_SERVE_$MODEL_KEY"
    declare -n m_mount_rw="MODEL_MOUNT_RW_$MODEL_KEY"
    declare -n m_create_dir="MODEL_CREATE_DIR_$MODEL_KEY"
    m_dir="$(model_dir "$MODEL_KEY")"
    m_image_override_var="HALOGEN_${MODEL_KEY^^}_IMAGE"
    m_image="${!m_image_override_var:-${m_image:-$HALOGEN_IMAGE}}"
    if [[ ! -d "$m_dir" ]]; then
        if [[ "${m_create_dir:-0}" == "1" ]]; then
            mkdir -p "$m_dir"
        else
            echo "Error: $m_label weights are not in $m_dir. Install them first." >&2
            exit 1
        fi
    fi
    check_start_preflight "$MODEL_KEY"
    # Every model answers on the same port, so whatever runs must leave first.
    for running_key in "${MODEL_KEYS[@]}"; do
        declare -n r_container="MODEL_CONTAINER_$running_key"
        if podman_container_running "$r_container"; then
            echo "Stopping the running model: $m_label needs the same port."
            stop_model "$r_container"
        fi
        unset -n r_container
    done
    podman rm -f "$m_container" 2>/dev/null || true
    if ! podman image exists "$m_image" 2>/dev/null; then
        info "Image not found. Pulling $m_image ..."
        podman pull "$m_image"
    fi
    if [[ -n "$m_ctx" ]]; then
        echo "Starting $m_label: context $m_ctx, weights $m_dir."
    else
        echo "Starting $m_label: weights $m_dir."
    fi
    m_extra=()
    if [[ -n "${HALOGEN_API_KEY:-}" ]]; then
        m_extra+=(-e "HALOGEN_API_KEY=$HALOGEN_API_KEY")
    fi
    extra_env_args "${HALOGEN_EXTRA_ENV:-}" m_extra
    m_gpu=()
    gpu_container_args m_gpu
    m_cmd=(podman run --rm --name "$m_container"
      "${PUBLISH[@]}"
      "${m_gpu[@]}")
    if [[ -n "$m_ctx" ]]; then
        m_cmd+=(-e "HALOGEN_CTX=$m_ctx")
    fi
    if [[ -n "${m_serve:-}" ]]; then
        m_cmd+=(-e "HALOGEN_SERVE_MODEL=$m_serve")
    fi
    m_cmd+=("${m_extra[@]}")
    m_mount="$m_dir:/models"
    if [[ "${m_mount_rw:-0}" != "1" ]]; then
        m_mount="$m_mount:ro"
    fi
    m_cmd+=(-v "$m_mount" "$m_image")
    set_last_used_model "$MODEL_KEY" || true
    exec "${m_cmd[@]}"
fi

# Container name for the main model (loaded from registry.sh)
declare -n _hfs_main_container="MODEL_CONTAINER_qwen"
CONTAINER_NAME="$_hfs_main_container"
unset -n _hfs_main_container

# take_port_from_running_server — a start of the main model needs the port,
# and the server holding it answers in one of two shapes: with a checkpoint
# (the status is the answer, ./bin/stop.sh is the way) or with the NPU's small
# models alone (the empty slot gets filled, so that server steps aside and
# gives up the port — it was started with --rm, so stopping frees the name).
take_port_from_running_server() {
    podman_container_running "$CONTAINER_NAME" || return 0
    if server_without_checkpoint "$CONTAINER_NAME"; then
        echo "Stopping $(model_stop_name "$CONTAINER_NAME" "$MODEL_LABEL_qwen") — the model needs its port."
        stop_model "$CONTAINER_NAME" >/dev/null
    else
        exec "$SCRIPT_DIR/status.sh"
    fi
}

# A bare start while a model already runs is a question, not a restart.
# Show status instead of starting anything. Only a truly bare invocation.
if [[ "$EXPLICIT_MODEL" == "false" && "$LOG" == "false" && "$LOWVRAM" == "false" ]]; then
    running_key="$(running_model_key 2>/dev/null || true)"
    if [[ -n "$running_key" ]]; then
        declare -n _rc="MODEL_CONTAINER_$running_key"
        _running_name="$_rc"
        unset -n _rc
        if [[ "$running_key" == "$MODEL_KEY" ]] && server_without_checkpoint "$_running_name"; then
            declare -n _hfs_label="MODEL_LABEL_$running_key"
            echo "Stopping $(model_stop_name "$_running_name" "$_hfs_label") — the model needs its port."
            unset -n _hfs_label
            stop_model "$_running_name" >/dev/null
        else
            exec "$SCRIPT_DIR/status.sh"
        fi
    fi
fi

if [[ ! -d "$MODELS_DIR" ]]; then
    echo "Error: weights directory not found: $MODELS_DIR" >&2
    echo "Re-run ./bin/setup.sh to create it." >&2
    exit 1
fi

# ── Weights pre-flight ───────────────────────────────────────────────────────
# The container's HALOGEN_DOWNLOAD only fires when the checkpoint is ABSENT —
# a truncated or corrupt file on disk is never re-fetched by the engine, and a
# missing vision sidecar is never fetched at all. This check covers both:
# missing files (offer the download the container would have done anyway) and
# present-but-wrong files (which only this check repairs). It never blocks:
# declining leaves the container to do exactly what it did before.
VISION_FLAG=0
if [[ "${HALOGEN_VISION_TOWER:-}" == "1" ]]; then
    VISION_FLAG=1
fi
# Which quant this start runs. Unset HALOGEN_CHECKPOINT means v2, the
# engine's own default; the pre-flight checks and any download follow that
# choice so a v2 start is never measured against w4b's files.
CK_BASE="$(selected_checkpoint)"
DOWNLOAD_GIB="$(quant_download_gib "$CK_BASE")"

# The 8-bit KV cache runs when config.env asks for it, when the model is the
# low VRAM quant (ht43 always pairs with it), or when --lowvram forces it for
# this start. Otherwise the engine's 16-bit cache stays.
KV8_ON=false
if [[ "${HALOGEN_KV8:-}" == "1" || "$CK_BASE" == "$HF_HT43_CHECKPOINT_FILE" ]]; then
    KV8_ON=true
fi
if [[ "$LOWVRAM" == "true" ]]; then
    KV8_ON=true
fi
WEIGHTS_RC=0
WEIGHTS_STATUS="$(weights_check "$MODELS_DIR" "$VISION_FLAG" auto "$CK_BASE" 2>/dev/null)" || WEIGHTS_RC=$?
if (( WEIGHTS_RC != 0 )); then
    warn "Some weights missing in $MODELS_DIR:"
    print_weights_status "$WEIGHTS_STATUS"
    echo ""
    echo "  A download resumes from what is already on disk. The engine's own"
    echo "  HALOGEN_DOWNLOAD fetches a MISSING checkpoint on start, but it"
    echo "  never repairs a file that is present and the wrong size."
    echo ""
    # Quote what this download actually fetches: files already on disk at the
    # right size (the shared lookup table, the vision sidecar) are not in it.
    DOWNLOAD_GIB="$(download_gib_estimate "$MODELS_DIR" "$VISION_FLAG" "$CK_BASE")"
    if [[ ! -t 0 ]]; then
        # No terminal (a detached or scripted start): never answer the
        # download prompt on the user's behalf — a gigabyte-sized download
        # must stay a deliberate choice. The engine's own HALOGEN_DOWNLOAD
        # still fetches a missing checkpoint on start.
        warn "Not a terminal: skipping the download offer. A missing checkpoint"
        warn "is fetched by the engine on start; a corrupt one needs ./bin/setup.sh."
    elif ask_yes_no "  Download / repair the missing weights now (~${DOWNLOAD_GIB} GiB)?" y; then
        if have podman && ! podman image exists "$HALOGEN_IMAGE" 2>/dev/null; then
            info "Pulling the image first (its own 'hf' does the download)..."
            podman pull "$HALOGEN_IMAGE" || warn "Image pull failed."
        fi
        if hf_download_models "$MODELS_DIR" "$HALOGEN_IMAGE" "$VISION_FLAG" "$CK_BASE"; then
            WEIGHTS_RC=0
            WEIGHTS_STATUS="$(weights_check "$MODELS_DIR" "$VISION_FLAG" auto "$CK_BASE" 2>/dev/null)" || WEIGHTS_RC=$?
            if (( WEIGHTS_RC == 0 )); then
                ok "Weights ready."
            else
                DOWNLOAD_GIB="$(download_gib_estimate "$MODELS_DIR" "$VISION_FLAG" "$CK_BASE")"
                warn "The download finished but the check still reports a problem."
                warn "The engine may fail; re-run ./bin/run.sh to resume, or ./bin/refresh.sh."
            fi
        else
            warn "The download did not finish — continuing; the engine may fail."
        fi
    else
        warn "Continuing without downloading. The engine fetches a missing"
        warn "checkpoint itself (HALOGEN_DOWNLOAD); a corrupt one will fail."
    fi
    echo ""
fi

# One server answers in two shapes. With a checkpoint loaded, a bare start is
# a question rather than a restart: the status is the useful answer, and
# ./bin/stop.sh is what takes it down. With only the NPU's models in it, this start
# is the answer — the empty slot gets filled, so that server steps aside and
# gives up the port. It was started with --rm, so stopping it frees the name.
take_port_from_running_server

# The container name must be free: podman refuses a --rm run whose name is
# already taken, stopped or running.
if podman_container_exists "$CONTAINER_NAME"; then
    echo "Error: a container named '$CONTAINER_NAME' already exists (it may be stopped)." >&2
    echo "Run ./bin/stop.sh first, then ./bin/run.sh again." >&2
    exit 1
fi

# Build the image args
CMD=(podman run --rm --name "$CONTAINER_NAME")
gpu_container_args CMD
CMD+=("${PUBLISH[@]}")
CMD+=(-e "HALOGEN_DOWNLOAD=$HF_REPO_ID")
CMD+=(-v "$MODELS_DIR:/models")

# Engine configuration from config.env (unset keys use the image's defaults)
CMD+=(-e "HALOGEN_KV_SLOTS=${HALOGEN_KV_SLOTS:-4}")
if [[ "$KV8_ON" == "true" ]]; then
    CMD+=(-e "HALOGEN_KV8=1")
fi
if [[ -n "${HALOGEN_KV_POOL_POSITIONS:-}" ]]; then
    CMD+=(-e "HALOGEN_KV_POOL_POSITIONS=$HALOGEN_KV_POOL_POSITIONS")
fi
if [[ -n "${HALOGEN_CTX:-}" ]]; then
    CMD+=(-e "HALOGEN_CTX=$HALOGEN_CTX")
fi
if [[ -n "${HALOGEN_MODEL_ID:-}" ]]; then
    CMD+=(-e "HALOGEN_MODEL_ID=$HALOGEN_MODEL_ID")
fi

# Which checkpoint the engine loads, as a path inside the container's
# /models volume. Unset passes nothing, and the engine picks its own
# default (v2 on a fresh volume, or the w4b it finds on an older one).
if [[ -n "${HALOGEN_CHECKPOINT:-}" ]]; then
    CMD+=(-e "HALOGEN_CHECKPOINT=$HALOGEN_CHECKPOINT")
fi

# API key. Passed only when non-empty: the engine refuses to start on
# HALOGEN_API_KEY set to an empty value, so a key that failed to expand
# cannot leave the port open. Forwarding an empty one from a hand-edited
# config would take the server down, so it is dropped here instead.
if [[ -n "${HALOGEN_API_KEY:-}" ]]; then
    CMD+=(-e "HALOGEN_API_KEY=$HALOGEN_API_KEY")
fi

# Vision: off unless the tower flag is set
if [[ "${HALOGEN_VISION_TOWER:-}" == "1" ]]; then
    CMD+=(-e "HALOGEN_VISION_TOWER=1")
fi

# Reasoning effort for requests that send none (requests that name their
# own effort win). Unset = the engine's default, the chat template's xhigh.
if [[ -n "${HALOGEN_REASONING_EFFORT:-}" ]]; then
    CMD+=(-e "HALOGEN_REASONING_EFFORT=$HALOGEN_REASONING_EFFORT")
fi

# Optional HF token: the engine's own HALOGEN_DOWNLOAD uses it for higher
# rate limits. Read from the environment or config.env; never written by
# setup.
if [[ -n "${HF_TOKEN:-}" ]]; then
    CMD+=(-e "HF_TOKEN=$HF_TOKEN")
fi

# Free-form extras: space-separated KEY=value pairs, one -e each, validated
# in one place (lib/common.sh).
extra_env_args "${HALOGEN_EXTRA_ENV:-}" CMD

# The two cannot be combined: the server refuses to start and names both.
if [[ "$KV8_ON" == "true" && "${HALOGEN_EXTRA_ENV:-}" == *HALOGEN_COMPOSABLE_CONTEXT=1* ]]; then
    warn "The 8-bit KV cache and HALOGEN_COMPOSABLE_CONTEXT=1 cannot be combined. Halogen Flash will refuse to start."
fi

# The NPU sidecar: the small models that run beside the big one on the same
# port, named in config.env. The driver publishes them only with the IOMMU on,
# and a server that is told to serve them without the device refuses to start
# at all — so without the device the sidecar is dropped here with a line that
# says why, and the big model starts as it always did.
NPU_MODELS="${HALOGEN_NPU_MODELS:-}"
NPU_DEVICE="$(npu_device)"
if [[ -n "$NPU_MODELS" ]]; then
    if [[ -n "$NPU_DEVICE" ]]; then
        NPU_HOST_DIR="$(npu_dir)"
        if [[ -d "$NPU_HOST_DIR" && "$NPU_HOST_DIR" != "$MODELS_DIR/npu" ]]; then
            CMD+=(-v "$NPU_HOST_DIR:/models/npu:ro")
        fi
        CMD+=(--device "$NPU_DEVICE")
        CMD+=(-e "HALOGEN_NPU_MODELS=$NPU_MODELS")
        if [[ -n "${HALOGEN_NPU_HOST_FLOOR_GIB:-}" ]]; then
            CMD+=(-e "HALOGEN_NPU_HOST_FLOOR_GIB=$HALOGEN_NPU_HOST_FLOOR_GIB")
        fi
    else
        warn "config.env names NPU models, but ${HALOGEN_NPU_DEVICE:-/dev/accel/accel0} is not there: starting without them."
        warn "The NPU driver needs the IOMMU on. ./bin/npu.sh host-check names the fix."
    fi
fi

CMD+=("$HALOGEN_IMAGE")

# Pull the image if it is not here yet
if ! podman image exists "$HALOGEN_IMAGE" 2>/dev/null; then
    info "Image not found. Pulling $HALOGEN_IMAGE ..."
    podman pull "$HALOGEN_IMAGE"
fi

# Host shown in the connection info. A specific address is the address a
# client types, so it stands on its own; 0.0.0.0 is not one, so the
# machine's own first address is shown instead.
DISPLAY_HOST="$BIND_HOST"
if [[ "$BIND_HOST" == "0.0.0.0" ]]; then
    DISPLAY_HOST="$(hostname -I 2>/dev/null | awk '{print $1}')"
    if [[ -z "$DISPLAY_HOST" ]]; then
        DISPLAY_HOST="$BIND_HOST"
    fi
fi

# Print connection info
echo ""
echo "============================================"
echo " ${MODEL_LABEL_qwen} Server ($CONTAINER_NAME)"
echo "============================================"
echo ""
echo "  Image:      $(image_display "$HALOGEN_IMAGE")"
echo "  Weights:    $MODELS_DIR"
echo "  Checkpoint: $CK_BASE"
echo "  Slots:      ${HALOGEN_KV_SLOTS:-4 (default)}"
echo "  Vision:     $([[ "${HALOGEN_VISION_TOWER:-}" == "1" ]] && echo on || echo off)"
if [[ "$KV8_ON" == "true" ]]; then
echo "  KV cache:   8-bit"
else
echo "  KV cache:   16-bit"
fi
if [[ -n "$NPU_MODELS" ]]; then
    if [[ -n "$NPU_DEVICE" ]]; then
echo "  NPU side:   $NPU_MODELS"
    else
echo "  NPU side:   named in config.env, skipped — no device"
    fi
fi
echo ""
echo "  Endpoint:  http://$DISPLAY_HOST:$PORT/v1/chat/completions"
echo "  Health:    http://$DISPLAY_HOST:$PORT/health"
if [[ -n "${HALOGEN_API_KEY:-}" ]]; then
    masked="$(printf '%s' "$HALOGEN_API_KEY" | sed 's/./*/g' | cut -c1-20)…${HALOGEN_API_KEY: -4}"
    echo "  API key:   $masked"
    echo "  Clients send it as   Authorization: Bearer <key>"
    echo "                   or  x-api-key: <key>"
elif [[ "$BIND_HOST" != "127.0.0.1" ]]; then
    echo ""
    echo "  NOTE: UNAUTHENTICATED. Anyone who can reach $DISPLAY_HOST can use this server."
    echo "  ./bin/refresh.sh offers to add an API key."
fi
echo ""
echo "  Stop:      Ctrl + C"
echo "             OR run ./bin/stop.sh from another terminal"
echo ""
if (( WEIGHTS_RC != 0 )); then
echo "  The weights are not complete: this start downloads them (~${DOWNLOAD_GIB} GiB,"
echo "  resumes if interrupted) and then loads them for minutes."
fi
echo ""
echo "============================================"
echo ""

# The search service borrows the model's network namespace. If the model exits
# or run.sh is interrupted, leave no stale search container behind: a leftover
# search keeps pasta/netns alive and can block the next start on the same port.
# shellcheck disable=SC2329
cleanup() {
    search_down >/dev/null 2>&1 || true
}
trap cleanup EXIT

# A bare start runs podman in the foreground, not with exec: the container must
# stay stoppable by stop.sh. Forward SIGTERM/SIGINT to it so stopping run.sh
# stops the model instead of leaving an orphaned container behind.
if [[ -z "${PODMAN_CHILD_PID:-}" ]]; then
    # shellcheck disable=SC2329
    forward_to_container() {
        local sig="$1"
        if [[ -n "${PODMAN_CHILD_PID:-}" ]] && kill -0 "$PODMAN_CHILD_PID" 2>/dev/null; then
            kill -"$sig" "$PODMAN_CHILD_PID" 2>/dev/null || true
        fi
    }
    # shellcheck disable=SC2329
    term_handler() { forward_to_container TERM; }
    # shellcheck disable=SC2329
    int_handler()  { forward_to_container INT; }
    trap term_handler TERM
    trap int_handler INT
fi

check_start_preflight "$MODEL_KEY"
set_last_used_model "$MODEL_KEY" || true

# The search service borrows the model's network namespace, so it can only start
# once this container is up — and it has to be up before the model finishes
# loading, because the server asks for it once. It waits in the background while
# the engine reads the weights.
search_up_beside "$CONTAINER_NAME" &

# Run in foreground. With --log, everything the engine prints is also kept in
# a file — the whole story for anyone debugging a bad start.
if [[ "$LOG" == "true" ]]; then
    LOG_FILE="$(new_start_log run)"
    info "Also writing output to: $LOG_FILE"
    status=0
    "${CMD[@]}" 2>&1 | tee "$LOG_FILE" &
    PODMAN_CHILD_PID=$!
    wait "$PODMAN_CHILD_PID" || status=$?
    echo ""
    info "Log saved: $LOG_FILE"
    exit "$status"
fi

status=0
"${CMD[@]}" &
PODMAN_CHILD_PID=$!
wait "$PODMAN_CHILD_PID" || status=$?
exit "$status"
