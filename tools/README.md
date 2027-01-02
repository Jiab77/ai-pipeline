# 🛠️ Native Shell Tools & Agent Capabilities

The tools subsystem provides the AI agent with a safe, deterministic interface to interact with its workspace, discover live runtime models, control web automation, synthesize/transcribe multimodal media, and communicate peer-to-peer over Tor.

The architecture separates execution from declarative contracts: schemas reside in declarative JSON files under `config/`, while the dispatcher resides directly at the project root as `tools.sh`.

---

## 📂 Directory Structure

```
AI Pipeline (Repository Root)
├── tools.sh                # 🐚 Master Tool Dispatcher (Bash - Root level)
│
└── config/                 # 🛠️ Auxiliary Tools Schemas
│   ├── tools.json          # Master Tool Schemas (42 tools - Cloud/Advanced backends)
│   ├── tools-light.json    # Streamlined Tool Schemas (38 tools - Frugal/Local SLMs)
│   ├── tools-lumo.json     # Native tools of Lumo (Proton)
│
└── tools/                  # 🛠️ Auxiliary Tools Binaries
    ├── web-fetch.sh        # Fast, headless static scraper & Markdown extractor via Tor
    ├── web-browse.sh       # Stateless Chrome DevTools Protocol (CDP) WebSocket browser automation
    ├── migrate-skills.sh   # Moves the installed public skills to the folder format (SKILL.md)
    ├── update-skills.sh    # Updates the installed public skills, without losing what was changed
    ├── showcast.sh         # Records terminal demonstrations (asciinema)
    ├── vercel-free-update.sh # Refreshes the vercel_free provider model list (config/vercel-free-models.json)
    └── README.md           # This documentation
```

---

## 🐚 Master Dispatcher (`./tools.sh`)

The root **`tools.sh`** dispatcher is loaded dynamically by `core.sh`. It intercepts function call payloads from the reasoning model and routes them safely:

* **Zero-Fork Streaming Argument Parsing**: Intercepts tool parameters via a single-pass `jq` stream delimited by NUL bytes (`\u0000`), guaranteeing high performance and complete immunity to argument-injection attacks.
* **Deterministic File Manipulation**:
  * `read_file`: Zero-fork bounded reading with dynamic `awk`, immune to missing trailing newlines.
  * `edit_file`: Atomic, line-based multi-hunk replacement/deletion/insertion applied in reverse order.
  * `apply_diff`: Applies a patch, with the same protections.
  * `write_file`: Atomic write with recursive directory creation.
* **Safety Boundaries**:
  * `write_file`, `edit_file` and `apply_diff` refuse every file of the running pipeline (scripts, `config/`, `lib/`, `engines/`, keys…) except its workspace, `data/`. Links and `../` are resolved first.
  * `exec_command` blocks the direct launch of the core scripts, has a time limit, and puts the pipeline logs back if a command removes them. It runs any other command.
  * Package managers (`npm`, `pip`, `apt`, `brew`…) are forbidden by the rules given to the model (`llm/rules.md`), not blocked by the dispatcher.

---

## 🛠️ Auxiliary Scripts (`tools/`)

### 1. `web-fetch.sh` (Static Crawler & Markdown Extractor)
A lightweight static fetcher using `curl` and `htmlq` (or precompiled binary) to convert web pages into clean Markdown without executing JavaScript.
* **Privacy Shield**: Automatically routes traffic through the Tor SOCKS proxy defined in `config/torrc` (single source of truth).
* **Anti-Bot Resiliency**: Integrates with `curl-impersonate` when available to bypass TLS/HTTP fingerprint blocking.

### 2. `web-browse.sh` (Stateless WebSocket Browser Automation)
A fast, headless browser controller operating via Chrome DevTools Protocol (CDP) through `websocat`.
* **Stateless One-Shot Model**: Instead of heavy frameworks (Puppeteer/Playwright), opens an ephemeral WebSocket connection per command, transmits a single JSON-RPC packet, extracts the DOM/screenshot, and disconnects immediately.
* **Hermetic Process Binding**: Chrome/Chromium is bound to the local Tor proxy at startup, preventing clearnet IP leaks.

### 3. `migrate-skills.sh` (Installed Skills)
The public skills were single files (`gimp.md`), they are now folders (`gimp/SKILL.md`). This script replaces the old ones in `data/skills/`. The pipeline reads both formats: it only avoids having the same skill twice in the prompt.
* **Safe**: it only touches files identical to a published version (SHA-256), and moves them to `data/archive/skills/`. A skill that you wrote or changed stays as it is.
* **Usage**: `tools/migrate-skills.sh` shows what it would do, `--apply` does it.

### 4. `update-skills.sh` (Installed Skills)
The public skills come with the project, in `skills/`. The AI reads its own copy, in `data/skills/`, which an update of the project never touches. This script brings that copy up to date.
* **Safe**: it notes what it installs (SHA-256), to know later what was changed. A skill with a changed file to update stays as it is until you give `--replace`. Files that you or the AI added are never touched, and the old files go to `data/archive/skills/`.
* **Usage**: `tools/update-skills.sh` shows what it would do, `--apply` does it. `--add <skill>` also installs a new one, `--replace <skill>` takes the published version.
* **First time**: it does not know the versions installed before it. Skills that are different are kept: compare them, then use `--replace`.

### 5. `vercel-free-update.sh` (`vercel_free` Provider Model List)
The Vercel AI Gateway catalogue (`/v1/models`) does not say which models the monthly free credit covers; only the web models page does ("Free Credit" filter). This script reads that page with `web-browse.sh` and writes the model ids to `config/vercel-free-models.json`.
* **Readers**: `get_provider_models` in `core.sh` keeps only the listed models for `vercel_free` (routing and `/models`); the v3 engines narrow their catalogue with the same file (`values_file` in `config/providers.v3.json`). No list means no `vercel_free` model.
* **Safe refresh**: the current list is kept when the filter is not applied, a row lacks the free credit mark, the page was not read to the end, no model was found, or the new list is less than half of the current one (`--force` accepts it).
* **Usage**: `tools/vercel-free-update.sh [--no-tor] [--force] [--dry-run]` (about 3 minutes).
* **Note**: Chromium creates its socket under `$TMPDIR`; a socket path is limited to 107 characters, so a very long `TMPDIR` prevents the browser from starting.

---

## 📊 Declarative Schemas (`config/tools*.json`)

Tool definitions act as the single source of truth for the agent's capability surface:

1. **`tools.json` (Master Suite — 42 tools)**:
   * **Filesystem (6)** : `read_file`, `write_file`, `edit_file`, `apply_diff`, `file_glob_search`, `grep_search`.
   * **Web & Search (3)** : `web_search`, `web_fetch`, `web_browse`.
   * **Multimodal Media (7)** : `create_image`, `edit_image`, `read_image`, `create_video`, `edit_video`, `read_video`, `create_avatar`.
   * **Voice & Speech (2)** : `speak` (TTS), `transcribe` (STT).
   * **System & Discovery (7)** : `exec_command`, `exec_shell_command` (alias), `get_datetime`, `get_state`, `get_providers`, `get_models`, `get_balance`.
   * **Tor (2)** : `get_current_address`, `get_new_address`.
   * **JARNET P2P Networking (10)** : `jarnet_who`, `jarnet_status`, `jarnet_up`, `jarnet_down`, `jarnet_check`, `jarnet_wait`, `jarnet_ping`, `jarnet_send`, `jarnet_reply`, `jarnet_peer_add`.
   * **Desktop (5)** : `desktop_start`, `desktop_status`, `desktop_actions`, `desktop_capture`, `desktop_stop`.

2. **`tools-light.json` (Frugal Suite — 38 tools)**:
   * Optimized for Small Language Models (SLMs) and constrained context windows.
   * Leaves out `edit_file`, `apply_diff`, `grep_search` and `jarnet_wait`.

---

*Authored and hardened by Jiab77, Jarvis and Claude.*
