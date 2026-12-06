# shellcheck shell=bash

# weights.sh — the Hugging Face weights: which quant this deployment
# runs, what each file must weigh on disk, and every way of
# fetching or verifying them.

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
# ht43 is the smaller quant (~102 GiB together) that ./bin/setup.sh --lowvram
# selects. It reads the same lookup table as v2 and holds about 8 GiB less
# in memory. Added in engine 0.16.

# ht43 is the smaller quant (~102 GiB together) that ./bin/setup.sh --lowvram
# selects. It reads the same lookup table as v2 and holds about 8 GiB less
# in memory. Added in engine 0.16.
HF_HT43_CHECKPOINT_FILE="qwen38-flash-next-ht43.hgn"

HF_NGRAM_FILE="qwen38-flash-next-ngram.hgn"
# w4b is the 0.14 quant: the checkpoint plus its quality sidecar. Deprecated
# upstream since 0.16.2 and outside its release testing, though it still
# loads in current Halogen Flash releases. refresh.sh offers to replace it with v2 on a volume that
# still holds it.

# w4b is the 0.14 quant: the checkpoint plus its quality sidecar. Deprecated
# upstream since 0.16.2 and outside its release testing, though it still
# loads in current Halogen Flash releases. refresh.sh offers to replace it with v2 on a volume that
# still holds it.
HF_LEGACY_CHECKPOINT_FILE="qwen38-flash-next-w4b.hgn"

HF_LEGACY_OVERLAY_FILE="qwen38-flash-next-w4b.overlay.hgn"
# The vision sidecar is shared by both quants.

# The vision sidecar is shared by both quants.
HF_VISION_FILE="qwen38-flash-next-vision.hgn"
# Never needed by this repo: the speed overlay is read only by
# HALOGEN_CK_OVERLAY, and the MTP head only a GGUF trunk reads — the .hgn
# checkpoints carry their own head.

# Never needed by this repo: the speed overlay is read only by
# HALOGEN_CK_OVERLAY, and the MTP head only a GGUF trunk reads — the .hgn
# checkpoints carry their own head.
HF_SPEED_OVERLAY_FILE="qwen38-flash-next-w4b.overlay-speed.hgn"

HF_MTP_FILE="qwen38-flash-next-mtp.hgn"

# The tokenizer is not LFS, so the tree API above does not list it. These
# names are used only by the last-resort curl fetch; the server cannot start
# without the first two.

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

# quant_is_legacy <base-name> — true for the deprecated w4b quant.
quant_is_legacy() {
    [[ "$1" == "$HF_LEGACY_CHECKPOINT_FILE" ]]
}

# quant_files <base-name> — the .hgn files that quant needs, one per line.
# w4b is two files (the checkpoint and its quality sidecar); v2 and ht43 are
# one checkpoint each plus the lookup table they share.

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
