# shellcheck shell=bash
# shellcheck disable=SC2034  # read by the scripts that source this part

# output.sh — what the scripts say and ask: colors, the four
# message levels, and the prompts that tolerate a closed stdin.

info()  { echo -e "\033[1;34m[INFO]\033[0m  $*"; }

ok()    { echo -e "\033[1;32m[ OK ]\033[0m  $*"; }

warn()  { echo -e "\033[1;33m[WARN]\033[0m  $*"; }

err()   { echo -e "\033[1;31m[ERR ]\033[0m  $*" >&2; exit 1; }

have() { command -v "$1" &>/dev/null; }

# require_podman — stop with one line when podman is missing. Every script
# that talks to containers asks the same way.

# require_podman — stop with one line when podman is missing. Every script
# that talks to containers asks the same way.
require_podman() {
    have podman || err "podman is needed. Run ./bin/setup.sh to install it."
}

# setup_running — an interactive setup.sh is working right now. Reports look
# at this instead of each keeping its own pgrep.

# setup_running — an interactive setup.sh is working right now. Reports look
# at this instead of each keeping its own pgrep.
setup_running() {
    pgrep -f "$HFS_ROOT/bin/setup.sh" >/dev/null 2>&1
}

# legacy_quant_files — the deprecated w4b era's files: the checkpoint, its
# quality sidecar, and the speed overlay only w4b reads. Everything a volume
# leaving w4b has no further use for.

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

# Regular user only — podman runs rootless, and the models directory and
# config.env must be owned by the user who runs the server.
require_not_root() {
    if [[ "$(id -u)" -eq 0 ]]; then
        err "Don't run this as root (sudo). Run as your normal user."
    fi
}

# True if path exists, is a regular file, and is not empty.

# True if path exists, is a regular file, and is not empty.
file_usable() {
    [[ -f "$1" && -s "$1" ]]
}

# All prompts tolerate EOF (Ctrl-D): read fails, the default is used instead
# of the script dying with a cryptic set -e failure.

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
