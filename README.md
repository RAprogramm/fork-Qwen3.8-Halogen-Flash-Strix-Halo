<div align="center">

# Halogen Flash on AMD Strix Halo

**Complete, tested management for [Halogen Flash Server](https://github.com/peonist-ai/halogen-flash-server) and its own models — Qwen3.8-Flash-Next and the NPU sidecars — from one folder.**

<img width="1280" height="640" alt="Halogen Flash banner" src="docs/assets/halogen-banner.jpg" />

[![Checks](https://github.com/RAprogramm/fork-Qwen3.8-Halogen-Flash-Strix-Halo/actions/workflows/ci.yml/badge.svg)](https://github.com/RAprogramm/fork-Qwen3.8-Halogen-Flash-Strix-Halo/actions/workflows/ci.yml)
[![Validated on](https://img.shields.io/badge/validated%20on-Ryzen%20AI%20Max%2B%20395%20%C2%B7%20128%20GB%20%C2%B7%20GPU%20%2B%20NPU-8A2BE2)](https://www.amd.com/en/products/processors/laptop/ryzen/ai-300-series/amd-ryzen-ai-max-plus-395.html)
[![Engine](https://img.shields.io/badge/engine-Halogen%20Flash%20Server-00A67E)](https://github.com/peonist-ai/halogen-flash-server)
[![Plugin](https://img.shields.io/badge/Claude%20Code-plugin%20%2Fhalogen-00A67E)](https://github.com/RAprogramm/ccplugins)
[![License](https://img.shields.io/badge/license-MIT-green)](https://github.com/RAprogramm/fork-Qwen3.8-Halogen-Flash-Strix-Halo/blob/main/LICENSE)

</div>

---

Local inference can be intimidating at first. So many engines, so many models, each with a thousand different custom quants.

This repo is a set of convenience scripts for running **Qwen3.8-Flash-Next** — Halogen Flash's own model — on a single Strix Halo machine through [Halogen Flash Server](https://github.com/peonist-ai/halogen-flash-server), a [high-performance](#performance) inference engine by [Peonist.ai](https://peonist.ai) built specifically for it. The scripts guide you through every step: setup, start, stop, model switching, NPU sidecars, web search, and updates.

**Validated on the maintainer's own hardware:** AMD Ryzen AI Max+ 395 (Strix Halo) with 128 GB unified memory — the big checkpoint loads on the Radeon 8060S GPU, the NPU sidecars run on the Ryzen AI NPU (`/dev/accel/accel0`), CachyOS with kernel 7.3. Every path in these scripts is exercised daily on exactly this machine.

> This is a **management fork**: it never sends anything upstream — every improvement lands here, for comfortable day-to-day control of your own Halogen Flash server.
> For the 96 GB variant, see [README-96GB.md](README-96GB.md) (experimental).

---

## Quick start

### Prerequisites

| Requirement | Notes |
|---|---|
| AMD Strix Halo, 128 GB RAM | 96 GB variant: see [README-96GB.md](README-96GB.md) |
| 130 GiB free disk | ~110 GiB of weights, resumable download |
| `podman`, `python3` | setup.sh offers to install them |
| Kernel 7.0+ | setup.sh offers the HWE kernel on Ubuntu |

### Set up and run

```bash
git clone https://github.com/RAprogramm/fork-Qwen3.8-Halogen-Flash-Strix-Halo
cd fork-Qwen3.8-Halogen-Flash-Strix-Halo
./bin/setup.sh        # asks a few questions, downloads the weights
./bin/run.sh          # starts the server in the foreground
```

Stop with <kbd>Ctrl</kbd>+<kbd>C</kbd> or `./bin/stop.sh`. After the first start, `./bin/use.sh` runs the server detached and waits until it answers.

### Updating

```bash
git pull
./bin/refresh.sh                # image + weights + integrity, guided
./bin/refresh.sh --image 0.21.0 # pin a specific Halogen Flash version
./bin/refresh.sh --image latest # follow the newest release
```

---

## What this fork adds over the upstream repo

The upstream [claudejaune/Qwen3.8-Halogen-Flash-Strix-Halo](https://github.com/claudejaune/Qwen3.8-Halogen-Flash-Strix-Halo) is the starting point — the fork keeps its spirit and adds everything below. Pull requests are never sent upstream; this fork is the single source of truth for its changes.

| Area | What was added |
|---|---|
| **NPU sidecar** | `npu.sh`: serve the small NPU models **alone** (server answers with no big checkpoint, the coder model moves in later), `host-check`/`host-install` for the IOMMU + fabric-clock gates, `autostart` at login, `probe` for live timings, `list`/`check`/`fetch`/`update` against the image's own manifest, and NPU manifest checks during `refresh.sh` |
| **One server, one port, one name** | the checkpoint is a *slot* in one container: `./bin/npu.sh serve` fills it with the small models, `./bin/run.sh` takes the port back for the big model — no more port wars |
| **Model registry** | several models (`qwen`, `inkling`, `flint`) from one registry: `use`, `switch`, `install`, `delete`, `models`, `installed` share one source and last-used model state |
| **Plugin + integrations** | `/halogen` commands for Claude Code and OpenCode run local scripts (no model request needed), with setup-time integration checks/config sync |
| **Web search** | a local SearXNG service your Claude Code searches go through; settings survive plugin updates (machine-level folder) |
| **Settings that outlive updates** | `config.env` and search settings are mirrored to a machine-level folder, so a plugin update never loses them |
| **Diagnostics** | `status.sh` with live metrics (tok/s, KV cache, slots), `log.sh` to follow the model, start logs pruned to the newest ten |
| **Quant migrations** | guided v2 / ht43 / legacy w4b handling in `setup.sh` and `refresh.sh` |
| **Repo hygiene** | one `scripts/check.sh` (test suite + shellcheck), shared `pre-commit` + `pre-push` hooks, CI, changelog generated from history |

---

## Repository layout

```text
├── bin/              user-facing commands (the CLI)
├── scripts/          repo tooling: checks, changelog, Claude Code config
├── lib/              the shared library, one file per concern
│   ├── config.sh     config.env as data, search-service settings
│   ├── registry.sh   models, containers, running state
│   ├── weights.sh    Hugging Face weights: checks, sizes, downloads
│   ├── images.sh     image references and versions
│   ├── output.sh     console, prompts
│   ├── logs.sh       start logs, detached processes
│   └── claude.sh     the installed plugin's copy of these scripts
├── tests/            the stand-in podman/curl test suite
├── .claude/          the /halogen hook
├── .claude-plugin/   plugin manifest and command files
└── .githooks/        pre-commit + pre-push, both run scripts/check.sh
```

---

## How it runs day to day

The server needs **no terminal of its own**:

1. **At login the NPU models come up by themselves** — `./bin/npu.sh autostart on` writes a user unit that serves the small models alone, so the machine answers the moment it boots.
2. **For coding, start the last-used model** with `/halogen:start` in Claude Code/OpenCode (or `./bin/use.sh` / `./bin/run.sh <model>` in CLI). If no model was selected before, the command shows the model table so you can pick one.
3. **Switch and manage everything from the same chat/CLI**: `/halogen:models`, `/halogen:use <model>`, `/halogen:install <model>`, `/halogen:stop`, `/halogen:restart`, `/halogen:serve` (NPU-only sidecars), `/halogen:npu status`, and `/halogen:status`.

## Command reference

The `/halogen` surface, generated from the plugin's command files (`./scripts/readme.sh` rebuilds it; CI checks it never drifts):

<!-- commands:start -->
| Category | Command | Description |
|---|---|---|
| Server | `/halogen:status` | Show which model runs right now, with port and version |
| Server | `/halogen:start (run)` | Start the last used model and wait until it answers |
| Server | `/halogen:stop` | Stop the running model |
| Server | `/halogen:restart (reload)` | Restart the running (or last used) model so it picks up new settings |
| Server | `/halogen:serve` | Serve only the NPU's small models — the big checkpoint stays on disk |
| Server | `/halogen:npu [status\|list\|check\|fetch\|update\|probe\|host-check\|serve\|autostart ...]` | Manage NPU sidecar models (status/list/check/fetch/update/probe/serve/autostart) |
| Models | `/halogen:install <model>` | Prepare an installed/ready model entry (does not start the model) |
| Models | `/halogen:use [model] [--force]` | Show model table, or start/switch to a selected installed model |
| Models | `/halogen:models [list\|installed\|available\|running\|remote]` | List main and NPU models with installed/running/last-used status |
| Models | `/halogen:installed` | List installed main and NPU models |
| Models | `/halogen:delete <model> [confirm]` | Delete a downloaded model (asks to confirm first) |
| Setup | `/halogen:init` | Check this machine and set up Halogen Flash if missing |
| Help | `/halogen:help` | List all Halogen Flash commands with one line each |
<!-- commands:end -->

Direct CLI beyond the commands above: `./bin/setup.sh` (onboarding), `./bin/refresh.sh` (update after `git pull`), `./bin/run.sh --lowvram`, `./scripts/check.sh` (all repo checks).

---

## Using with coding agents (Pi, OpenCode, Claude Code)

Point your harness to the address, port (`http://127.0.0.1:8731/v1` by default), and API key you chose.

### OpenCode

This repo includes an OpenCode command (`.opencode/commands/halogen.md`) that runs `./bin/halogen.sh $ARGUMENTS`.

To install a global `/halogen` command and sync the local Halogen provider/model config:

```bash
./scripts/integrations.sh --ask
# or manually:
./scripts/opencode-config.sh sync qwen
```

`opencode-config.sh` registers a `halogen` OpenAI-compatible provider in `~/.config/opencode/opencode.json` (or `OPENCODE_CONFIG`) and selects `halogen/<model>`. On `use/install/delete`, the local model selection is synced/removed automatically.

### Claude Code

Run `./scripts/claude-config.sh` after setup to point Claude Code at this server. It adds the server address, the API key, and the model names to `~/.claude/settings.json`, leaves everything else in that file untouched, and changes nothing when the values already match. Restart Claude Code to apply.

The repo ships a `/halogen` integration that answers from local scripts, without a request to the server: `status`, `start`, `stop`, `restart`, `serve`, `npu`, `use`, `models`, `installed`, `install`, `delete`, `init`, and `help`. Open Claude Code in this repo's folder and the commands work as they are (approve the project hook when asked, once).

To use the commands from any folder, install the integration as a plugin from your own marketplace:

```bash
/plugin marketplace add RAprogramm/ccplugins
/plugin install halogen@ra
```

Then the commands are `/halogen:status`, `/halogen:start`, `/halogen:stop`, `/halogen:use <model>`, `/halogen:serve`, `/halogen:npu status`, `/halogen:models`, `/halogen:installed`, `/halogen:install <model>`, `/halogen:delete <model>`, `/halogen:restart`, `/halogen:init`, and `/halogen:help`.

No clone needed: on a machine without Halogen Flash, `/halogen` says so, `/halogen init` starts setup in the background, `/halogen status` shows progress, and `/halogen start` starts the last used model once it is ready. Use `/halogen models` to see installed/running models and pick one.

### Web search for Claude Code

Claude Code's built-in web search answers through a search service of your own: run `./bin/search.sh install` once (needs Halogen Flash v0.21.0 or newer). Queries then go to your machine's search service and nowhere else. `./bin/search.sh status` shows the state and `./bin/search.sh test` runs one live search. After a server restart, run `./bin/search.sh start` while the model is still loading — the server checks for the service once at startup; `./bin/use.sh` does it for you.

---

## Architecture

```mermaid
flowchart LR
    U["You / Claude Code"] -->|"/halogen commands"| G["hfs-gate hook"]
    G --> B["bin/ scripts"]
    U -->|"OpenAI-shaped API"| S
    B -->|podman| S["halogen-flash-server container"]
    B -->|podman| W["searxng search container"]
    S -->|shares model network| W
    S --> GPU["GPU: big checkpoint slot"]
    S --> NPU["NPU: small model slots"]
    B --> L["lib/ registry + config + weights"]
```

One container answers on one port. The big checkpoint and the NPU's small models are slots in the same server: `serve` starts with the small models alone so the machine is useful at boot, and `./bin/run.sh` moves the coder model in later.

---

## Saving VRAM

Strix Halo has plenty of VRAM, but you can save some in case you want to run other models while Halogen Flash stays loaded.

### Use the 8-bit KV cache

You can save ~6-7 GB of VRAM by using the 8-bit KV cache instead of the default 16-bit. Expect a (very slight) intelligence/quality loss.

```bash
./bin/run.sh --lowvram
```

Same quant, nothing to download. Run `./bin/run.sh` without the flag to switch back.

### Use the smaller quant

Halogen Flash also offers a smaller quant called `ht43`. It's ~8.4 GB smaller than the full-size `v2` one. Expect a (very slight) intelligence/quality loss.

```bash
./bin/setup.sh --lowvram   # selects ht43 + 8-bit KV cache, offers the download
./bin/run.sh
```

---

## Performance

Stable, sustained 65+ tok/s decode on multi-turn development on *real* codebases, without benchmark number trickery.

<img width="784" height="305" alt="Halogen Flash performance at 68 tok/s" src="docs/assets/performance-68-tok-s.png" />

Need raw numbers anyway? Look at the [official stats](https://github.com/peonist-ai/halogen-flash-server/blob/main/docs/performance.md#measured) or [benchmark it yourself](https://github.com/peonist-ai/halogen-flash-server/blob/main/docs/checkpoint-tools.md#measuring-a-checkpoint).

---

## Documentation

- [Environment flags](https://github.com/peonist-ai/halogen-flash-server/blob/main/docs/FLAGS.md): for advanced users
- [Performance, measured](https://github.com/peonist-ai/halogen-flash-server/blob/main/docs/performance.md): the engine's own numbers
- [Troubleshooting](docs/troubleshooting.md): if you get stuck
- [How it works](docs/how-it-works.md): deets for nerds and clankers
- `./bin/npu.sh host-check`: the two host gates the NPU needs, and how to clear them

---

## Credits

- **Halogen Flash Server**: [peonist-ai/halogen-flash-server](https://github.com/peonist-ai/halogen-flash-server) — the real powerhouse; this repo is just a set of management scripts around it.
- **Upstream scripts**: [claudejaune/Qwen3.8-Halogen-Flash-Strix-Halo](https://github.com/claudejaune/Qwen3.8-Halogen-Flash-Strix-Halo) — the starting point this fork grew from.

## License

- This repo: MIT — see [LICENSE](LICENSE)
- Halogen Flash: [EULA](https://github.com/peonist-ai/halogen-flash-server/blob/main/LICENSE.md)
