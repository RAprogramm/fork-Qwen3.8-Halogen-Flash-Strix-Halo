#!/usr/bin/env bash
# npu.sh — the small models that run on the Ryzen AI NPU beside the big one.
#
# They answer on the same port as the big model and pick themselves by the
# model name a request carries. The NPU runs one pass at a time, so they queue
# instead of competing for it; what they cost each other is host memory, so the
# heavy ones (speech, images, document parsing) are best named only in the
# profile that needs them, not all at once.
#
# Usage: ./bin/npu.sh [status|list|check|fetch|update|probe|host-check|host-install|autostart]
#   status        what the host offers, what config.env names, what is on disk
#   list          every model the running image can serve, with its size
#   check [ids]   verify the files on disk against the image's own manifest
#   fetch [ids]   download what is missing or wrong, then check it
#   update [ids]  alias for fetch
#   probe         one live call per loaded model, with the time each took
#   host-check    the two gates the host must clear: the IOMMU and the fabric clock
#   host-install  as root: clear both gates (kernel command line, clock unit)
#   serve         run the small models alone: the server answers with no big
#                 checkpoint loaded, and ./bin/run.sh takes the port back later
#   autostart     on | off | status — start the small models at login
#
# With no ids, check and fetch take the list config.env names. Sizes and
# checksums come from the manifest inside the image, so a file the authors
# replace under the same name is still checked against what is current.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

hfs_init_colors
require_podman

MANIFEST_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/halogen-flash/npu-manifest.txt"
MANIFEST_CACHE_IMAGE="${XDG_CACHE_HOME:-$HOME/.cache}/halogen-flash/npu-manifest.image"
UPSTREAM_RAW="https://raw.githubusercontent.com/peonist-ai/halogen-flash-server/main/deploy/host"

# manifest — the image's own list of sidecar models and the files each needs.
# Cached: reading it means starting a throwaway container out of the image.
# The cache is tied to the image ID/digest: changing HALOGEN_IMAGE invalidates
# it so check/fetch/list never use a stale manifest from another image.
manifest() {
    local image cache_image
    image="$(server_setting HALOGEN_IMAGE)"
    [ -n "$image" ] || err "No image in config.env. Run ./bin/setup.sh first."
    cache_image="$(podman image inspect --format '{{.Id}}' "$image" 2>/dev/null || true)"
    if [ -z "$cache_image" ]; then
        err "The image $image is not on this machine. Pull it first: podman pull $image"
    fi
    if [ ! -s "$MANIFEST_CACHE" ] \
        || [ "${HFS_NPU_REFRESH:-0}" = "1" ] \
        || [ "$(cat "$MANIFEST_CACHE_IMAGE" 2>/dev/null || true)" != "$cache_image" ]; then
        # Reading the manifest means starting a throwaway container out of the
        # image. A report command must not pull a multi-gigabyte image to answer,
        # so the image has to be on this machine already.
        mkdir -p "$(dirname "$MANIFEST_CACHE")"
        podman run --rm --pull=never --network none --entrypoint /bin/cat \
            "$image" /opt/halogen/npu/models.txt > "$MANIFEST_CACHE"
        printf '%s' "$cache_image" > "$MANIFEST_CACHE_IMAGE"
    fi
    cat "$MANIFEST_CACHE"
}

# selected_ids [ids] — the ids to work on: the argument, else config.env's list.
selected_ids() {
    if [ -n "${1:-}" ]; then
        printf '%s' "${1%,}"
        return 0
    fi
    npu_models
}

# manifest_py <mode> <ids> <target-dir> — the manifest as data. The program
# reads the cached manifest itself, so the shell never parses it with awk.
manifest_py() {
    manifest > /dev/null
    python3 -I - "$1" "$2" "$3" "$MANIFEST_CACHE" <<'PYEOF'
import hashlib, math, os, sys, urllib.request
from concurrent.futures import ThreadPoolExecutor

mode, ids_arg, target, manifest_path = sys.argv[1:5]
want = [i.strip() for i in ids_arg.split(",") if i.strip()]

models, order = {}, []
for line in open(manifest_path):
    p = line.split()
    if not p or p[0].startswith("#"):
        continue
    if p[0] == "model":
        d = {"repo": "", "rev": "", "task": "", "files": [], "devices": ""}
        for kv in p[2:]:
            for key, name in (("repo=", "repo"), ("revision=", "rev"),
                              ("task=", "task"), ("devices=", "devices")):
                if kv.startswith(key):
                    d[name] = kv[len(key):]
        models[p[1]] = d
        order.append(p[1])
    elif p[0] == "file" and len(p) >= 5 and p[1] in models:
        models[p[1]]["files"].append((p[2], int(p[3]), p[4]))

sel = [m for m in order if m in want]
extra = [m for m in want if m not in models]

if mode == "tasks":
    for mid in order:
        if not want or mid in want:
            print(f"{mid} {models[mid]['task'] or '-'}")
    raise SystemExit

if mode not in ("need", "total"):
    # A number is asked for in those two modes, so nothing but the number prints.
    for m in extra:
        print(f"path  {m}  named by folder: the server converts it at its first start, nothing to fetch")

def total(mid):
    return sum(f[1] for f in models[mid]["files"])

def gib(n):
    return f"{n / 2**30:.1f} GiB"

if mode == "list":
    for mid in order:
        d = models[mid]
        shared = f" (runs on {d['devices']}'s programs)" if d["devices"] else ""
        print(f"{mid:26s} {d['task']:11s} {gib(total(mid)):>8s}{shared}")
    raise SystemExit

if mode == "total":
    print(gib(sum(total(m) for m in sel)))
    raise SystemExit

if mode == "need":
    # Whole GiB the named models pin in host memory: the manifest's own sizes
    # for the ids the image lists, plus the real size of any folder config.env
    # names by path. Rounded up, because a start either fits or it does not.
    pinned = sum(total(m) for m in sel)
    for m in extra:
        root = m if os.path.isabs(m) else os.path.join(target or "", m)
        for dirpath, _, names in os.walk(root):
            for name in names:
                try:
                    pinned += os.path.getsize(os.path.join(dirpath, name))
                except OSError:
                    pass
    print(math.ceil(pinned / 2**30))
    raise SystemExit

bad = []
todo = []
for mid in sel:
    d = models[mid]
    missing = wrong = good = 0
    for path, size, sha in d["files"]:
        dest = os.path.join(target, mid, path)
        if not os.path.exists(dest):
            missing += 1
            todo.append((mid, d["repo"], d["rev"], path, size, sha))
        elif os.path.getsize(dest) != size:
            wrong += 1
            todo.append((mid, d["repo"], d["rev"], path, size, sha))
        else:
            good += 1
    # Even a same-size file can be corrupt: verify the checksum in check mode
    # so a silently damaged file is not reported as complete.
    if mode == "check":
        for path, size, sha in d["files"]:
            dest = os.path.join(target, mid, path)
            if os.path.exists(dest):
                h = hashlib.sha256()
                with open(dest, "rb") as f:
                    for chunk in iter(lambda: f.read(1 << 20), b""):
                        h.update(chunk)
                if h.hexdigest() != sha:
                    wrong += 1
                    todo.append((mid, d["repo"], d["rev"], path, size, sha))
                    print(f"  wrong checksum {mid}/{path}")
    state = "complete" if not (missing or wrong) else f"{missing} missing, {wrong} wrong"
    print(f"{mid:26s} {state:22s} {good}/{len(d['files'])} files · {gib(total(mid))}")
    if missing or wrong:
        bad.append(mid)

if mode == "check":
    if bad:
        print(f"\nNot on disk as the image demands: {', '.join(bad)}. Run: ./bin/npu.sh fetch")
        raise SystemExit(1)
    print("\nEvery named model is here at the size and checksum the image expects.")
    raise SystemExit

if not todo:
    raise SystemExit
print(f"\nFetching {len(todo)} file(s) into {target} ...")
done = [0]
lock_ok = True

def grab(item):
    global lock_ok
    mid, repo, rev, path, size, sha = item
    dest = os.path.join(target, mid, path)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    part = dest + ".part"
    url = f"https://huggingface.co/{repo}/resolve/{rev}/{path}"
    have = os.path.getsize(part) if os.path.exists(part) else 0
    req = urllib.request.Request(url)
    if have:
        req.add_header("Range", f"bytes={have}-")
    try:
        with urllib.request.urlopen(req, timeout=120) as r, open(part, "ab" if r.status == 206 else "wb") as out:
            if r.status != 206:
                have = 0
            while chunk := r.read(1 << 20):
                out.write(chunk)
                have += len(chunk)
    except Exception as e:
        print(f"  failed {mid}/{path}: {e}")
        lock_ok = False
        return
    if os.path.getsize(part) != size:
        print(f"  wrong size {mid}/{path}: {os.path.getsize(part)} of {size}")
        lock_ok = False
        return
    h = hashlib.sha256()
    with open(part, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    if h.hexdigest() != sha:
        print(f"  wrong checksum {mid}/{path}")
        os.remove(part)
        lock_ok = False
        return
    os.replace(part, dest)
    done[0] += 1
    print(f"  {done[0]}/{len(todo)} {mid}/{path}")

with ThreadPoolExecutor(max_workers=4) as pool:
    list(pool.map(grab, todo))
raise SystemExit(0 if lock_ok else 1)
PYEOF
}

cmd_list() {
    echo "Sidecar models the running image can serve:"
    manifest_py list "" "" | sed 's/^/  /'
}

cmd_check() {
    local ids
    ids="$(selected_ids "${1:-}")"
    [ -n "$ids" ] || err "Nothing named: put HALOGEN_NPU_MODELS in config.env or pass the ids."
    echo "Files under $(npu_dir):"
    manifest_py check "$ids" "$(npu_dir)" | sed 's/^/  /'
}

cmd_fetch() {
    local ids
    ids="$(selected_ids "${1:-}")"
    [ -n "$ids" ] || err "Nothing named: put HALOGEN_NPU_MODELS in config.env or pass the ids."
    manifest_py fetch "$ids" "$(npu_dir)"
    echo ""
    cmd_check "${1:-}"
}

# cmd_probe — one real call per model the server says it holds, so the timing
# is the machine's own and not a document's.
cmd_probe() {
    local port key sides
    port="$(server_setting PORT)"
    key="$(server_setting HALOGEN_API_KEY)"
    [ -n "$port" ] || err "No config.env here. Run ./bin/setup.sh first."
    server_answers "$port" "$key" \
        || err "The server answers nothing on port $port. Start it first: ./bin/run.sh"
    # The same rule every other report uses: what the server holds beside the
    # big model is what runs on the NPU, whatever /health calls the main one.
    sides="$(served_sidecars_line)"
    [ -n "$sides" ] || {
        echo "The server holds no sidecar model: the NPU is not loaded. ./bin/npu.sh host-check says why."
        return 0
    }
    HFS_PORT="$port" HFS_KEY="${key:-}" HFS_TASKS="$(manifest_py tasks "$sides" "" 2>/dev/null || true)" \
        HFS_SIDES="$sides" python3 -I - <<'PYEOF' || true
import json, os, struct, time, urllib.error, urllib.request

port, key = os.environ["HFS_PORT"], os.environ["HFS_KEY"]
base = f"http://127.0.0.1:{port}"

def call(path, payload=None, raw=None, content_type="application/json"):
    if raw is not None:
        data = raw
    else:
        data = json.dumps(payload).encode()
    req = urllib.request.Request(base + path, data=data,
                                 headers={"Authorization": f"Bearer {key}",
                                          "Content-Type": content_type})
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=180) as r:
            body = r.read()
        return int((time.time() - t) * 1000), body
    except urllib.error.HTTPError as e:
        return int((time.time() - t) * 1000), e.read()

def silent_wav(seconds=1):
    rate, n = 16000, seconds * 16000
    data = struct.pack("<%dh" % n, *([0] * n))
    hdr = b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVEfmt " + struct.pack(
        "<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16) + b"data" + struct.pack("<I", len(data))
    return hdr + data

tasks = {}
for line in os.environ["HFS_TASKS"].splitlines():
    mid, _, task = line.partition(" ")
    if mid:
        tasks[mid] = task

side = [i.strip() for i in os.environ["HFS_SIDES"].split(",") if i.strip()]

wav = silent_wav()
boundary = "halogenprobe"

def audio_body(mid):
    head = (f"--{boundary}\r\nContent-Disposition: form-data; name=model\r\n\r\n{mid}\r\n"
            f"--{boundary}\r\nContent-Disposition: form-data; name=file; filename=t.wav\r\n"
            "Content-Type: audio/wav\r\n\r\n").encode()
    return head + wav + f"\r\n--{boundary}--\r\n".encode()

jobs = []
for mid in side:
    task = tasks.get(mid, "")
    if task == "decision":
        jobs.append((mid, "/v1/systemone", {"model": mid, "state": "The router dropped again.",
                     "questions": {"hw": {"type": "noul", "instructions": "Is this about hardware?"}}}, None, None))
    elif task == "embedding":
        jobs.append((mid, "/v1/embeddings", {"model": mid, "input": ["the fabric clock"]}, None, None))
    elif task == "score":
        jobs.append((mid, "/v1/rerank", {"model": mid, "query": "fabric clock",
                     "documents": ["hold the clock", "the GPU has compute units"]}, None, None))
    elif task == "classify":
        jobs.append((mid, "/v1/moderations", {"model": mid, "input": ["How do I bake bread?"]}, None, None))
    elif task == "generate":
        jobs.append((mid, "/v1/chat/completions", {"model": mid, "max_tokens": 24,
                     "messages": [{"role": "user", "content": "Say only: ready"}]}, None, None))
    elif task == "transcribe":
        jobs.append((mid, "/v1/audio/transcriptions", None, audio_body(mid),
                     f"multipart/form-data; boundary={boundary}"))
    elif task == "speak":
        jobs.append((mid, "/v1/audio/speech", {"model": mid, "input": "Ready.", "voice": "ryan"}, None, None))
    elif task == "image":
        jobs.append((mid, "/v1/images/generations", {"model": mid, "prompt": "a flat circle",
                     "size": "256x256", "n": 1}, None, None))
    else:
        jobs.append((mid, "", None, None, None))

print(f"{'model':26s} {'route':26s} {'time':>9s}  answer")
for mid, path, payload, raw, ctype in jobs:
    if not path:
        print(f"{mid:26s} {'-':26s} {'-':>9s}  no probe for this kind yet")
        continue
    ms, body = call(path, payload, raw, ctype or "application/json")
    text = body.decode("utf-8", "replace")
    if path.endswith("speech") or path.endswith("generations") or path.endswith("transcriptions"):
        note = f"{len(body)} bytes" if body else "no answer"
    else:
        note = " ".join(text.split())[:60]
    print(f"{mid:26s} {path:26s} {ms:7d}ms  {note}")
PYEOF
}

# cmd_host_check — the two gates the host must clear, read-only.
cmd_host_check() {
    local cmdline dev fclk perf
    cmdline="$(cat /proc/cmdline)"
    echo "Host gates for the NPU"
    echo ""

    if printf '%s' "$cmdline" | grep -q 'amd_iommu=off'; then
        printf '  %-16s%s\n' IOMMU "${C_RED}off${C_OFF} (amd_iommu=off on the kernel command line): the driver cannot bind the NPU at all"
    elif printf '%s' "$cmdline" | grep -qE 'iommu=(pt|passthrough)|iommu\.passthrough=1'; then
        printf '  %-16s%s\n' IOMMU "${C_GREEN}passthrough${C_OFF} — the NPU runs and the GPU pays no address translation"
    elif [ -n "$(ls /sys/kernel/iommu_groups 2>/dev/null)" ]; then
        printf '  %-16s%s\n' IOMMU "${C_GREEN}on${C_OFF} (translated): the NPU runs, the GPU pays for it"
    else
        printf '  %-16s%s\n' IOMMU "${C_RED}off${C_OFF} and no groups: the NPU cannot run"
    fi

    dev="$(npu_device)"
    if [ -n "$dev" ]; then
        printf '  %-16s%s\n' Device "${C_GREEN}$dev${C_OFF}"
    else
        printf '  %-16s%s\n' Device "${C_RED}${HALOGEN_NPU_DEVICE:-/dev/accel/accel0} is missing${C_OFF}"
    fi

    if [ -d /lib/firmware/amdnpu ]; then
        printf '  %-16s%s\n' Firmware "${C_GREEN}present${C_OFF} ($(find /lib/firmware/amdnpu -maxdepth 1 -type f -printf '%f\n' 2>/dev/null | tr '\n' ' '))"
    else
        printf '  %-16s%s\n' Firmware "${C_RED}missing${C_OFF} — install linux-firmware"
    fi

    fclk="$(cat /sys/class/drm/card*/device/pp_dpm_fclk 2>/dev/null | grep . | tail -1)"
    perf="$(cat /sys/class/drm/card*/device/power_dpm_force_performance_level 2>/dev/null | head -1)"
    if [ -z "$fclk" ]; then
        printf '  %-16s%s\n' "Fabric clock" "${C_RED}no control under /sys/class/drm${C_OFF}"
    elif printf '%s' "$fclk" | grep -q '^\*'; then
        printf '  %-16s%s\n' "Fabric clock" "${C_GREEN}held at $fclk${C_OFF}"
    else
        printf '  %-16s%s\n' "Fabric clock" "${C_YELLOW}$perf, top level $fclk${C_OFF} — GPU and NPU together need it held, or the server refuses to load the sidecar"
    fi

    echo ""
    local ids
    ids="$(npu_models)"
    if [ -n "$ids" ]; then
        echo "config.env names: $ids ($(manifest_py total "$ids" "" 2>/dev/null || echo '?') of host memory, on top of the big model)"
    else
        echo "config.env names no sidecar model yet."
    fi
    echo "Both gates clear with: sudo ./bin/npu.sh host-install   (or: pkexec ./bin/npu.sh host-install)"
}

# cmd_host_install — clear both gates. Root only, idempotent, and it backs up
# every file it touches before changing it. Supports systemd-boot
# (/etc/kernel/cmdline), grubby (Fedora/RHEL BLS entries), and GRUB
# (/etc/default/grub) so the NPU gate is cleared on common distros too.
cmd_host_install() {
    [ "$(id -u)" = "0" ] || err "Run it as root: sudo ./bin/npu.sh host-install (or pkexec ./bin/npu.sh host-install)."
    stamp() { date '+%H:%M:%S'; }

    echo "[$(stamp)] Kernel command line"
    local cl="/etc/kernel/cmdline"

    patch_amd_iommu() {
        local f="$1"
        cp -a "$f" "$f.bak.$(date +%Y%m%d-%H%M%S)"
        sed -i -e 's/ amd_iommu=off / iommu.passthrough=1 /' \
               -e 's/^amd_iommu=off/iommu.passthrough=1/' \
               -e 's/amd_iommu=off$/iommu.passthrough=1/' "$f"
    }

    if have grubby; then
        if grubby --info=ALL >/dev/null 2>&1; then
            local all k
            all="$(grubby --info=ALL 2>/dev/null || true)"
            for k in $(printf '%s\n' "$all" | awk -F: '/^index=/{print $2}'); do
                if grubby --info="$k" 2>/dev/null | grep -q 'amd_iommu=off'; then
                    grubby --update-kernel="$k" --args='iommu.passthrough=1' 2>/dev/null \
                        || patch_amd_iommu "$(grubby --info="$k" 2>/dev/null | awk -F= '/^kernel=/{print $2}')"
                    echo "  grubby: added iommu.passthrough=1 to entry $k"
                fi
            done
        fi
    elif [ -f "$cl" ]; then
        patch_amd_iommu "$cl"
        if grep -q 'amd_iommu=off' "$cl"; then
            echo "  amd_iommu=off replaced with iommu.passthrough=1 in $cl"
        elif ! grep -q 'iommu.passthrough=1' "$cl"; then
            printf ' iommu.passthrough=1' >> "$cl"
            echo "  iommu.passthrough=1 appended to $cl"
        else
            echo "  $cl already asks for passthrough"
        fi
        local entries="/boot/loader/entries"
        if [ -d "$entries" ] && grep -lq 'amd_iommu=off' "$entries"/*.conf 2>/dev/null; then
            for f in "$entries"/*.conf; do
                grep -q 'amd_iommu=off' "$f" || continue
                patch_amd_iommu "$f"
                echo "  patched $(basename "$f")"
            done
        fi
    elif [ -f /etc/default/grub ]; then
        if grep -q 'amd_iommu=off' /etc/default/grub; then
            cp -a /etc/default/grub "/etc/default/grub.bak.$(date +%Y%m%d-%H%M%S)"
            sed -i 's/\(^GRUB_CMDLINE_LINUX_DEFAULT="\)/\1iommu.passthrough=1 /' /etc/default/grub
            echo "  iommu.passthrough=1 added to /etc/default/grub"
        fi
        local GRUB_REBUILD
        # The distro mapping lives in lib/common.sh; this branch only runs
        # when /etc/default/grub exists, so the tool it names is here.
        GRUB_REBUILD="$(grub_rebuild_cmd)"
        # shellcheck disable=SC2086  # a fixed command and its two words
        if $GRUB_REBUILD 2>/dev/null; then echo "  grub.cfg rebuilt"; else warn "grub rebuild failed — run '$GRUB_REBUILD' by hand"; fi
    else
        echo "  no systemd-boot, grubby or grub config found — set iommu.passthrough=1 by hand before rebooting"
    fi

    echo "[$(stamp)] Fabric clock unit"
    local d
    d="$(mktemp -d)"
    for f in halogen-fabric-clock halogen-fabric-clock.service; do
        if ! curl -fsSL "$UPSTREAM_RAW/$f" -o "$d/$f"; then
            err "Could not fetch $f from upstream. Nothing else was changed."
        fi
    done
    head -1 "$d/halogen-fabric-clock" | grep -q '^#!' || err "The fetched clock script is not a script."
    install -m 755 "$d/halogen-fabric-clock" /usr/local/sbin/halogen-fabric-clock
    install -m 644 "$d/halogen-fabric-clock.service" /etc/systemd/system/halogen-fabric-clock.service
    systemctl daemon-reload
    systemctl enable --now halogen-fabric-clock.service
    /usr/local/sbin/halogen-fabric-clock status | sed 's/^/  /'
    rm -rf "$d"

    echo ""
    echo "[$(stamp)] Done. Reboot, then run ./bin/npu.sh host-check and ./bin/npu.sh probe."
}

# cmd_serve — the server with the NPU's models and no big checkpoint loaded.
# One server, one port, one name: the checkpoint is a slot in it, and this
# start leaves that slot empty, so the machine is useful the moment it boots
# and the coder model moves in later with ./bin/run.sh.
cmd_serve() {
    local ids device port key image dir name pinned free log_file floor
    ids="$(npu_models)"
    [ -n "$ids" ] || err "config.env names no NPU models. Name them in HALOGEN_NPU_MODELS first."
    device="$(npu_device)"
    [ -n "$device" ] || err "no NPU device to serve on. ./bin/npu.sh host-check names the fix."
    # The NPU-only server shares one port with every registry model, so any
    # running model — not just the main one — must be noticed first.
    declare -n hfs_slot="MODEL_CONTAINER_${MODEL_KEYS[0]}"
    name="$hfs_slot"
    unset -n hfs_slot
    if podman_container_running "$name"; then
        if server_without_checkpoint "$name"; then
            echo "The NPU models are served already. ./bin/status.sh shows them."
            return 0
        fi
        err "A full model runs and holds port $(server_setting PORT). Run ./bin/stop.sh first."
    fi
    local key_running
    for key_running in "${MODEL_KEYS[@]}"; do
        declare -n r_container="MODEL_CONTAINER_$key_running"
        declare -n r_label="MODEL_LABEL_$key_running"
        if podman_container_running "$r_container"; then
            err "The $r_label model ($r_container) already holds port $(server_setting PORT). Run ./bin/stop.sh first."
        fi
        unset -n r_container r_label
    done
    image="$(server_setting HALOGEN_IMAGE)"
    dir="$(model_dir "${MODEL_KEYS[0]}")"
    [ -d "$dir" ] || err "No weights folder at $dir."
    port="$(server_setting PORT)"
    key="$(server_setting HALOGEN_API_KEY)"

    # The small models pin their files in host memory, and pinned memory is
    # never swapped, so the start is measured against what the host can give.
    # The manifest carries the size of every model config.env names; the
    # folder's own size stands in when the manifest cannot be read.
    # The last line is the number; whatever comes before it is a word about a
    # model named by folder. Base 10 is spelled out: a size that starts with 0
    # is not an octal number, and an arithmetic error here would end a start
    # that had every right to happen.
    pinned="$(manifest_py need "$ids" "$(npu_dir)" 2>/dev/null | tail -n1 | tr -cd '0-9')"
    [ -n "$pinned" ] || pinned="$(du -sg "$(npu_dir)" 2>/dev/null | cut -f1)"
    free="$(host_memory_gib)"
    if [ -n "$pinned" ] && [ -n "$free" ] && [ "$free" -lt "$(( 10#$pinned + 8 ))" ]; then
        err "Only ${free} GiB of host memory is free and the models named in config.env pin about ${pinned} GiB. Name fewer of them in HALOGEN_NPU_MODELS."
    fi

    search_down
    podman_container_exists "$name" && podman rm -f "$name" >/dev/null 2>&1

    local -a publish extra
    publish_args publish
    gpu_container_args extra
    extra+=(--device "$device"
        -e "_hg_npu_alone=1" -e "HALOGEN_NPU_MODELS=$ids")
    [ -n "$key" ] && extra+=(-e "HALOGEN_API_KEY=$key")
    # The same memory floor config.env sets for a full start: the small models
    # pin the same files either way, so the guard must not disappear with the
    # checkpoint.
    floor="$(server_setting HALOGEN_NPU_HOST_FLOOR_GIB)"
    [ -n "$floor" ] && extra+=(-e "HALOGEN_NPU_HOST_FLOOR_GIB=$floor")
    extra_env_args "$(server_setting HALOGEN_EXTRA_ENV)" extra
    local npu_host_dir
    npu_host_dir="$(npu_dir)"
    if [[ -d "$npu_host_dir" && "$npu_host_dir" != "$dir/npu" ]]; then
        extra+=(-v "$npu_host_dir:/models/npu:ro")
    fi

    # The container runs with --rm, so a start that dies leaves no container to
    # read logs from. podman writes them to this file instead, and the file
    # outlives the container.
    log_file="$(new_start_log serve)"
    echo "Starting the server with the NPU models only — the big checkpoint stays on disk."
    echo "Everything the engine prints: $log_file"
    podman run -d --rm --name "$name" \
        --log-driver=k8s-file --log-opt "path=$log_file" \
        "${publish[@]}" "${extra[@]}" \
        -v "$dir:/models:ro" \
        "$image" all >/dev/null \
        || err "The server did not start. Look: $log_file"

    # The engine asks for the search address once while it loads: start the
    # search service beside the container now, not after it has answered.
    if search_configured; then
        "$SCRIPT_DIR/search.sh" start || echo "Web search did not start; run ./bin/search.sh status to see why."
    fi

    local deadline=$(( $(date +%s) + ${READY_TIMEOUT:-300} ))
    until server_answers "$port" "$key"; do
        if [ "$(date +%s)" -ge "$deadline" ]; then
            echo "Error: the NPU models did not answer within $(( ${READY_TIMEOUT:-300} / 60 )) minutes." >&2
            echo "Look: $log_file" >&2
            exit 1
        fi
        sleep 2
    done
    echo "Served: $ids"
}

# cmd_autostart — the model comes up at login, so a reboot needs no command.
cmd_autostart() {
    local unit_dir="$HOME/.config/systemd/user" file="$HOME/.config/systemd/user/halogen-flash.service"
    case "${1:-status}" in
        on)
            mkdir -p "$unit_dir"
            cat > "$file" <<EOF
[Unit]
Description=Halogen Flash (starts the NPU models named in config.env)
# After= only orders a start once something else pulls the target in: Wants= is
# what asks for the network here, so this unit is not served before it.
Wants=network-online.target
After=network-online.target
# A boot that finds the NPU or the weights not ready yet is retried a few times
# instead of failing once and staying down for the whole session.
StartLimitIntervalSec=600
StartLimitBurst=4

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$SCRIPT_DIR/npu.sh serve
TimeoutStartSec=900
Restart=on-failure
RestartSec=30

[Install]
WantedBy=default.target
EOF
            systemctl --user daemon-reload
            systemctl --user enable halogen-flash.service
            # A full model already on the port would make this start fail, and
            # the login start is what it is for — so it waits for the next boot.
            if running_model_key >/dev/null; then
                echo "The NPU models start at login now. Undo: ./bin/npu.sh autostart off"
                echo "A full model runs now, so nothing changed until the next boot."
            else
                systemctl --user start halogen-flash.service
                echo "The NPU models are served now and at every login. Undo: ./bin/npu.sh autostart off"
            fi
            ;;
        off)
            systemctl --user disable --now halogen-flash.service 2>/dev/null || true
            rm -f "$file"
            systemctl --user daemon-reload
            echo "Autostart is off."
            ;;
        status)
            # The unit names the script by its absolute path, so a move or a
            # rename of the repo leaves it pointing at a file that is gone.
            # status says so itself: the boot start would silently do nothing.
            if [ ! -f "$file" ]; then
                echo "Autostart: off — start them yourself after a boot: ./bin/npu.sh serve"
            else
                target="$(sed -n 's/^ExecStart=//p' "$file" | awk '{print $1}')"
                if [ -n "$target" ] && [ ! -e "$target" ]; then
                    echo "Autostart: on — but its start points at $target, which is not there anymore."
                    echo "The boot start does nothing. Rewrite it: ./bin/npu.sh autostart on"
                elif systemctl --user is-enabled halogen-flash.service >/dev/null 2>&1; then
                    echo "Autostart: on — the NPU models start at login."
                else
                    echo "Autostart: the unit is here but not enabled. Enable it: ./bin/npu.sh autostart on"
                fi
            fi
            ;;
        *) err "Usage: ./bin/npu.sh autostart on|off|status" ;;
    esac
}

cmd_status() {
    local ids loaded
    ids="$(npu_models)"
    echo "NPU sidecar"
    echo ""
    printf '  %-16s%s\n' Device "$([ -n "$(npu_device)" ] && echo "${C_GREEN}$(npu_device)${C_OFF}" || echo "${C_YELLOW}none${C_OFF}")"
    printf '  %-16s%s\n' Named "${ids:-${C_YELLOW}nothing in config.env${C_OFF}}"
    if [ -n "$ids" ]; then
        echo "  On disk:"
        manifest_py check "$ids" "$(npu_dir)" 2>/dev/null | sed 's/^/    /' || true
    fi
    loaded="$(served_sidecars_line)"
    printf '  %-16s%s\n' Loaded "${loaded:-${C_YELLOW}the server answers no sidecar model${C_OFF}}"
    echo ""
    echo "Run ./bin/npu.sh host-check for the gates, ./bin/npu.sh probe for live timings."
}

case "${1:-status}" in
    status)      cmd_status ;;
    list)        cmd_list ;;
    check)       cmd_check "${2:-}" ;;
    fetch|update) cmd_fetch "${2:-}" ;;
    probe)       cmd_probe ;;
    host-check)  cmd_host_check ;;
    host-install) cmd_host_install ;;
    serve)       cmd_serve ;;
    autostart)   cmd_autostart "${2:-status}" ;;
    *)           err "Usage: ./bin/npu.sh [status|list|check|fetch|update|probe|host-check|host-install|serve|autostart]" ;;
esac
