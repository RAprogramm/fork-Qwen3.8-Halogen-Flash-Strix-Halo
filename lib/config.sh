# shellcheck shell=bash

# config.sh — config.env as data: one reader, a strict loader that
# refuses unknown keys, rewrite-with-backup, and the search service's
# machine-level settings.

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
    HALOGEN_INKLING_IMAGE
    HALOGEN_FLINT_IMAGE
    HF_TOKEN
)

# The engine image. HALOGEN_RECOMMENDED_IMAGE is the single source of truth
# for the version this repo ships: setup.sh writes it into a new config.env,
# and refresh.sh offers it to an existing one.

# HFS_CONFIG_FALLBACK — the machine-level copy of config.env. A plugin cache
# copy is throwaway, so setup also writes its settings here, and any script
# whose own folder has no config.env reads this one instead of guessing.
HFS_CONFIG_FALLBACK="$HOME/.config/halogen-flash/config.env"

# HFS_SEARCH_DIR — the search service's own settings and secret, kept at
# machine level beside the config fallback: a plugin update replaces the
# script folder, and the service must survive it. One machine runs one
# search service, as it already shares one container name.

# HFS_SEARCH_DIR — the search service's own settings and secret, kept at
# machine level beside the config fallback: a plugin update replaces the
# script folder, and the service must survive it. One machine runs one
# search service, as it already shares one container name.
HFS_SEARCH_DIR="$HOME/.config/halogen-flash/search"

HFS_SEARCH_SECRET="$HOME/.config/halogen-flash/.search-secret"

# server_setting <KEY> [default] — one value from config.env, read as data
# (never executed). The environment wins over the config file:
#   PORT=9999 ./bin/run.sh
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

# HFS_SEARCH_CONTAINER — the local search service (SearXNG) behind Halogen
# Flash's web search. It shares the running model's network, so nothing is
# published to the machine.
HFS_SEARCH_CONTAINER="halogen-search"

# publish_args <out-array-name> — the port publish arguments. The engine
# answers on 8731 inside the container, and BIND_HOST picks the interface the
# host port binds to: 0.0.0.0 is every interface, any other address is that
# one alone.

# HFS_SEARCH_MIN_VERSION — the first Halogen Flash release that answers
# searches at all (its release notes call it "opt-in web search"). Older
# releases don't know the feature, so search.sh stays quiet about it there.
HFS_SEARCH_MIN_VERSION="0.21.0"

# search_configured — config.env already points the server at the service.
# This, not a live container, is what tells a restart to bring the service
# back: search_down removes the container on the way down, so after a stop
# there is never a container to find.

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
    "$HFS_ROOT/bin/search.sh" start || echo "Web search did not start; run ./bin/search.sh status to see why."
}

# detached_alive <pid> — a start this script left behind still runs. A process
# that has exited but was never reaped answers a plain kill -0 as a zombie, so
# the state is read too: a dead start has to look dead, or a caller waits
# minutes for a model that is never coming.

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
            echo "Error: unknown setting on line $lineno: $key. Remove it, or run ./bin/setup.sh." >&2
            return 1
        fi
        # A key already set in the environment wins over the config file:
        #   HALOGEN_REASONING_EFFORT=low ./bin/run.sh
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
