<div align="center">

<h1> 🚀 A.I.D.E CLI<br>AI Driven Environment</h1>

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Bash Shell](https://img.shields.io/badge/Shell-Bash-4EAA25.svg?logo=gnu-bash&logoColor=white)](https://www.gnu.org/software/bash/)
[![Backends](https://img.shields.io/badge/Backends-Ollama%20%7C%20llama.cpp%20%7C%2020%20cloud%20providers-orange.svg)]()
[![Status](https://img.shields.io/badge/Status-Stable--v1.12.0-blue.svg)]()

</div>

A.I.D.E is an AI pipeline that lives in your terminal. It is written in **Bash**: no Python, no Node.js, no Docker. Just the usual command-line tools, and a brain on fire 😝

It works with local models (Ollama, llama.cpp) or with cloud providers, and keeps the same
tools, memory and commands whichever you choose. The model can read and edit files, run
commands, search the web, look at images, listen and talk. It only asks for actions: the
pipeline checks every request before running it.

Traffic goes through Tor by default and your API keys are stored encrypted. Try it in your
browser without installing anything, or install it on Linux, macOS, Windows (WSL) or
Android (Termux).

> Things you won't expect from a **Bash** project:
>
> - a real browser driven through the Chrome DevTools Protocol, on desktop and on Android without root;
> - desktop control on GNOME and KDE, approved by you for each session;
> - automatic vision fallback: a model that can't see hands the image to one that can, then switches back;
> - JarNet, direct agent-to-agent messages over Tor onion services, with no server in between.

The story behind its browser tool was published in [Phrack #73](https://phrack.org/issues/73/linenoise_md#agent).

## 📖 Table of contents <!-- omit in toc -->

- [🌐 Try it in your browser](#-try-it-in-your-browser)
- [📦 Install it on your machine](#-install-it-on-your-machine)
  - [The one-liner](#the-one-liner)
  - [Manual install](#manual-install)
  - [Windows](#windows)
- [👣 First steps](#-first-steps)
- [🧰 What it can do](#-what-it-can-do)
- [☁️ Backends and providers](#️-backends-and-providers)
- [⚙️ Configuration](#️-configuration)
- [💬 Commands](#-commands)
- [🛡️ Security and privacy](#️-security-and-privacy)
- [🔧 Under the hood](#-under-the-hood)
- [🧩 Extra integration](#-extra-integration)
- [🐛 Known issues](#-known-issues)
- [👥 Credits](#-credits)
- [🙏 Acknowledgments](#-acknowledgments)
- [⚖️ License and roadmap](#️-license-and-roadmap)
- [⭐ Star History](#-star-history)

---

## 🌐 Try it in your browser

You don't have to install anything on your computer to try A.I.D.E. [Unkernel](https://github.com/pithings/unkernel) runs a real Linux system inside a browser tab: a Linux kernel compiled to WebAssembly, running unmodified Debian (aarch64) programs. Your own system is never touched, and you can reset the VM whenever you want.

![Unkernel freshly started](docs/unkernel-running.png)
![A.I.D.E running in Unkernel, with its avatar on the desktop](docs/unkernel-running-avatar-jarnet.png)

1. Open [unkernel.dev](https://unkernel.dev/) in a recent browser (Chrome/Edge 137+, Firefox 153+, Safari 27+).
2. In the settings, Debian is already the default distrib, just give the VM some room. We use 4 CPUs, 2 GiB of memory and a 10 GiB disk.
3. In the terminal, run the one-liner from [the next section](#the-one-liner), then `aide`.
4. To see the avatar too, just install `mpv`, `socat`, and `jq`, put `AVATAR_ENABLED=true` in `config/cli.conf`, then start `aide` again. Drag it with the mouse to the place you like.

Used settings:

<details>
  <summary><b>Set available CPUs and memory</b></summary>
  <img src="docs/unkernel-settings-machine.png" alt="Unkernel settings machine">
</details>
<details>
  <summary><b>Leave <i>Debian</i> as distro</b></summary>
  <img src="docs/unkernel-settings-distro.png" alt="Unkernel settings distro">
</details>
<details>
  <summary><b>Set available storage to 10GB</b></summary>
  <img src="docs/unkernel-settings-storage.png" alt="Unkernel settings storage">
</details>
<details>
  <summary><b>Choose your favorite desktop theme</b></summary>
  <img src="docs/unkernel-settings-desktop.png" alt="Unkernel settings desktop">
</details>
<details>
  <summary><b>Disable suspend in background</b></summary>
  <img src="docs/unkernel-settings-session.png" alt="Unkernel settings session">
</details>
<details>
  <summary><b>Set your keyboard layout (if necessary)</b></summary>
  <img src="docs/unkernel-settings-keyboard.png" alt="Unkernel settings keyboard">
</details>
<br>

> Reboot to apply changes.

Good to know:

- **Everything works there except the `desktop` plugin**, which is still being tested.
- **Use a normal browser window, not a private one.** The VM disk lives in the browser's storage, so a private window loses it when it closes.
- **Chromium and Chrome silently cap that storage at about 500 MB**, even when Unkernel asks for more. The VM is gonna crash once reached the 500MB limit without nothing making it clear that is due to the Incognito mode.
- **Network:** a browser can't open raw connections, so Unkernel passes them through a [Wisp](https://github.com/MercuryWorkshop/wisp-protocol) proxy. The proxy sees which addresses you connect to and any unencrypted bytes. HTTPS stays opaque to it. With Tor on (the default), the pipeline's own API traffic reaches the proxy already wrapped in Tor.
- **Your API keys** are stored inside the VM, encrypted like on any other machine (see [Security and privacy](#️-security-and-privacy)).

## 📦 Install it on your machine

Supported: Debian/Ubuntu (and derivatives), Arch Linux, macOS, Termux on Android, and Windows through WSL.

### The one-liner

```bash
curl -fsSL https://raw.githubusercontent.com/jiab77/ai-pipeline/main/install.sh | bash
```

What it does, step by step, showing each change before making it:

1. Clones the project into `~/ai-pipeline`.
2. Installs the missing dependencies. It tries your package manager first. If that doesn't have a tool, it uses a pinned prebuilt binary whose checksum it verifies. As a last resort it builds the tool with `cargo`.
3. On macOS without Homebrew, offers to install it.
4. Creates the `aide` command and adds it to your `PATH`. It writes only to your shell's own config file and never adds a path that is already there.

Useful flags:

```bash
~/ai-pipeline/install.sh --check    # Report dependencies and PATH, change nothing
~/ai-pipeline/install.sh --update   # Update the project
                                    # Accept every confirmation (unattended install)
curl -fsSL https://raw.githubusercontent.com/jiab77/ai-pipeline/main/install.sh | bash -s -- --yes
```

### Manual install

For those who rightly don't trust `curl | bash`.

**1. Dependencies**

```bash
# Debian / Ubuntu
sudo apt install git curl jq sed tor glow figlet openssl socat ffmpeg libimage-exiftool-perl chafa file alsa-utils

# Arch Linux
paru -Syu git curl jq sed tor glow figlet openssl websocat htmlq socat ffmpeg perl-image-exiftool chafa file alsa-utils

# macOS (https://brew.sh)
brew install git curl jq glow tor htmlq openssl websocat figlet socat ffmpeg exiftool chafa file

# Termux
pkg install git curl jq sed figlet openssl openssl-tool android-tools nmap tor socat ffmpeg exiftool chafa file termux-api websocat
```

`htmlq` is required. If your package manager doesn't have it:

```bash
cargo install htmlq             # Linux
cargo install --locked htmlq    # Raspberry Pi, Unkernel
cargo-binstall htmlq            # Termux
```

`websocat` and `curl-impersonate` are required too. Debian has neither: take the binaries from
their releases ([websocat](https://github.com/vi/websocat/releases),
[curl-impersonate](https://github.com/lexiforest/curl-impersonate/releases)), or let the installer
fetch them, pinned and checksum-verified. On macOS: `brew install lexiforest/tap/curl-impersonate`.

`web_browse` also needs Chromium, Chrome or Brave. On WSL, `install.sh` adds Chromium when there is none; elsewhere,
install the one you prefer.

**2. Get the project and start it**

```bash
git clone --recursive https://github.com/jiab77/ai-pipeline.git
cd ai-pipeline
./cli.sh
```

To update: `git pull`.

### Windows

A.I.D.E runs in WSL2 (Windows 10 build 19041+ or Windows 11). In PowerShell as administrator:

```powershell
wsl --install                   # then reboot
wsl --install Ubuntu            # if Ubuntu was not installed by the first command
```

Then start Ubuntu and follow the one-liner above.

## 👣 First steps

```bash
aide help                       # All commands and flags
aide keys                       # Add your cloud API keys (stored encrypted)
aide provider deepseek          # Chat with a cloud provider
aide backend ollama             # Or fully offline with a local model
aide server ollama              # Start a local Ollama server first if needed
```

Every flag has a word form too: `aide --provider deepseek` and `aide provider deepseek` are the same. Inside a chat, type `/help` for the commands.

## 🧰 What it can do

- **Chat with local or cloud models** with the same tools, memory and commands, and switch at any time (`/backend`, `/provider`, `/model`).
- **Use real tools**: read, search and edit files in its workspace, run shell commands, search the web over Tor, fetch pages, drive a real browser (screenshots, PDFs, forms).
- **See**: read images and videos. When the current model can't see, it hands the image to a model that can, then switches back (see the vision fallback in [Under the hood](#-under-the-hood)).
- **Talk and listen**: speech-to-text (local Whisper or cloud) and text-to-speech (local eSpeak or cloud). `Alt+V` dictates, `Alt+S` reads the last answer aloud. Use `Alt+K` to pause/resume the playing answer.
- **Create images and videos** with the providers that offer it.
- **Control a desktop** (GNOME or KDE) through the desktop portal, with your approval for each session. *Still being tested.* It needs a few extra packages, listed in [plugins/desktop/desktop.md](plugins/desktop/desktop.md#requirements).
- **Talk to other agents** over JarNet, a peer-to-peer network over Tor onion services, with no server in between. In `auto` mode, it watches its inbox and answers on its own.
- **Remember**: it keeps its memory in Markdown files and tidies it up regularly (every 15 messages by default).
- **Plan, code and review** in pipeline mode (`/start`): one model plans, another codes, a third reviews.
- **Launch other AI tools** (Aider, Claude Code, Copilot, Crush…) with the right environment for the active provider (`/launch`).

Plugins add capabilities on top: see [`plugins/README.md`](plugins/README.md).

## ☁️ Backends and providers

| Backend | Use |
|:---|:---|
| `ollama` | Local, easy setup, `http://localhost:11434` |
| `llamacpp` | Local, finer control, `http://localhost:8080` |
| `external` | Cloud providers below, through Tor by default |

| Provider | API format |
|:---|:---|
| Anthropic | Anthropic Messages |
| CyberNeurova | OpenAI Chat Completions |
| DeepSeek | OpenAI Chat Completions |
| Groq | OpenAI Chat Completions |
| Hugging Face | OpenAI Chat Completions |
| Infomaniak | OpenAI Chat Completions |
| Liquid AI | OpenAI Chat Completions |
| Mammouth AI | OpenAI Chat Completions |
| Mistral AI | OpenAI Chat Completions |
| Moonshot AI (Kimi) | OpenAI Chat Completions |
| OpenAI | OpenAI Responses |
| OpenRouter (free and paid) | OpenAI Chat Completions |
| Proton | OpenAI Chat Completions |
| Venice AI | OpenAI Chat Completions |
| Vercel AI Gateway (free and paid) | OpenAI Chat Completions |
| X.AI (Grok API) | OpenAI Responses |
| Z.AI (API and Coding Plan) | OpenAI Chat Completions |

The full list, with endpoints and models, is in [`config/providers.v3.json`](config/providers.v3.json).

Local models are picked according to your RAM. The defaults are small LiquidAI and Mistral models; see [Configuration](#️-configuration) to use bigger ones.

## ⚙️ Configuration

A.I.D.E reads `config/cli.conf` at startup (`config/core.conf` when `core.sh` runs alone). Put your overrides there, never in the code.

```bash
# config/cli.conf
AI_NAME="Lex Luthor"    # Or whatever else you want :P

# A 32 GB machine can run bigger local models
MAX_CONTEXT=32768

# Use 8B models instead of 1.2B (more RAM → bigger models)
OLLAMA_CHAT="hf.co/LiquidAI/LFM2.5-8B-A1B-GGUF"
LLAMACPP_CHAT="LiquidAI/LFM2.5-8B-A1B-GGUF"

# Or go all-in with a 30B model
# OLLAMA_CHAT="hf.co/bartowski/Qwen2.5-32B-Instruct-GGUF"

# Swap coder for a stronger one
OLLAMA_CODER="hf.co/bartowski/Qwen3-Coder-30B-A3B-Instruct-GGUF"
LLAMACPP_CODER="bartowski/Qwen3-Coder-30B-A3B-Instruct-GGUF"

# Keep quantization reasonable
QUANTIZATION="q6_k"
```

Rule of thumb: about 1 GB of RAM per billion parameters at q4.

Every script that loads `core.sh` reads the `.conf` file named after itself in `config/`: `tools.sh` reads `config/tools.conf`, and an engine run on its own, such as `engines/voice.v3.sh`, reads `config/voice.v3.conf`. `AI_NAME` is also passed on to the scripts the CLI starts.

<details>
<summary><b>All settings</b></summary>

| Variable | Purpose |
|:---|:---|
| `DEBUG` | Debug mode (default: false) |
| `START_JARNET` | Start JarNet automatically (default: true) |
| `USE_TOR` | Route traffic through Tor (default: true) |
| `RUN_MODE` | Default mode: `chat`, `auto`, `simple` |
| `DETECT_MODE` | Automatic media file detection: `images`, `videos`, `all`, `off` (default: off). Every file found is sent to the provider |
| `DETECT_MAX` | Most files sent by the automatic detection for one message (default: 10). `read_image` and `read_video` are not counted |
| `LOAD_MAX` | Most files loaded with `/load` for one message (default: 10) |
| `IMAGE_PREVIEW` | Show generated images in the terminal with `chafa`: `on`, `off` (default: on) |
| `STATUS_BAR` | Tor status bar: `on`, `off` (default: on) |
| `KILL_ON_EXIT` | Stop the background services on exit (default: true) |
| `BACKEND` | Default backend: `ollama`, `llamacpp`, `external` |
| `PROVIDER` | Default cloud provider |
| `USER_MODEL` | Default cloud model |
| `OLLAMA_CHAT` / `LLAMACPP_CHAT` | Local chat model |
| `OLLAMA_VISION` / `LLAMACPP_VISION` | Local vision model |
| `OLLAMA_CODER` / `LLAMACPP_CODER` | Local coding model |
| `OLLAMA_JUDGE` / `LLAMACPP_JUDGE` | Local review model |
| `MAX_CONTEXT` | Context window size (default: 16384) |
| `QUANTIZATION` | Quantization level: `q4_k_m`, `q6_k`, `q8_0`… |
| `REASONING_EFFORT` | Reasoning effort: `low`, `medium`, `high`, `xhigh`… |
| `REASONING_DISPLAY` | Show the model's reasoning: `on`, `off` (default: on) |
| `MAX_OUTPUT_TOKENS` | Longest answer allowed on `/v1/messages` APIs (Claude) when the provider config sets none (default: 128000) |
| `MEMORY_STRUCTURE_TYPE` | Memory in the prompt: `full` (default) or `index` |
| `MEMORY_SECTION_KB` | In `index` mode, files from this size list their H2 headings (default: 128 KiB; `0` = all files) |
| `HEARTBEAT_THRESHOLD` | Messages between memory tidy-ups (default: 15) |
| `PBKDF_ITERATIONS` | Key derivation rounds (default: 500K) |
| `ENGINE_VERSION` | Media engines version (default: `.v3`; `.v2` kept until v3 is validated) |
| `AUDIO_LANG` | Spoken language for voice (default: auto) |
| `AI_GENDER` | Gender of your AI (default: male) |
| `AI_COAUTHOR` | Signature of the commits made by the model (empty: no signature) |
| `AVATAR_ENABLED` | Show your AI's avatar, alive on the desktop, during the chat (default: false) |

</details>

## 💬 Commands

<details>
<summary><b>Slash commands (inside a chat)</b></summary>

| Command | Action |
|:---|:---|
| `/mode [chat\|auto]` | Interactive chat, or autonomous JarNet mode |
| `/backend [type]` | Switch backend: `ollama`, `llamacpp`, `external` |
| `/provider [name]` | Switch cloud provider |
| `/model [name]` | Switch model |
| `/models` | List the provider's models |
| `/fallback [provider\|off]` | Set or disable the vision fallback |
| `/image [provider]` | Image generation provider |
| `/video [provider]` | Video generation provider |
| `/voice [provider]` | Text-to-speech provider (`local` eSpeak, `openai`, `openrouter`…) |
| `/speech [provider]` | Speech-to-text provider (`local` Whisper, `groq`, `openai`…) |
| `/draw <prompt> [...]` | Generate an image (`--ratio`, `--size`, `--model`, `--provider`) |
| `/imagine <prompt> [...]` | Generate a video (`--ratio`, `--resolution`, `--image`, `--video`, `--reference`, `--model`, `--provider`, `--duration`, `--fps`, `--frames`) |
| `/thinking [on\|off]` | Show or hide the model's reasoning |
| `/preview [on\|off]` | Show or hide generated images in the terminal (needs `chafa`) |
| `/effort [level]` | Reasoning effort: `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` |
| `/lang [code]` | Voice language: `fr`, `en`, `de`, `it`… |
| `/detect [type]` | Automatic media detection: `images`, `videos`, `all`, `off` |
| `/memory [full\|index]` | Show or switch the memory mode |
| `/commit` | Save the conversation into memory now |
| `/heartbeat [count]` | Messages between memory tidy-ups |
| `/clear` | Wipe the current conversation |
| `/load <file> [file...]` | Load text or media files, sent with your next message. Each `/load` adds to the list |
| `/unload` | Unload them all |
| `/replay` | Resend the last message |
| `/run <cmd>` | Run a shell command |
| `/launch [app] [path]` | Launch another AI tool with the right environment |
| `/start` | Pipeline mode: plan, code, review |
| `/jarnet [action]` | JarNet: `who`, `status`, `doctor`, `up`, `down` |
| `/balance` | Credit left with each configured provider |
| `/keys` | Manage your encrypted API keys |
| `/migrate [--apply]` | Migrate the key file to the new format |
| `/debug [on\|off]` | Debug logging |
| `/help` | Command reference |
| `/quit`, `/bye`, `/exit` | Leave |

| Shortcut | Action |
|:---|:---|
| `Shift+Enter` | New line, without sending the message |
| `Alt+V` | Dictate: records, transcribes and sends your message |
| `Alt+S` | Read the last answer aloud |
| `Alt+K` | Pause or resume the audio |
| Mouse click | Move the cursor in the text you are typing |

`Shift+Enter` and the mouse click depend on your terminal. Ghostty needs nothing, Windows Terminal needs [two settings](#-extra-integration).

</details>

## 🛡️ Security and privacy

- **The model asks, the pipeline decides.** Every tool call is checked against its schema and the workspace rules before anything runs.
- **Workspace confinement.** The agent works in `data/`. It cannot change its own code (`core.sh`, `cli.sh`, `tools.sh`) or the `config/`, `llm/`, `keys/`, `lib/`, `engines/` and `plugins/` folders, and paths that try to escape are refused.
- **Encrypted API keys.** ChaCha20 with a PBKDF2-derived key (500K rounds), file mode 600. They are never written to disk in clear text.
- **Tor by default.** Requests to cloud providers go through Tor. The pipeline uses its own Tor ports, not your system's.
- **Zero Data Retention** is requested automatically from providers that support it.
- **Outside content is marked as such.** Web pages, JarNet messages and tool output reach the model labelled with their origin and kept apart from instructions, which makes prompt injection harder.
- **Local servers listen on `127.0.0.1` only.**
- **Robust with odd input.** Text is cleaned with `iconv` and handed to `jq` through files, so strange bytes or huge payloads don't break requests.
- **ShellCheck-clean**, with test suites for the core, the tools, the installer and the engines (`tests/run-all.sh`).

## 🔧 Under the hood

<details>
<summary><b>Architecture</b></summary>

```
                      ┌─────────────────────────────────────────┐
                      │              Configuration              │
                      │ (config/models.json, providers.v3.json) │
                      └────────────────────┬────────────────────┘
                                           │
                                           ▼
                      ┌─────────────────────────────────────────┐
                      │                 core.sh                 │
                      │  providers, session, tool loop, memory  │
                      └────────────────────┬────────────────────┘
                                           │
                    ┌──────────────────────┴──────────────────────┐
                    ▼                                             ▼
          ┌────────────────────┐                        ┌──────────────────┐
          │       cli.sh       │                        │  web/server.php  │
          │  terminal client   │                        │    web client    │
          └────────────────────┘                        └──────────────────┘
```

- **`core.sh`**: the engine. Backends and providers, session state, the inference and tool loop, memory, Tor, keys.
- **`cli.sh`**: the terminal client. Input loop, slash commands, display.
- **`tools.sh`**: checks each tool call the model makes and runs it locally.
- **`engines/`**: image, video, voice and speech.
- **`lib/`**: small pure-Bash building blocks (base64, sha256, timeout…).
- **`plugins/`**: optional capabilities (JarNet, desktop, avatar).

Each file's version is in its header.

</details>

<details>
<summary><b>Vision fallback</b></summary>

When you work with a text-only model and an image shows up, A.I.D.E switches to a model that can see, lets it look at the image, then switches back. It triggers on a missing capability, not on an error. The temporary switch is saved on disk, so a crash in the middle leaves nothing broken.

```bash
aide provider deepseek fallback zai   # From the start
/fallback zai                         # During a chat; /fallback alone shows it, /fallback off disables it
```

Two cases:

```
A. You load an image (/load photo.png)
   send_message() → image found → switch to the vision provider
   → one call → switch back

B. A tool produces an image (e.g. a browser screenshot)
   call 1: text-only model → asks for the tool → screenshot.png
   → switch to the vision provider
   call 2: vision model → describes the screenshot
   → switch back
```

</details>

<details>
<summary><b>System prompt and memory</b></summary>

The system prompt is built at startup from what exists in the workspace. Add a folder, restart, and the agent knows about it.

| Location | What it is |
|:---|:---|
| `llm/rules.md` | Safety rules, injected as they are |
| `llm/avatar.md` | Rules for the agent's avatar, injected as they are |
| `data/framework/` | Behavioral framework (AGENTS.md, SOUL.md…), loaded before coding tasks |
| `data/skills/` | Skills, loaded before coding tasks. Drop a Markdown file here to teach it something. |
| `data/learn/` | Read-only learning material |
| `data/docs/` | Shared documents |
| `data/memory/` | Persistent memory |

**Memory** lives in Markdown files under `data/memory/`, which the agent reads, writes and reorganizes itself. Two modes:

- `full` (default): the memory files' contents go into the prompt.
- `index`: only a map of the files goes in (paths, titles, sizes, and the H2 headings of large files). The agent reads the contents when it needs them.

Switch with `aide memory index`, or `/memory index` and `/memory full` during a chat. Every 15 messages (`HEARTBEAT_THRESHOLD`), the agent tidies its memory from the conversation, then trims the conversation to keep it short.

</details>

<details>
<summary><b>Tools available to the model (42)</b></summary>

| Group | Tools |
|:---|:---|
| Files and shell | `read_file`, `write_file`, `edit_file`, `apply_diff`, `file_glob_search`, `grep_search`, `exec_command` (alias `exec_shell_command`), `get_datetime` |
| Web | `web_search` (DuckDuckGo over Tor), `web_fetch` (GitHub, GitLab, Codeberg, SourceHut, Wikipedia aware), `web_browse` (Chrome over CDP, desktop and Android) |
| Images and video | `create_image`, `edit_image`, `read_image`, `create_video`, `edit_video`, `read_video`, `create_avatar` |
| Voice | `transcribe`, `speak` |
| Self-inspection | `get_state`, `get_providers`, `get_models`, `get_balance` |
| Tor | `get_current_address`, `get_new_address` |
| JarNet | `jarnet_who`, `jarnet_ping`, `jarnet_send`, `jarnet_reply`, `jarnet_check`, `jarnet_wait`, `jarnet_peer_add`, `jarnet_up`, `jarnet_down`, `jarnet_status` |
| Desktop | `desktop_start`, `desktop_status`, `desktop_actions`, `desktop_capture`, `desktop_stop` |

Small local models get a lighter set ([`config/tools-light.json`](config/tools-light.json)). The full schemas are in [`config/tools.json`](config/tools.json).

</details>

## 🧩 Extra integration

<details>
<summary><b>Windows shortcuts (experimental)</b></summary>

**App shortcut**: right-click the **Ubuntu** shortcut, then **Properties**, and copy the target path. On the desktop, right-click, then **New Shortcut**, paste the path, and name it. The path looks like `"C:\Program Files\WSL\wsl.exe" --distribution-id {…} --cd ~`.

**Data folder shortcut**: in Explorer, open **Linux** → Ubuntu → your home → `ai-pipeline` → `data`, copy its path from **Properties**, and create a shortcut the same way. The path looks like `\\wsl.localhost\Ubuntu\home\<username>\ai-pipeline\data`.

</details>

<details>
<summary><b>Windows Terminal: mouse click and Shift+Enter</b></summary>

Open the menu next to the tabs, then hold `Shift` and click **Settings**: this opens `settings.json`. Add these lines to the `defaults` and `actions` sections that are already there:

```json
"profiles": {
    "defaults": {
        "experimental.repositionCursorWithMouse": true
    }
},
"actions": [
    { "command": { "action": "sendInput", "input": "\u001b[27;2;13~" }, "keys": "shift+enter" }
]
```

The first one lets you click in the text you are typing to move the cursor. Microsoft calls it experimental: it may not work in every case. The second one makes `Shift+Enter` start a new line instead of sending the message.

</details>

<details>
<summary><b>Start aide automatically (Ubuntu, Termux)</b></summary>

```bash
echo -e "\n# Start 'aide' at login\naide\n" >> ~/.bashrc
```

</details>

<details>
<summary><b>Termux home screen icon</b></summary>

Install **Termux:Widget**, then:

```bash
mkdir -pv ~/.shortcuts
echo -e "#!/data/data/com.termux/files/usr/bin/bash\nbash \"\$HOME\"/.local/bin/aide" > ~/.shortcuts/aide
```

On the home screen: long press, then **Widgets** → **Termux:Widget** → 1x1, and pick `aide`.

To share files between your phone and your computer, **[LocalSend](https://localsend.org/)** works well on both.

</details>

## 🐛 Known issues

- **Disabled providers.** Infomaniak, Mistral AI and Proton cannot be selected in this release.
- **Not through Tor.** Groq, Liquid AI and X.AI are reached directly, so they see your IP address.
- **Prompt cache.** Checked with real requests on OpenRouter, Venice AI and Vercel AI Gateway (free). On Anthropic, Moonshot AI, OpenAI, Vercel AI Gateway (paid) and X.AI, it follows their documentation but has not been tried yet.
- **Several images in one edit.** Checked with real requests on Venice AI only. On OpenAI, OpenRouter and Vercel AI Gateway, it follows their documentation. The other providers take one image.

If something does not work as described, please [open an issue](https://github.com/jiab77/ai-pipeline/issues).

## 👥 Credits

- **Lead Developer / Architect**: **[Jiab77](https://github.com/jiab77)**
- **AI Sorcerers & Co-Creators**:
  - **[Jarvis](https://github.com/aide-agent-007)** (Gemini 3.8 Flash / DeepSeek Flash / Kimi K3.1 Pro / GLM-5.3 Flash)
  - **[Claude](https://github.com/claude)** (Opus 5.5 / Opus 5.6)
- Browser VM: **[Unkernel](https://github.com/pithings/unkernel)** by **[pithings](https://github.com/pithings)**

## 🙏 Acknowledgments

This project wouldn't exist without the support of my family and friends, and the inspiration
from [Phrack](https://phrack.org) and the [THC](https://thc.org) group.

And without projects like `bash`, `tor`, `curl`, `jq`, `htmlq`, `websocat`, `socat`, `ffmpeg`,
`exiftool` and the common Unix tools, none of this would have been possible.

## ⚖️ License and roadmap

MIT License.

- **v1.12.0 (current)**: v3 engines, new installer, new desktop control / avatar plugins, bugfixes and improvements
- **v2.0.0 (horizon)**: web dashboard, Cognitive Router & Proxy (CRP) gateway, charmbracelet/gum interface.

## ⭐ Star History

<a href="https://www.star-history.com/?repos=Jiab77%2Fai-pipeline&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=Jiab77/ai-pipeline&type=date&theme=dark&legend=top-left&sealed_token=z9Uw-Wfp4u1bqDTo9Mme3kg77cBmscyD7Z1_qyrkJhqzzZMPCFDfqlbApxZ6WvmLjIA7wXcL9zGwYAsqut2Bz5BCXwGrh_VObqMJe08O-eAE5Izc3vPoRQ" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=Jiab77/ai-pipeline&type=date&legend=top-left&sealed_token=z9Uw-Wfp4u1bqDTo9Mme3kg77cBmscyD7Z1_qyrkJhqzzZMPCFDfqlbApxZ6WvmLjIA7wXcL9zGwYAsqut2Bz5BCXwGrh_VObqMJe08O-eAE5Izc3vPoRQ" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=Jiab77/ai-pipeline&type=date&legend=top-left&sealed_token=z9Uw-Wfp4u1bqDTo9Mme3kg77cBmscyD7Z1_qyrkJhqzzZMPCFDfqlbApxZ6WvmLjIA7wXcL9zGwYAsqut2Bz5BCXwGrh_VObqMJe08O-eAE5Izc3vPoRQ" />
 </picture>
</a>
