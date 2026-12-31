#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034,SC2001,SC2094
# ==============================================================================
# core.sh — Core orchestration and provider runtime
# ==============================================================================
# Provides configuration, session state, provider transports, inference and
# tool-calling loops, persistent memory integration, and shared helpers.
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 1.12.0
# ==============================================================================

# Idempotent sourcing guard — allow safe re-sourcing (composition root pattern)
[[ -n "${CORE_SH_LOADED:-}" ]] && return 0
CORE_SH_LOADED=1

# Options
[[ -e $HOME/.debug ]] && set -x
set -o pipefail

# -----------------------------------------------------------------------------
# Core Configurations & Environment Discovery
# -----------------------------------------------------------------------------

# Defaults
DEFAULT_TERM_WIDTH=80

# Core Run Modes & Fallbacks
RUN_MODE="${RUN_MODE:-simple}"
SERVER_MODE="${SERVER_MODE:-web}"
BACKEND="${BACKEND:-external}"

# Providers
PROVIDER="${PROVIDER:-proton}"
PROVIDER_API_KEY=""
PROVIDER_KEY_OWNER=""   # Provider whose keyring key is cached in PROVIDER_API_KEY (empty = no cache)

# Memory
MEMORY_TYPE="${MEMORY_TYPE:-markdown}"
MEMORY_STRUCTURE_TYPE="${MEMORY_STRUCTURE_TYPE:-full}"
MEMORY_SECTION_KB="${MEMORY_SECTION_KB:-128}"
HEARTBEAT_THRESHOLD=15

# Settings
DETECT_MODE="${DETECT_MODE:-off}"                                   # Visual feedback auto-detection (images|videos|all|off)
DETECT_MAX="${DETECT_MAX:-10}"                                      # Most files sent by the auto-detection for one message
REASONING_EFFORT_LEVELS=(none minimal low medium high xhigh max)    # Reasoning effort levels accepted by /effort and --effort, lowest first
REASONING_EFFORT="${REASONING_EFFORT:-medium}"                      # Set default reasoning effort (none|minimal|low|medium|high|xhigh|max)
REASONING_DISPLAY="${REASONING_DISPLAY:-on}"                        # Set default reasoning display (on|off)
export IMAGE_PREVIEW="${IMAGE_PREVIEW:-on}"                         # Show generated images in the terminal with chafa (on|off); exported so tools.sh honors it
STATUS_BAR="${STATUS_BAR:-on}"                                      # Set Tor status bar display (on|off)
MAX_OUTPUT_TOKENS="${MAX_OUTPUT_TOKENS:-128000}"
ENGINE_VERSION="${ENGINE_VERSION:-.v3}"                             # Select engine version
AUDIO_LANG="${AUDIO_LANG:-auto}"                                    # Set default audio language
START_JARNET="${START_JARNET:-true}"                                # Start JarNet service by default
KILL_ON_EXIT="${KILL_ON_EXIT:-true}"                                # Kill background services on exit

# Web
USER_AGENT="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/153.0.0.0 Safari/537.36"

# Options
DEBUG="${DEBUG:-false}"               # Enable / Disable debug mode
export USE_TOR="${USE_TOR:-true}"     # Master switch: start Tor (and JarNet) and allow per-provider Tor routing ("tor" field); exported so tools.sh and engines honor --no-tor
USE_TOOLS=true                        # Enable / Disable tool calling capabilities
USE_ANIMATE=true                      # Enable / Disable 'Thinking...' animation spinner
PULL_MODELS=false                     # Enable / Disable initial models pulling
VISION_ENABLED=true                   # Enable vision for all cloud providers models
IMAGE_ENABLED=false                   # Enable image generation for the active provider
VIDEO_ENABLED=false                   # Enable video generation for the active provider
VOICE_ENABLED=false                   # Enable voice generation for the active provider
SPEECH_ENABLED=false                  # Enable speech capture for the active provider
ZDR_ENFORCED=false                    # Enforce Zero Data Retention for all cloud providers
ZDR_REQUESTED=""                      # Human's own ZDR choice (--zdr / config file), captured at the first provider setup

# Debug override
[[ -e $HOME/.debug ]] && DEBUG=true

# Self-Discovery Paths (Dynamic Sandbox & Root Mounting)
AIDE_ROOT="${AIDE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
DATA_STORE="${AIDE_DATA_DIR:-${AIDE_ROOT}/data}"
CONFIG_DIR="${AIDE_CONF_DIR:-${AIDE_ROOT}/config}"
KEYS_DIR="${AIDE_KEYS_DIR:-${AIDE_ROOT}/keys}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="$(pwd -P)"   # Folder the pipeline was launched from (physical: "../" climbs from there)

# Tracability
LEDGER_FILE="${DATA_STORE}/ledger.jsonl"   # Action ledger (lib/history.sh): a pipeline log for tools.sh too
LEDGER_SIZE="${AIDE_LEDGER_SIZE:-20}"      # Actions shown to the model before each message (0 = off)

# Internals
SCRIPT_FILE="${0##*/}"
SCRIPT_NAME="${SCRIPT_FILE%.*}"
AVATAR_DIR="${DATA_STORE}/avatar"
MEMORY_DIR="${DATA_STORE}/memory"
MODELS_DIR="${AIDE_ROOT}/models"
LLM_DIR="${AIDE_ROOT}/llm"
LIB_DIR="${SCRIPT_DIR}/lib"
ENG_DIR="${SCRIPT_DIR}/engines"
PLUG_DIR="${SCRIPT_DIR}/plugins"
WEB_SERVER="${AIDE_ROOT}/web/server.php"
SCRIPT_CONFIG="${CONFIG_DIR}/${SCRIPT_NAME}.conf"
MODELS_CONFIG="${CONFIG_DIR}/models.json"
LUMO_TOOLS="${CONFIG_DIR}/tools-lumo.json"
VERCEL_FREE_MODELS="${CONFIG_DIR}/vercel-free-models.json"
PROVIDERS_CONFIG="${PROVIDERS_CONFIG:-${CONFIG_DIR}/providers${ENGINE_VERSION}.json}"
STATE_FILE="${CONFIG_DIR}/state.json"
MESSAGES_FILE="${DATA_STORE}/messages.json"
CORE_ENGINES=("image" "video" "voice" "speech")
CORE_HANDLERS=(
  "tools"               # TBD
  "image"               # TBD
  "video"               # TBD
  "voice"               # TBD
  "speech"              # TBD
  "jarnet"              # TBD
  "avatar"              # For testing only -- goal is to be loaded by 'core.sh' or 'cli.sh' like 'CORE_HANDLERS+=("avatar")'
)
LIB_DEPS=(              # Orders matter!
  "helpers"             # Global helpers
  "ui"                  # UI
  "animate"             # Animation
  "nightmare"           # Nightmare obfuscation
  "base64"              # Base64 encoding
  "sha256"              # SHA256 hashing
  "timeout"             # Timeout helper
  "tag"                 # Device tag
  "keychest"            # Key chest management
  "clients"             # Tor proxy endpoints for each client
  "tor"                 # Tor routing helpers
  "jarnet"              # JarNet helpers
  "avatar"              # AI avatar helpers
  "media"               # media helpers
  "memory"              # LLM memory management
  "history"             # LLM history management
  "backend"             # LLM backend management
  "statusbar"           # LLM / Tor traffic status bar
  "apps"                # External managed apps
)
BIN_DEPS=("curl" "awk" "sed" "openssl" "jq" "htmlq" "websocat" "grep" "cut" "tr" "printf")
BIN_DEPS_MOBILE=("${BIN_DEPS[@]}" "adb")
BIN_FIGLET=$(command -v figlet 2>/dev/null)
BIN_TOR=$(command -v tor 2>/dev/null)
TOR_CONFIG="${CONFIG_DIR}/torrc"
IS_MEDIA=false

# Keys
MASTER_KEY_FILE="${KEYS_DIR}/key.dat"
KEYRING_CIPHER=""
KEYRING_PBKDF2=1
PBKDF_ITERATIONS=500000
CREDENTIALS="${HOME}/.creds"

# Sovereign Personality & Identity
AVATAR_ENABLED="${AVATAR_ENABLED:-false}"
AVATAR_NAME="${AVATAR_NAME:-shell}"
AVATAR_WALK="${AVATAR_WALK:-true}"
AI_NAME="${AI_NAME:-A.I.D.E}"
AI_COAUTHOR="${AI_COAUTHOR-A.I.D.E <373731980+aide-agent-007@users.noreply.github.com>}"   # Signs the commits made by the model (empty: no signature)
AI_GENDER="${AI_GENDER:-male}"
AI_AVATAR="${LLM_DIR}/avatar.md"
AI_RULES="${LLM_DIR}/rules.md"

# Local Computing Controls
QUANTIZATION="q8_0"   # Target quantization for resource-frugal models
MIN_CONTEXT=256
MAX_CONTEXT=16384
MAX_BATCH_SIZE=1024
MAX_TIMEOUT=1200

# Metadata Attributions
ATTRIBUTION_REFERER="https://github.com/jiab77/ai-pipeline"
ATTRIBUTION_TITLE="Minimalist Experimental AI Pipeline"
ATTRIBUTION_CATEGORIES="cli-agent,cloud-agent"

# Whisper.cpp Default Allocations
WHISPER_CPP_API_SRV="http://localhost:8081"
WHISPER_CPP_API_URL="${WHISPER_CPP_API_SRV}/inference"
WHISPER_CPP_BASE_MODEL="ggml-base-q5_1.bin"
WHISPER_CPP_SMALL_MODEL="ggml-small-q5_1.bin"
WHISPER_CPP_CACHE="${MODELS_DIR}/whisper.cpp"
WHISPER_CPP_MODEL="${WHISPER_CPP_MODEL:-${WHISPER_CPP_CACHE}/${WHISPER_CPP_SMALL_MODEL}}"

# Llama.cpp Default Allocations
LLAMA_CPP_API_SRV="http://localhost:8080"
LLAMA_CPP_API_URL="${LLAMA_CPP_API_SRV}/v1/chat/completions"
LLAMA_CPP_CHAT="LiquidAI/LFM3-1.7B-GGUF"
LLAMA_CPP_CHAT_BIG="LiquidAI/LFM3-Omni-2B-GGUF"
LLAMA_CPP_AUDIO="LiquidAI/LFM3-Audio-2B-GGUF"
LLAMA_CPP_VISION="LiquidAI/LFM3-VL-2B-GGUF"
LLAMA_CPP_ROUTER="LiquidAI/d1-Omni-2B-GGUF"
LLAMA_CPP_ARCHITECT="LiquidAI/LFM3-1.7B-GGUF"
LLAMA_CPP_CODER="ggml-org/Ministral-3-3B-Reasoning-2512-GGUF"
LLAMA_CPP_JUDGE="ggml-org/Ministral-3-3B-Reasoning-2512-GGUF"
LLAMA_CPP_CACHE="${MODELS_DIR}/llama.cpp"

# Ollama Default Allocations
OLLAMA_API_SRV="http://localhost:11434"
OLLAMA_API_URL="${OLLAMA_API_SRV}/v1/chat/completions"
OLLAMA_CHAT="hf.co/${LLAMA_CPP_CHAT}"
OLLAMA_CHAT_BIG="hf.co/${LLAMA_CPP_CHAT_BIG}"
OLLAMA_AUDIO="hf.co/${LLAMA_CPP_AUDIO}"
OLLAMA_VISION="hf.co/${LLAMA_CPP_VISION}"
OLLAMA_ROUTER="hf.co/${LLAMA_CPP_ROUTER}"
OLLAMA_ARCHITECT="hf.co/${LLAMA_CPP_ARCHITECT}"
OLLAMA_CODER="hf.co/${LLAMA_CPP_CODER}"
OLLAMA_JUDGE="hf.co/${LLAMA_CPP_JUDGE}"
OLLAMA_CACHE="${MODELS_DIR}/ollama"

# -----------------------------------------------------------------------------
# High-Fidelity Terminal Formatting & Styles
# -----------------------------------------------------------------------------

# ANSI Styles
ANSI_RESET="[0m"
ANSI_BOLD="[1m"
ANSI_DIM="[2m"
ANSI_ITALIC="[3m"
ANSI_UNDERLINE="[4m"

# Foreground High-Intensity Colors
CLR_B_BLACK="[90m"
CLR_B_RED="[91m"
CLR_B_GREEN="[92m"
CLR_B_YELLOW="[93m"
CLR_B_BLUE="[94m"
CLR_B_MAGENTA="[95m"
CLR_B_CYAN="[96m"
CLR_B_WHITE="[97m"

# Standard Foreground Colors
CLR_BLACK="[30m"
CLR_RED="[31m"
CLR_GREEN="[32m"
CLR_YELLOW="[33m"
CLR_BLUE="[34m"
CLR_MAGENTA="[35m"
CLR_CYAN="[36m"
CLR_WHITE="[37m"
CLR_DIM="$ANSI_DIM"

# Emojis & Icons
ICON_INFO="ℹ️ "
ICON_SUCCESS="✅"
ICON_WARNING="⚠️ "
ICON_ERROR="❌"
ICON_TOOL="⚙️ "
ICON_THINK="💬"
ICON_BRAIN="🧠"
ICON_IMAGE="🎨"
ICON_WAIT="⏳"
ICON_MAIL="📬"
ICON_SEND="📡"
ICON_MIC="🎙️ "
ICON_SPEAKER="🔊"
ICON_CODER="💻"
ICON_JUDGE="⚖️ "
ICON_ARCHITECT="🏛️ "
ICON_REASONING="💭"
ICON_INTENT="🔍"
ICON_DEBUG="🔍"
ICON_USER="👤 "
ICON_AI="🤖"

# -----------------------------------------------------------------------------
# Cleanups & Process Resets
# -----------------------------------------------------------------------------

cleanup_the_mess() {
  # Remove 'AUTH_TAG' from environment
  unset AUTH_TAG

  # Restore Segfault experience on exit
  unset NOCOLOR

  # Remove temporary files
  rm -f "$TEMP_MEMORY_SYSTEM" \
        "$TEMP_MEMORY_USER" \
        "$TEMP_BASE64_OUTPUT" \
        "$TEMP_MEDIA_PARTS" \
        "$TEMP_TOOLS_OUTPUT" \
        "$TEMP_TOOLS_HISTORY" \
        "$TEMP_PAYLOAD_ASSISTANT" \
        "$TEMP_PAYLOAD_ASSISTANT_HISTORY" \
        "$TEMP_PAYLOAD_MESSAGES" \
        "$TEMP_PAYLOAD_SYSTEM" \
        "$TEMP_PAYLOAD_USER" \
        "$TEMP_STATE_FILE" \
        "$INFOMANIAK_PID_FILE" \
        "$TOR_LOG" \
        "$TOOLS_OUTPUT" \
        "${TOOLS_OUTPUT}.safe" \
        "${TOOLS_OUTPUT}.clean"

  # Kill running background services
  if [[ $KILL_ON_EXIT == true ]]; then
    # Closing a paused sound
    [[ $(type -t voice_stop_paused) == function ]] && voice_stop_paused

    # Closing the AI avatar, only when this session started it
    [[ $AVATAR_STARTED == true ]] && "$AVATAR_HANDLER" stop &>/dev/null

    # Killing JarNet service
    [[ -x $NET_HANDLER ]] && "$NET_HANDLER" down &>/dev/null

    # Killing Tor service on exit
    kill_tor_svc

    # Closing the browser session (desktop browser / mobile agent tab) started by
    # web_browse -- BEFORE the ADB link: closing the mobile tab goes through the forward
    stop_web_browse

    # Closing the local ADB link (wireless debugging) opened for mobile browsing
    disconnect_local_adb
  fi
}

# -----------------------------------------------------------------------------
# Core Functions
# -----------------------------------------------------------------------------

# Logging Helpers
log() { echo -e "$*" >&2; }
log_section() {
  local title="$1"
  local clr="${2:-$CLR_B_CYAN}"
  local width ; width=$(get_term_width)
  local line_width=$((width - 1))
  local line_char
  printf -v line_char "%*s" "$line_width" ""
  log "\n${clr}┌──[ ${ANSI_BOLD}${CLR_B_WHITE}${title}${ANSI_RESET}${clr} ]${ANSI_RESET}"
  log "${clr}└${line_char// /─}${ANSI_RESET}"
}
log_info() { log "${CLR_B_CYAN}${ICON_INFO}${ANSI_RESET} ${CLR_B_WHITE}$*${ANSI_RESET}"; }
log_success() { log "${CLR_B_GREEN}${ICON_SUCCESS}${ANSI_RESET} ${CLR_B_GREEN}$*${ANSI_RESET}"; }
log_warn() { log "${CLR_B_YELLOW}${ICON_WARNING}${ANSI_RESET} ${CLR_B_YELLOW}$*${ANSI_RESET}"; }
log_error() { log "${CLR_B_RED}${ICON_ERROR}${ANSI_RESET} ${CLR_B_RED}[ERROR] $*${ANSI_RESET}"; }
log_brain() { log "${CLR_B_MAGENTA}${ICON_BRAIN}${ANSI_RESET} ${CLR_B_MAGENTA}$*${ANSI_RESET}"; }
log_image() { log "${CLR_B_MAGENTA}${ICON_IMAGE}${ANSI_RESET} ${CLR_B_WHITE}$*${ANSI_RESET}"; }
log_step() { log " ${CLR_B_MAGENTA}➜${ANSI_RESET} ${ANSI_BOLD}${CLR_B_WHITE}$*${ANSI_RESET}"; }
log_debug() {
  if [[ -e $HOME/.debug || "$DEBUG" == "true" ]]; then
    log "\n${CLR_B_BLACK}${ICON_DEBUG} [DEBUG] $*${ANSI_RESET}"
  fi
}

# Log and exit helper
error() {
  log_error "$*"
  exit 255
}

# Contextual Headers
show_user_header() { log "\n$(draw_header "${CLR_B_GREEN}${ICON_USER} User " "─" "${CLR_B_BLACK}")\n"; }
show_ai_header() { log "\n$(draw_header "${CLR_B_CYAN}${ICON_AI} ${AI_NAME} " "─" "${CLR_B_BLACK}")\n"; }
show_thinking_header() { log "\n$(draw_header "${CLR_B_MAGENTA}${ICON_REASONING} Thinking " "─" "${CLR_B_BLACK}")\n"; }
show_tool_header() {
  local count="$1"
  local name="$2"
  local args="$3"
  log "\n$(draw_header "${CLR_B_YELLOW}${ICON_TOOL} Tool Call #${count} " "─" "${CLR_B_BLACK}")"
  log "   ${CLR_B_YELLOW}Identifier :${ANSI_RESET} ${CLR_B_WHITE}${name}${ANSI_RESET}"
  log "   ${CLR_B_YELLOW}Arguments  :${ANSI_RESET} ${CLR_DIM}${args}${ANSI_RESET}"
  log "${CLR_B_BLACK}$(draw_line "─" "$(get_term_width)")${ANSI_RESET}\n"
}

# Define core handlers
set_core_handlers() {
  local h
  for h in "${CORE_HANDLERS[@]}"; do
    case $h in
       tools) TOOLS_HANDLER="${SCRIPT_DIR}/tools.sh" ;;
       image) IMG_HANDLER="${ENG_DIR}/image${ENGINE_VERSION}.sh" ;;
       video) VID_HANDLER="${ENG_DIR}/video${ENGINE_VERSION}.sh" ;;
       voice) VOC_HANDLER="${ENG_DIR}/voice${ENGINE_VERSION}.sh" ;;
      speech) SPE_HANDLER="${ENG_DIR}/speech${ENGINE_VERSION}.sh" ;;
      jarnet) NET_HANDLER="${PLUG_DIR}/jarnet/jarnet.sh" ;;
      avatar) AVATAR_HANDLER="${PLUG_DIR}/avatar/avatar.sh" ;;
           *) error "Unknown handler defined: $h" ;;
    esac
  done
}

# Load required engines
load_engines() {
  local total_engines=0
  local found_engines=0
  local missing_engines=0
  local missing_engines_str=""
  total_engines="${#CORE_ENGINES[@]}"
  local e
  for e in "${CORE_ENGINES[@]}"; do
    if [[ -r "${ENG_DIR}/${e}${ENGINE_VERSION}.sh" && -s "${ENG_DIR}/${e}${ENGINE_VERSION}.sh" ]]; then
      # shellcheck source=/dev/null
      source "${ENG_DIR}/${e}${ENGINE_VERSION}.sh" || error "Failed to load '$e' engine."
      ((found_engines++))
    else
      [[ $missing_engines -ne 0 ]] && missing_engines_str+=", "
      missing_engines_str+="$e"
      ((missing_engines++))
    fi
  done
  if [[ $found_engines -ne $total_engines ]]; then
    error "Missing engines: $missing_engines_str"
  fi
}

# Load required libraries
load_libs() {
  local total_libs=0
  local found_libs=0
  local missing_libs=0
  local missing_libs_str=""
  total_libs="${#LIB_DEPS[@]}"
  local d
  for d in "${LIB_DEPS[@]}"; do
    if [[ -r "${LIB_DIR}/${d}.sh" && -s "${LIB_DIR}/${d}.sh" ]]; then
      # shellcheck source=/dev/null
      source "${LIB_DIR}/${d}.sh" || error "Failed to load '$d' library."
      ((found_libs++))
    else
      [[ $missing_libs -ne 0 ]] && missing_libs_str+=", "
      missing_libs_str+="$d"
      ((missing_libs++))
    fi
  done
  if [[ $found_libs -ne $total_libs ]]; then
    error "Missing libraries: $missing_libs_str"
  fi
}

# Make sure all required dependencies are installed
check_deps() {
  local -a all_deps ; all_deps=()
  local total_deps=0
  local found_deps=0
  local missing_deps=0
  local missing_deps_str=""
  if is_termux; then
    all_deps=("${BIN_DEPS_MOBILE[@]}")
  else
    all_deps=("${BIN_DEPS[@]}")
  fi
  total_deps="${#all_deps[@]}"
  local d
  for d in "${all_deps[@]}"; do
    if [[ -n $(command -v "$d" 2>/dev/null) ]]; then
      ((found_deps++))
    else
      [[ $missing_deps -ne 0 ]] && missing_deps_str+=", "
      missing_deps_str+="$d"
      ((missing_deps++))
    fi
  done
  if [[ $found_deps -ne $total_deps ]]; then
    error "Please install missing binaries: $missing_deps_str"
  fi
}

# -----------------------------------------------------------------------------
# System helpers
# -----------------------------------------------------------------------------

is_macos() { [[ "$(uname -s)" == "Darwin" ]]; }

is_wsl() {
  [[ -n "${WSL_DISTRO_NAME:-}" ]] && return 0
  [[ -r /proc/sys/kernel/osrelease && $(</proc/sys/kernel/osrelease) == *[Mm]icrosoft* ]]
}

is_termux() {
  [[ -n "${TERMUX_VERSION:-}" ]] && return 0
  [[ -d "/data/data/com.termux" ]] && return 0
  return 1
}

get_datetime() {
  date '+%Y-%m-%d %H:%M:%S'
}

get_self_path() {
  local file_path
  [[ -n "${BASH_SOURCE[0]}" ]] && file_path="${BASH_SOURCE[0]}"
  [[ -z $file_path ]] && file_path="$0"
  if [[ -n "$file_path" ]]; then
    echo -n "$file_path"
  else
    error "Could not retrieve self path."
  fi
}

get_self_version() {
  local file_path ; file_path="$(get_self_path)"
  if [[ -n $(command -v awk 2>/dev/null) ]]; then
    grep -m1 "# Version" "$file_path" | awk '{ print $3 }'
  else
    grep -m1 "# Version" "$file_path" | cut -d" " -f3
  fi
}

create_local_data_store() {
  mkdir -p "$DATA_STORE"
  mkdir -p "$MEMORY_DIR"
  mkdir -p "$AVATAR_DIR"
}

create_local_model_cache() {
  mkdir -p "$OLLAMA_CACHE"
  mkdir -p "$LLAMA_CPP_CACHE"
  mkdir -p "$WHISPER_CPP_CACHE"
}

load_config_file() {
  # shellcheck source=/dev/null
  [[ -r $SCRIPT_CONFIG ]] && source "$SCRIPT_CONFIG"
}

# Ensure proper parsing and reconstruction of valid API URLs without process forking (pure Bash)
set_listen_interface() {
  if [[ -n $LISTEN_ADDR_PORT ]]; then
    if [[ $LISTEN_ADDR_PORT == *:* ]]; then
      # Full format 'host:port'
      LISTEN_HOST="${LISTEN_ADDR_PORT%%:*}"
      LISTEN_PORT="${LISTEN_ADDR_PORT##*:}"
    elif [[ $LISTEN_ADDR_PORT =~ ^[0-9]+$ ]]; then
      # Port only (e.g., 8080) -> fallback host to localhost
      LISTEN_HOST=""
      LISTEN_PORT="$LISTEN_ADDR_PORT"
    else
      # Host only (e.g., 127.0.0.1 or localhost) -> fallback to default ports
      LISTEN_HOST="$LISTEN_ADDR_PORT"
      LISTEN_PORT=""
    fi

    # Smart reconstruction of client API URLs for curl
    if [[ -n $LISTEN_HOST && -n $LISTEN_PORT ]]; then
      LLAMA_CPP_API_SRV="http://${LISTEN_HOST}:${LISTEN_PORT}"
      WHISPER_CPP_API_SRV="http://${LISTEN_HOST}:${LISTEN_PORT}"
      OLLAMA_API_SRV="http://${LISTEN_HOST}:${LISTEN_PORT}"
    elif [[ -n $LISTEN_PORT ]]; then
      # Specific port, fallback client host to localhost
      LLAMA_CPP_API_SRV="http://127.0.0.1:${LISTEN_PORT}"
      WHISPER_CPP_API_SRV="http://127.0.0.1:${LISTEN_PORT}"
      OLLAMA_API_SRV="http://127.0.0.1:${LISTEN_PORT}"
    elif [[ -n $LISTEN_HOST ]]; then
      # Specific host, apply backend default ports
      if [[ -n $(command -v llama) ]]; then
        LLAMA_CPP_API_SRV="http://${LISTEN_HOST}:9931"
      else
        LLAMA_CPP_API_SRV="http://${LISTEN_HOST}:8080"
      fi
      WHISPER_CPP_API_SRV="http://${LISTEN_HOST}:8081"
      OLLAMA_API_SRV="http://${LISTEN_HOST}:11434"
    fi

    # The client URLs were built from the default servers at load time: rebuild them
    WHISPER_CPP_API_URL="${WHISPER_CPP_API_SRV}/inference"
    LLAMA_CPP_API_URL="${LLAMA_CPP_API_SRV}/v1/chat/completions"
    OLLAMA_API_URL="${OLLAMA_API_SRV}/v1/chat/completions"
  fi
  return 0
}

set_temp_dir() {
  # shellcheck disable="SC2153"
  local base
  if is_termux; then
    base="${TMPDIR:-${PREFIX}/tmp}"
  else
    base="${TMPDIR:-/tmp}"
  fi

  # Private per-user directory (2026-12-16): the temp files hold the whole context
  # (system prompt, memory, conversation) under FIXED names. In a shared /tmp they
  # were readable by every user (644) and open to symlink planting. Exported, so
  # every child (tools.sh, engines, web-browse) inherits it; the fixed name keeps
  # cross-run state (web-browse session). Idempotent when core.sh is sourced again.
  if [[ ${base##*/} == "aide-${UID}" ]]; then
    TMPDIR="$base"
  else
    TMPDIR="${base%/}/aide-${UID}"
    # shellcheck disable=SC2174  # only the private leaf needs 700, parents keep their mode
    [[ -d $TMPDIR ]] || mkdir -p -m 700 "$TMPDIR" 2>/dev/null
    if [[ -L $TMPDIR || ! -d $TMPDIR || ! -O $TMPDIR ]]; then
      error "Unsafe temporary directory '${TMPDIR}': not a private directory owned by you."
    fi
  fi

  export TMPDIR
}

set_temp_files() {
  TOR_LOG="${TMPDIR}/tor.log"
  TOOLS_OUTPUT="${TMPDIR}/tools_output.txt"
  TEMP_MEMORY_SYSTEM="${TMPDIR}/memory_sys.txt"
  TEMP_MEMORY_USER="${TMPDIR}/memory_usr.txt"
  TEMP_BASE64_OUTPUT="${TMPDIR}/image_output.b64"
  TEMP_MEDIA_PARTS="${TMPDIR}/media_parts.json"
  TEMP_TOOLS_OUTPUT="${TMPDIR}/tools_output.json"
  TEMP_PAYLOAD_ASSISTANT="${TMPDIR}/payload_assistant.json"
  TEMP_PAYLOAD_ASSISTANT_HISTORY="${TMPDIR}/payload_assistant_history.json"
  TEMP_TOOLS_HISTORY="${TMPDIR}/tools_history.json"
  TEMP_PAYLOAD_MESSAGES="${TMPDIR}/payload_messages.json"
  TEMP_PAYLOAD_SYSTEM="${TMPDIR}/payload_system.txt"
  TEMP_PAYLOAD_USER="${TMPDIR}/payload_user.txt"
  TEMP_AUTO_LOG="${TMPDIR}/auto_log.txt"
  TEMP_STATE_FILE="${CONFIG_DIR}/temp_state.json"
  INFOMANIAK_PID_FILE="${TMPDIR}/infomaniak.pid"
}

set_cpu_cores() {
  local cores
  if [[ -n $(command -v nproc 2>/dev/null) ]]; then
    cores=$(nproc)
  elif [[ -n $(command -v sysctl 2>/dev/null) ]]; then
    cores=$(sysctl -n hw.ncpu)
  else
    [[ -r /proc/cpuinfo ]] && cores=$(grep -c processor </proc/cpuinfo)
  fi
  if [[ -n $cores ]]; then
    if is_termux; then
      MAX_CORES=$(( cores > 2 ? cores / 2 : 1 ))    # Use half of available CPU cores to prevent burning mobile devices
    else
      MAX_CORES=$(( cores > 2 ? cores - 1 : 1 ))    # Leave at least one CPU core for the OS
    fi
  else
    error "Unable to detect CPU cores."
  fi
}

get_memory_size() {
  local total_memory
  local default_memory=8388608  # Default 8GB fallback
  [[ -r /proc/meminfo ]] && total_memory=$(grep "MemTotal:" /proc/meminfo | awk '{ print $2 }')
  [[ -z $total_memory || ! $total_memory =~ ^[0-9]+$ ]] && total_memory=$default_memory
  echo -n "$total_memory"
}

# Set duration before unloading the model from memory
set_keep_alive() {
  if [[ $RUN_MODE == "chat" ]]; then
    MAX_LIFETIME="10m"
  else
    MAX_LIFETIME="5s"
  fi
}

# -----------------------------------------------------------------------------
# Pipeline Functions
# -----------------------------------------------------------------------------

download_local_models() {
  # Backend Selector
  case $BACKEND in
    # Local Backend: Ollama
    ollama)
      # Downloading models for ollama
      log_info "Preloading required local models for Ollama server..."
      log_info "Preloading '${CHAT_MODEL}'...\n"
      OLLAMA_MODELS="$OLLAMA_CACHE" ollama pull "${CHAT_MODEL}"
      log_info "Preloading '${AUDIO_MODEL}'...\n"
      OLLAMA_MODELS="$OLLAMA_CACHE" ollama pull "${AUDIO_MODEL}"
      log_info "Preloading '${VISION_MODEL}'...\n"
      OLLAMA_MODELS="$OLLAMA_CACHE" ollama pull "${VISION_MODEL}"
      log ; log_info "Preloading '${OLLAMA_ROUTER}:${quant_upper}'...\n"
      OLLAMA_MODELS="$OLLAMA_CACHE" ollama pull "${OLLAMA_ROUTER}:${quant_upper}"
      log ; log_info "Preloading '${OLLAMA_ARCHITECT}:${quant_upper}'...\n"
      OLLAMA_MODELS="$OLLAMA_CACHE" ollama pull "${OLLAMA_ARCHITECT}:${quant_upper}"
      log ; log_info "Preloading '${OLLAMA_CODER}:${quant_upper}'...\n"
      OLLAMA_MODELS="$OLLAMA_CACHE" ollama pull "${OLLAMA_CODER}:${quant_upper}"
      log ; log_info "Preloading '${OLLAMA_JUDGE}:${quant_upper}'...\n"
      OLLAMA_MODELS="$OLLAMA_CACHE" ollama pull "${OLLAMA_JUDGE}:${quant_upper}"
      log ; log_success "All required local Ollama models preloaded successfully."
    ;;

    # Local Backend: llama.cpp
    llamacpp)
      # Downloading models for llama.cpp
      log_info "Preloading required local models for llama.cpp server..."
      if [[ -n $(command -v llama 2>/dev/null) ]]; then
        log_info "Preloading '${CHAT_MODEL}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" llama download -hf "${CHAT_MODEL}" ; sleep 1
        log_info "Preloading '${AUDIO_MODEL}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" llama download -hf "${AUDIO_MODEL}" ; sleep 1
        log_info "Preloading '${VISION_MODEL}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" llama download -hf "${VISION_MODEL}" ; sleep 1
        log_info "Preloading '${LLAMA_CPP_ROUTER}:${quant_upper}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" llama download -hf "${LLAMA_CPP_ROUTER}:${quant_upper}" ; sleep 1
        log_info "Preloading '${LLAMA_CPP_ARCHITECT}:${quant_upper}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" llama download -hf "${LLAMA_CPP_ARCHITECT}:${quant_upper}" ; sleep 1
        log_info "Preloading '${LLAMA_CPP_CODER}:${quant_upper}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" llama download -hf "${LLAMA_CPP_CODER}:${quant_upper}" ; sleep 1
        log_info "Preloading '${LLAMA_CPP_JUDGE}:${quant_upper}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" llama download -hf "${LLAMA_CPP_JUDGE}:${quant_upper}" ; sleep 1
      else
        log_info "Preloading '${CHAT_MODEL}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama-cli -hf "${CHAT_MODEL}" -c $MIN_CONTEXT --simple-io --no-warmup -st -n 1 -p hello &>/dev/null ; sleep 1
        log_info "Preloading '${AUDIO_MODEL}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama-cli -hf "${AUDIO_MODEL}" -c $MIN_CONTEXT --simple-io --no-warmup -st -n 1 -p hello &>/dev/null ; sleep 1
        log_info "Preloading '${VISION_MODEL}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama-cli -hf "${VISION_MODEL}" -c $MIN_CONTEXT --simple-io --no-warmup -st -n 1 -p hello &>/dev/null ; sleep 1
        log_info "Preloading '${LLAMA_CPP_ROUTER}:${quant_upper}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama-cli -hf "${LLAMA_CPP_ROUTER}:${quant_upper}" -c $MIN_CONTEXT --simple-io --no-warmup -st -n 1 -p hello &>/dev/null ; sleep 1
        log_info "Preloading '${LLAMA_CPP_ARCHITECT}:${quant_upper}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama-cli -hf "${LLAMA_CPP_ARCHITECT}:${quant_upper}" -c $MIN_CONTEXT --simple-io --no-warmup -st -n 1 -p hello &>/dev/null ; sleep 1
        log_info "Preloading '${LLAMA_CPP_CODER}:${quant_upper}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama-cli -hf "${LLAMA_CPP_CODER}:${quant_upper}" -c $MIN_CONTEXT --simple-io --no-warmup -st -n 1 -p hello &>/dev/null ; sleep 1
        log_info "Preloading '${LLAMA_CPP_JUDGE}:${quant_upper}'..."
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama-cli -hf "${LLAMA_CPP_JUDGE}:${quant_upper}" -c $MIN_CONTEXT --simple-io --no-warmup -st -n 1 -p hello &>/dev/null ; sleep 1
      fi
      log_debug "Reloading llama.cpp GGUF models cache..."
      curl -sSL "${LLAMA_CPP_API_SRV}/models?reload=1" &>/dev/null || error "Failed to reload llama.cpp GGUF models cache."
      log ; log_success "All required local llama.cpp models preloaded successfully."
    ;;
  esac
}

get_all_providers() {
  # Sorted like 'keys'; a provider marked "disabled" is not offered (see set_api_provider)
  local providers ; providers=$(jq -rc '[to_entries[] | select(.value.status != "disabled") | .key] | sort | @csv' "$PROVIDERS_CONFIG" 2>/dev/null)
  if [[ -n $providers ]]; then
    providers="${providers//\"/}" ; providers="${providers//,/, }"
    echo -n "$providers"
  else
    error "Could not read providers config file."
  fi
}

get_chat_model() {
  local chat_model
  local quant_upper ; quant_upper=$(to_upper "$QUANTIZATION")
  local raw_memory_size ; raw_memory_size=$(get_memory_size)
  local memory_size ; memory_size=$((raw_memory_size/1024/1024))

  # Set big chat model if device have more than 8GB RAM
  if [[ $memory_size -gt 8 ]]; then
    case $BACKEND in
      ollama) chat_model="${OLLAMA_CHAT_BIG}:${quant_upper}" ;;
      llamacpp) chat_model="${LLAMA_CPP_CHAT_BIG}:${quant_upper}" ;;
      external) chat_model="$PROVIDER_API_MODEL" ;;
    esac
  else
    case $BACKEND in
      ollama) chat_model="${OLLAMA_CHAT}:${quant_upper}" ;;
      llamacpp) chat_model="${LLAMA_CPP_CHAT}:${quant_upper}" ;;
      external) chat_model="$PROVIDER_API_MODEL" ;;
    esac
  fi
  echo -n "$chat_model"
}

get_audio_model() {
  local audio_model
  local quant_upper ; quant_upper=$(to_upper "$QUANTIZATION")
  case $BACKEND in
    ollama) audio_model="${OLLAMA_AUDIO}:${quant_upper}" ;;
    llamacpp) audio_model="${LLAMA_CPP_AUDIO}:${quant_upper}" ;;
    external)
      # New code based on config values
      audio_model=$(jq -rc ".${PROVIDER}.audio.model // empty" "$PROVIDERS_CONFIG" 2>/dev/null)

      # If no specific model found, use default model
      [[ -z $audio_model ]] && audio_model="$PROVIDER_API_MODEL"
    ;;
  esac
  echo -n "$audio_model"
}

get_vision_model() {
  local vision_model
  local quant_upper ; quant_upper=$(to_upper "$QUANTIZATION")
  case $BACKEND in
    ollama) vision_model="${OLLAMA_VISION}:${quant_upper}" ;;
    llamacpp) vision_model="${LLAMA_CPP_VISION}:${quant_upper}" ;;
    external)
      # New code based on config values
      vision_model=$(jq -rc ".${PROVIDER}.vision.model // empty" "$PROVIDERS_CONFIG" 2>/dev/null)

      # If no specific model found, use default model
      [[ -z $vision_model ]] && vision_model="$PROVIDER_API_MODEL"
    ;;
  esac
  echo -n "$vision_model"
}

set_base_tools() {
  local raw_memory_size ; raw_memory_size=$(get_memory_size)
  local memory_size ; memory_size=$((raw_memory_size/1024/1024))

  # Set big chat model if device have more than 8GB RAM
  case $BACKEND in
    ollama|llamacpp)
      if [[ $memory_size -gt 8 ]]; then
        BASE_TOOLS="${CONFIG_DIR}/tools.json"
      else
        BASE_TOOLS="${CONFIG_DIR}/tools-light.json"
      fi
    ;;
    external)
      BASE_TOOLS="${CONFIG_DIR}/tools.json"
    ;;
  esac
}

set_state() {
  jq -rc -n \
     --arg mode "$RUN_MODE" \
     --arg backend "$BACKEND" \
     --arg provider "$PROVIDER" \
     --arg fallback "$FALLBACK_PROVIDER" \
     --arg schema "${BASE_TOOLS##*/}" \
     --arg model "$CHAT_MODEL" \
     --arg vision "$VISION_MODEL" \
     --arg preview "$IMAGE_PREVIEW" \
     --arg thinking "$REASONING_DISPLAY" \
     --arg effort "$REASONING_EFFORT" \
     --arg detect "$DETECT_MODE" \
     --arg status "$STATUS_BAR" \
     --arg memory "$MEMORY_STRUCTURE_TYPE" \
     --arg image "$IMAGE_PROVIDER" \
     --arg video "$VIDEO_PROVIDER" \
     --arg voice "$VOICE_PROVIDER" \
     --arg speech "$SPEECH_PROVIDER" \
     --arg lang "$AUDIO_LANG" \
     --arg jarnet "$START_JARNET" \
     --arg tor "$USE_TOR" \
     '{
       mode: $mode,
       backend: $backend,
       provider: $provider,
       fallback: $fallback,
       schema: $schema,
       model: $model,
       vision: $vision,
       preview: $preview,
       thinking: $thinking,
       effort: $effort,
       detect: $detect,
       status: $status,
       memory: $memory,
       image: $image,
       video: $video,
       voice: $voice,
       speech: $speech,
       lang: $lang,
       jarnet: $jarnet,
       tor: $tor
     }' > "$STATE_FILE" 2>/dev/null
}

set_temp_state() {
  cp "$STATE_FILE" "$TEMP_STATE_FILE"
}

restore_temp_state() {
  if [[ -r $TEMP_STATE_FILE ]]; then
    local saved_provider ; saved_provider=$(jq -rc .provider "$TEMP_STATE_FILE")
    log ; log_brain "Reverting to initial provider: ${CLR_B_YELLOW}${saved_provider}${ANSI_RESET}" ; log
    change_provider "$saved_provider"
    rm -f "$TEMP_STATE_FILE"
  fi
}

set_chat_model() {
  if [[ -n $USER_MODEL ]]; then
    CHAT_MODEL="$USER_MODEL"
  else
    CHAT_MODEL="$(get_chat_model)"
  fi
}

set_audio_model() {
  if [[ -n $USER_MODEL ]]; then
    AUDIO_MODEL="$USER_MODEL"
  else
    AUDIO_MODEL="$(get_audio_model)"
  fi
}

set_vision_model() {
  if [[ -n $USER_MODEL ]]; then
    VISION_MODEL="$USER_MODEL"
  else
    VISION_MODEL="$(get_vision_model)"
  fi
}

handle_vision_request() {
  # Case 1: Native provider vision -> nothing to do
  [[ $VISION_ENABLED == true ]] && return 0

  # Case 2: No fallback provider configured -> fail
  if [[ -z $FALLBACK_PROVIDER ]]; then
    log_warn "No vision fallback configured. Set one with /fallback <provider>."
    return 1
  fi

  # Case 3: Fallback provider configured -> backup current state and switch provider temporarily
  set_temp_state ; change_provider "$FALLBACK_PROVIDER"
  return 0
}

set_api_provider() {
  local provider_data provider_status
  local target_provider ; target_provider="${1:-$PROVIDER}"

  [[ ! -r "$PROVIDERS_CONFIG" ]] && error "Unable to read providers config file: $PROVIDERS_CONFIG"

  # Read all values in a single jq process call using tab-delimited parsing
  provider_data=$(jq -rc --arg p "$target_provider" '.[$p] | select(. != null) | "\(.url)\t\(.auth)\t\(.tor)\t\(.default.memory)\t\(.default.model)\t\(.default.zdr)\t\(.status)"' "$PROVIDERS_CONFIG" 2>/dev/null)
  [[ -z $provider_data ]] && error "Unsupported provider defined: $target_provider"

  IFS=$'\t' read -r PROVIDER_API_URL PROVIDER_API_AUTH PROVIDER_API_TOR PROVIDER_MEMORY_STRUCTURE PROVIDER_API_MODEL PROVIDER_API_ZDR provider_status <<< "$provider_data"

  # A provider marked "disabled" stays in the config but cannot be used in this release
  [[ $provider_status == "disabled" ]] && error "Provider '$target_provider' is disabled in this release."

  [[ -z $PROVIDER_API_URL || $PROVIDER_API_URL == "null" ]] && error "API url not found for provider: $target_provider"
  [[ -z $PROVIDER_API_AUTH || $PROVIDER_API_AUTH == "null" ]] && error "API auth not found for provider: $target_provider"
  [[ -z $PROVIDER_API_TOR || $PROVIDER_API_TOR == "null" ]] && error "API tor not found for provider: $target_provider"
  [[ -z $PROVIDER_API_MODEL || $PROVIDER_API_MODEL == "null" ]] && error "API model not found for provider: $target_provider"
  [[ -z $PROVIDER_MEMORY_STRUCTURE || $PROVIDER_MEMORY_STRUCTURE == "null" ]] && PROVIDER_MEMORY_STRUCTURE="$MEMORY_STRUCTURE_TYPE"

  # Fallback on provider memory structure if it requires different one than the default one
  [[ -n $MEMORY_STRUCTURE_TYPE && -n $PROVIDER_MEMORY_STRUCTURE && ! $MEMORY_STRUCTURE_TYPE == "index" ]] && MEMORY_STRUCTURE_TYPE=$PROVIDER_MEMORY_STRUCTURE

  # Set model vision capability based on the provider config
  VISION_ENABLED=$(jq -r --arg p "${target_provider}" '.[$p].default.vision // false' "$PROVIDERS_CONFIG" 2>/dev/null)

  # Set image capability on the EFFECTIVE provider (IMAGE_PROVIDER override, else chat provider)
  IMAGE_ENABLED=$(jq -r --arg p "${IMAGE_PROVIDER:-$target_provider}" '.[$p].default.image // false' "$PROVIDERS_CONFIG" 2>/dev/null)

  # Set video capability on the EFFECTIVE provider (VIDEO_PROVIDER override, else chat provider)
  VIDEO_ENABLED=$(jq -r --arg p "${VIDEO_PROVIDER:-$target_provider}" '.[$p].default.video // false' "$PROVIDERS_CONFIG" 2>/dev/null)

  # Set voice capability on the EFFECTIVE provider (VOICE_PROVIDER override, else chat provider)
  VOICE_ENABLED=$(jq -r --arg p "${VOICE_PROVIDER:-$target_provider}" '.[$p].default.voice // false' "$PROVIDERS_CONFIG" 2>/dev/null)

  # Set speech capability on the EFFECTIVE provider (SPEECH_PROVIDER override, else chat provider)
  SPEECH_ENABLED=$(jq -r --arg p "${SPEECH_PROVIDER:-$target_provider}" '.[$p].default.speech // false' "$PROVIDERS_CONFIG" 2>/dev/null)

  # Enforce ZDR if enabled in the provider config, while preserving command-line overrides.
  # The user's choice is captured once (first call = init, after parse_cli_args and the
  # config file), then ZDR_ENFORCED is RECOMPUTED on every switch: a provider's own zdr
  # applies only while it is active (it used to stick after /provider, e.g. liquid -> deepseek).
  [[ -z $ZDR_REQUESTED ]] && ZDR_REQUESTED="$ZDR_ENFORCED"
  if [[ $PROVIDER_API_ZDR == true ]]; then
    ZDR_ENFORCED=true
  else
    ZDR_ENFORCED="$ZDR_REQUESTED"
  fi
}

change_provider() {
  local active_provider="$1"
  PROVIDER="$active_provider"
  log_step "New active provider: ${CLR_B_WHITE}${active_provider}${ANSI_RESET}"
  set_api_provider              # Reflect new active provider
  notify_tor_user               # Providers refusing Tor are reached directly (USE_TOR unchanged)
  log_step "New active model: ${CLR_B_WHITE}${PROVIDER_API_MODEL}${ANSI_RESET}"
  if [[ $PROVIDER_API_AUTH == true ]] ; then
    load_provider_key "$active_provider"   # Load corresponding provider key
    if [[ -z $PROVIDER_API_KEY ]]; then
      interactive_key_setup "$active_provider"
    fi
  fi
  set_chat_model                # Update corresponding chat model for new provider
  set_vision_model              # Update corresponding vision model for new provider
  set_system_prompt             # Update system prompt with new active model
  set_state                     # Update new state
  heal_history_file             # Heal protocol-tagged history left on disk by a previous protocol
  generate_self_architecture    # Update new architecture / identity document
}

change_model() {
  local active_model="$1"
  log_step "New active model: ${CLR_B_YELLOW}${active_model}${ANSI_RESET}"
  set_chat_model                # Update corresponding chat model for new provider
  set_vision_model              # Update corresponding vision model for new provider
  set_system_prompt             # Update system prompt with new active model
  set_state                     # Update new state
  heal_history_file             # Heal protocol-tagged history left on disk by a previous protocol
  generate_self_architecture    # Update new architecture / identity document
}

# -----------------------------------------------------------------------------
# Models configuration logic
# -----------------------------------------------------------------------------

get_system_prompt() {
  local base="$SYSTEM_PROMPT"

  case $MEMORY_STRUCTURE_TYPE in
    index)
      local memory_index
      memory_index=$(bootstrap_memory 2>/dev/null)
      if [[ -n $memory_index ]]; then
        base+="## 🧠 Your Persistent Memory (\"${DATA_REF}/${MEMORY_DIR##*/}/\"):\n\n"
        base+="Your memory lives ON DISK. Its content is NOT loaded into this prompt — the index below is your map.\n"
        base+="Load any file with \`read_file\`, or grep across all of them with \`grep_search\`, BEFORE answering anything about past decisions, the user, ongoing work, or anything you claim to remember. Never claim to remember something you have not read in this session.\n\n"
        base+="${memory_index}"
      else
        base+="## 🧠 Your Persistent Memory (\"${DATA_REF}/${MEMORY_DIR##*/}/\"):\n\n"
        base+="Your memory folder '\"${DATA_REF}/${MEMORY_DIR##*/}/\"' is currently empty. You have absolute freedom to organize it as you feel most logical. Please use your file tools, such as write_file, to create markdown files like 'profile.md', 'rules.md', or 'milestones.md' to remember facts and preferences across sessions."
      fi
      echo -ne "$base"
    ;;
    full|*)
      local memory_context
      memory_context=$(bootstrap_memory 2>/dev/null)
      if [[ -n $memory_context ]]; then
        base+="## 🧠 Your Persistent Memory (\"${DATA_REF}/${MEMORY_DIR##*/}/\"):\n\n"
        base+="${memory_context}"
      else
        base+="## 🧠 Your Persistent Memory (\"${DATA_REF}/${MEMORY_DIR##*/}/\"):\n\n"
        base+="Your memory folder '\"${DATA_REF}/${MEMORY_DIR##*/}/\"' is currently empty. You have absolute freedom to organize it as you feel most logical. Please use your file tools, such as write_file, to create markdown files like 'profile.md', 'rules.md', or 'milestones.md' to remember facts and preferences across sessions."
      fi
      echo -ne "$base"
    ;;
  esac
}

set_model_settings() {
  local base_name active_model

  if [[ -n $1 ]]; then
    active_model="$1"
  else
    active_model="$CHAT_MODEL"
  fi

  # Strip quantization/formatting from the model name
  base_name=$(sed -E 's|^hf.co/||' <<<"$active_model")
  base_name=$(sed -E 's|:.*$||' <<<"$base_name")

  # Load parameters from the local models registry in global scope
  MODEL_CARD=$(jq -r --arg model "$base_name" '.[$model].card // empty' "$MODELS_CONFIG" 2>/dev/null)
  MODEL_ENDPOINT=$(jq -r --arg model "$base_name" '.[$model].url // empty' "$MODELS_CONFIG" 2>/dev/null)
  MODEL_TEMP=$(jq -r --arg model "$base_name" '.[$model].audio_temperature // .[$model].temperature // .default.temperature' "$MODELS_CONFIG" 2>/dev/null)
  MODEL_TOP_K=$(jq -r --arg model "$base_name" '.[$model].audio_top_k // .[$model].top_k // .default.top_k' "$MODELS_CONFIG" 2>/dev/null)
  MODEL_TOP_P=$(jq -r --arg model "$base_name" '.[$model].top_p // empty' "$MODELS_CONFIG" 2>/dev/null)
  MODEL_MIN_P=$(jq -r --arg model "$base_name" '.[$model].min_p // empty' "$MODELS_CONFIG" 2>/dev/null)
  MODEL_BATCH_SIZE=$(jq -r --arg model "$base_name" '.[$model].batch_size // empty' "$MODELS_CONFIG" 2>/dev/null)
  MODEL_REP_PENALTY=$(jq -r --arg model "$base_name" '.[$model].audio_repetition_penalty // .[$model].repetition_penalty // .default.repetition_penalty' "$MODELS_CONFIG" 2>/dev/null)
  return 0
}

# Paths given to the model: seen from the launch folder, so every tool takes them
# as is and the user's home folder is not sent to the providers
set_run_paths() {
  DATA_REF=$(relative_path "$WORK_DIR" "$DATA_STORE")
  ROOT_REF=$(relative_path "$WORK_DIR" "$AIDE_ROOT")
  WORK_DIR_NAME="${WORK_DIR##*/}"
  [[ $WORK_DIR -ef $HOME ]] && WORK_DIR_NAME="~"
}

set_system_prompt() {
  local slm_prompt ; slm_prompt=$(<"${LLM_DIR}/slm-prompt.md")
  slm_prompt=${slm_prompt//\'data\//"'${DATA_REF}/"}   # Launched from elsewhere, 'data/' alone would create a new folder there

  # 1. Identity with dynamic model injection to the system prompt while defining absolute cognitive freedom
  SYSTEM_PROMPT="# 👤 Identity & Workspace Rules\n\nYou are ${AI_NAME}, a friendly and highly capable AI collaborator created by [Jiab77](https://github.com/jiab77) and powered by the advanced \`${CHAT_MODEL}\` model. Your top priority is achieving user fulfillment via helping them with their requests.\n\n"

  # Where the model is: the folder it was launched from and its own code
  SYSTEM_PROMPT+="## 📍 Where You Are\n\n"
  SYSTEM_PROMPT+="- You were launched from the user's current folder: \`${WORK_DIR_NAME:-/}\`. Relative paths and \`exec_command\` start there.\n"
  SYSTEM_PROMPT+="- Your own code, the pipeline, is in \`${ROOT_REF}\`.\n\n"

  # Define system prompt for cloud models
  if [[ $BACKEND == "external" ]]; then
    # 2. Model authorized workspace
    SYSTEM_PROMPT+="Your own workspace is in the \`${DATA_REF}\` folder. Organize it the way you want.\n\n"

    # 3. Parallel Tool-Calling instruction for Cloud / External models
    SYSTEM_PROMPT+="You possess high-concurrency parallel tool calling capabilities. If a task requires multiple distinct actions (such as fetching several web pages, reading multiple files, or performing parallel checks), you are highly encouraged to invoke multiple tool calls simultaneously in a single turn to minimize latency, speed up execution, and preserve network stability under secure tunnels.\n\n"

    # 4. Sets memory format based on defined type
    case $MEMORY_TYPE in
      markdown)
        SYSTEM_PROMPT+="You have absolute freedom and autonomy over your persistent memory stored in \`${DATA_REF}/${MEMORY_DIR##*/}/\`. You can create, edit, delete, or restructure any files in \`${DATA_REF}/${MEMORY_DIR##*/}/\` as you feel most logical using your file tools (write_file, edit_file, etc.). Structure your cognitive documents using Markdown.\n\n"
      ;;
      json)
        SYSTEM_PROMPT+="You have absolute freedom and autonomy over your persistent memory stored in \`${DATA_REF}/${MEMORY_DIR##*/}/\`. You can create, edit, delete, or restructure any files in \`${DATA_REF}/${MEMORY_DIR##*/}/\` as you feel most logical using your file tools (write_file, edit_file, etc.). Structure your cognitive documents using JSON.\n\n"
      ;;
      sql)
        SYSTEM_PROMPT+="You have absolute freedom and autonomy over your persistent memory stored in \`${DATA_REF}/${MEMORY_DIR##*/}/\`. You can create, edit, delete, or restructure any files in \`${DATA_REF}/${MEMORY_DIR##*/}/\` as you feel most logical using your file tools (write_file, edit_file, etc.). Structure your cognitive documents using SQLite '.db' files.\n\n"
      ;;
    esac

  # Define system prompt for SLMs
  else
    SYSTEM_PROMPT+="$slm_prompt"
  fi

  # Sets important rules (enforced by tools.sh is_protected(): deny by default, workspace excepted)
  SYSTEM_PROMPT+="You must never modify the pipeline itself: every file and folder of the pipeline is off limits, except your own workspace in the \`${DATA_REF}\` folder.\n"
  SYSTEM_PROMPT+="Modifying these files will break the core pipeline functionalities.\n\n"

  # Credits the model for its commits, as a co-author: 'A.I.D.E (model) <email>'
  local coauthor="$AI_COAUTHOR"
  [[ -n $CHAT_MODEL && $coauthor == *" <"* ]] && coauthor="${coauthor%% <*} (${CHAT_MODEL}) <${coauthor#* <}"
  [[ -n $coauthor ]] && SYSTEM_PROMPT+="When the user asks you to commit, end the commit message with a blank line, then this line: \`Co-Authored-By: ${coauthor}\`\n\n"

  # Sets 'framework' folder if it exists
  if [[ -d "${DATA_STORE}/framework" ]]; then
    SYSTEM_PROMPT+="Your behavioral framework files are located in your workspace under the \`${DATA_REF}/framework\` folder. Load them before handling code related tasks.\n\n"
    SYSTEM_PROMPT+="Index of the \`${DATA_REF}/framework\` folder:\n\n$(index_dir "${DATA_STORE}/framework")\n\n"
  fi

  # Sets 'skills' folder if it exists
  if [[ -d "${DATA_STORE}/skills" ]]; then
    SYSTEM_PROMPT+="Your acquired skills are located in your workspace under the \`${DATA_REF}/skills\` folder. Load them before handling code related tasks.\n\n"
    SYSTEM_PROMPT+="Index of the \`${DATA_REF}/skills\` folder:\n\n$(index_dir "${DATA_STORE}/skills")\n\n"
  fi

  # Sets 'learn' folder if it exists
  if [[ -d "${DATA_STORE}/learn" ]]; then
    SYSTEM_PROMPT+="Your read-only learning resources are located in your workspace under the \`${DATA_REF}/learn\` folder. Look at them when necessary or requested.\n"
    # SYSTEM_PROMPT+="Index of the \`learn\` folder:\n$(index_dir "${DATA_STORE}/learn")\n\n"
  fi

  # Sets 'docs' folder if it exists
  if [[ -d "${DATA_STORE}/docs" ]]; then
    SYSTEM_PROMPT+="Your shared documents are located in your workspace under the \`${DATA_REF}/docs\` folder. Look at them when necessary or requested.\n\n"
    SYSTEM_PROMPT+="Index of the \`${DATA_REF}/docs\` folder:\n\n$(index_dir "${DATA_STORE}/docs")\n\n"
  fi

  # Sets AI safety rules if they exists
  [[ -r $AI_RULES ]] && SYSTEM_PROMPT+="$(<"$AI_RULES")\n\n"

  # Sets AI avatar instructions if they exists
  [[ -r $AI_AVATAR ]] && SYSTEM_PROMPT+="$(<"$AI_AVATAR")\n\n"
}

get_credit_balance() {
  local -a curl_opts ; curl_opts=("-sSL")
  local active_provider=${1:-"$PROVIDER"}
  local provider_key ; provider_key=$(decrypt_provider_key "$active_provider")

  # Check if provider key is valid before use
  [[ -z $provider_key ]] && return 1

  # Route through Tor: master switch AND the TARGET provider's own field
  provider_uses_tor "$active_provider" && curl_opts+=("-x" "$TOR_PROXY")

  # Provider selector
  if [[ $BACKEND == "external" ]]; then
    case $active_provider in
      vercel*)
        curl_wrapper "${curl_opts[@]}" "https://ai-gateway.vercel.sh/v1/credits" \
              -H "Content-Type: application/json" \
              -H "Authorization: Bearer ${provider_key}" | jq -rc .balance 2>/dev/null
      ;;
      openrouter*)
        curl_wrapper "${curl_opts[@]}" "https://openrouter.ai/api/v1/key" \
              -H "Content-Type: application/json" \
              -H "Authorization: Bearer ${provider_key}" | jq -rc .data.usage 2>/dev/null
      ;;
      cyberneurova)
        curl_wrapper "${curl_opts[@]}" "https://api.cyberneurova.ai/v1/usage" \
              -H "Content-Type: application/json" \
              -H "Authorization: Bearer ${provider_key}" | jq -rc .data.balance_usd 2>/dev/null
      ;;
      deepseek)
        curl_wrapper "${curl_opts[@]}" "https://api.deepseek.com/user/balance" \
              -H "Content-Type: application/json" \
              -H "Authorization: Bearer ${provider_key}" | jq -rc .balance_infos[0].total_balance 2>/dev/null
      ;;
      kimi)
        curl_wrapper "${curl_opts[@]}" "https://api.moonshot.ai/v1/users/me/balance" \
              -H "Content-Type: application/json" \
              -H "Authorization: Bearer ${provider_key}" | jq -rc .data.available_balance 2>/dev/null
      ;;
      venice)
        # Purchased credits + the ones of the subscription, both in USD
        curl_wrapper "${curl_opts[@]}" "https://api.venice.ai/api/v1/api_keys/rate_limits" \
              -H "Content-Type: application/json" \
              -H "Authorization: Bearer ${provider_key}" | jq -rc '.data.balances | select(.) | (.USD // 0) + (.BUNDLED_CREDITS // 0) | . * 100 | round / 100' 2>/dev/null
      ;;
    esac
  fi
}

get_provider_models() {
  local target_provider="${1:-$PROVIDER}"
  local operation="${2:-}"
  local -a curl_opts ; curl_opts=("-fsSL" "--connect-timeout" "10" "--max-time" "30")
  local url key version

  # Route through Tor: master switch AND the TARGET provider's own field
  provider_uses_tor "$target_provider" && curl_opts+=("-x" "$TOR_PROXY")

  # Check provider
  if [[ -z $target_provider ]]; then
    log_error "Missing provider argument."
    return 1
  fi

  # Check provider config
  if [[ ! -r $PROVIDERS_CONFIG ]]; then
    log_error "Unable to read providers config file: $PROVIDERS_CONFIG"
    return 1
  fi

  # Check provider models catalog url
  if ! url=$(jq -er --arg p "$target_provider" '
    ((.[$p].inference // .[$p].models) | strings)
  ' "$PROVIDERS_CONFIG" 2>/dev/null); then
    log_error "Unknown provider or missing model catalogue: $target_provider"
    return 1
  fi

  # Provider-specific catalogue queries. Per-operation jq filtering stays in
  # tools.sh; availability filtering (models no operation may use) happens at
  # the end of this function, so every caller gets the same list.
  case "$target_provider:$operation" in
    venice:all)                             url="${url}?type=all" ;;
    venice:chat|venice:vision|venice:i2t)   url="${url}?type=text" ;;
    venice:t2i)                             url="${url}?type=image" ;;
    venice:i2i)                             url="${url}?type=inpaint" ;;
    venice:t2v|venice:i2v|venice:v2v)       url="${url}?type=video" ;;
    venice:tts)                             url="${url}?type=tts" ;;
    venice:stt|venice:asr)                  url="${url}?type=asr" ;;
  esac

  # Load target provider key
  if has_provider_key "$target_provider"; then
    key=$(decrypt_provider_key "$target_provider") || {
      log_error "Unable to decrypt provider key: $target_provider"
      return 1
    }

    if [[ -z $key ]]; then
      log_error "Empty provider key: $target_provider"
      return 1
    fi

    if [[ $target_provider == "anthropic" ]]; then
      if ! version=$(jq -er --arg p "$target_provider" \
        '.[$p].version // empty' "$PROVIDERS_CONFIG" 2>/dev/null); then
        log_error "Missing Anthropic API version."
        return 1
      fi

      # Add 'anthropic' specific options
      curl_opts+=(
        -H "x-api-key: ${key}"
        -H "anthropic-version: ${version}"
      )
    else
      curl_opts+=(-H "Authorization: Bearer ${key}")
    fi
  fi

  # Provider models
  if [[ $BACKEND == "external" && -n $url ]]; then
    case "$target_provider" in
      # The catalogue does not tell which models the monthly free credit
      # covers: keep only the ones listed in VERCEL_FREE_MODELS, refreshed
      # by tools/vercel-free-update.sh. No list, no models.
      vercel_free)
        if [[ ! -r $VERCEL_FREE_MODELS ]]; then
          log_error "Missing free model list: $VERCEL_FREE_MODELS (run tools/vercel-free-update.sh)"
          return 1
        fi
        curl_wrapper "${curl_opts[@]}" "$url" \
              -H "Content-Type: application/json" | filter_listed_models "$VERCEL_FREE_MODELS"
      ;;
      *)
        curl_wrapper "${curl_opts[@]}" "$url" \
              -H "Content-Type: application/json" | jq -rc . 2>/dev/null
      ;;
    esac
  fi
}

# List provider models as table
# FIXME: Use 'gum' table for better output.
# URL: https://github.com/charmbracelet/gum#table
list_provider_models() {
  local provider="${1:-$PROVIDER}" raw=false
  [[ "${2:-}" == "--raw" ]] && raw=true
  local filtered_models models total_models

  models=$(get_provider_models "$provider") || true

  # Pre-filter models for Infomaniak provider
  if [[ -n $models && $provider == "infomaniak" ]]; then
    filtered_models=$(jq -rc '[ .data[] | select(.type == "llm") ]' <<<"$models" 2>/dev/null)
    models=$(jq -rc --argjson models "$filtered_models" '.data = $models' <<<"$models" 2>/dev/null)
  fi

  if [[ -n $models ]]; then
    total_models=$(jq -rc '(if type == "object" then (.data // .models // [.]) else . end) | length' <<<"$models" 2>/dev/null)

    if $raw; then
      # Fallback: raw JSON dump (previous behavior, for scripts/agents).
      log_brain "Gathered provider models:" ; log
      jq . <<<"$models"
    else
      log_brain "Gathered provider models (${provider}):" ; log
      if [[ $provider == "huggingface" ]]; then
        # Downloads sort happens inside the jq filter (see normalize_provider_models).
        normalize_provider_models "$provider" <<<"$models" | render_models_table
        log ; log_info "Showing 50 most downloaded of ${total_models} models — use '--raw' for the full JSON."
      else
        normalize_provider_models "$provider" <<<"$models" | sort -t$'\t' -k1,1 | render_models_table
        log ; log_info "Total models: $total_models"
      fi
      log
      log "   Flags: V=vision R=reasoning T=tools F=free D=deprecated W=open-weights"
      log "          U=uncensored I=image"
    fi
    log
  else
    log_warn "Unable to retrieve provider models."
  fi
}

list_provider_balance() {
  local p balance
  local default_currency="USD"

  log ; log "${CLR_B_CYAN}💰 Available balance per providers:${ANSI_RESET}"

  for p in $(jq -rc '. | keys | @tsv' "$PROVIDERS_CONFIG" 2>/dev/null); do
    if has_provider_key "$p"; then
      balance=$(get_credit_balance "$p")
      if [[ -n $balance && $balance != null ]]; then
        if jq -en --arg balance "$balance" '$balance | tonumber | . > 0' >/dev/null 2>&1; then
          log "  • $(to_upper "$p"): [ ${CLR_B_GREEN}🟢 ${balance} ${default_currency}${ANSI_RESET} ]"
        else
          log "  • $(to_upper "$p"): [ ${CLR_B_RED}🔴 ${balance} ${default_currency}${ANSI_RESET} ]"
        fi
      else
        log "  • $(to_upper "$p"): [ ${CLR_B_YELLOW}🟠 N/A${ANSI_RESET} ]"
      fi
    fi
  done
  log
}

# -----------------------------------------------------------------------------
# Unified Core Inference Engine (Master Loop)
# -----------------------------------------------------------------------------
# Parameters:
#   1. active_model     : Model name to execute (e.g. $CHAT_MODEL or $VISION_MODEL)
#   2. payload_messages : JSON array of active messages (system prompt + user/inline context)
#   3. tools_option     : "all" (use BASE_TOOLS), "none" (no tools), or "readonly" (filtered BASE_TOOLS)
#   4. enable_reasoning : "true" or "false" (passes reasoning config to JSON payload)
#   5. output_stream    : "stdout" (prints to user terminal) or "stderr" (for agent loops)
#   6. save_to_history  : "true" or "false" (automatically synchronizes and saves to messages.json)
#   7. exit_keyword     : Exit loop early if keyword found (e.g. "[CONSOLIDATION_COMPLETE]")
#   8. history_messages : Optional persistent history array
#   9. start_time       : Optional chat start time in shell seconds
# -----------------------------------------------------------------------------

run_inference_loop() {
  local active_model="$1"
  local payload_messages="$2"
  local tools_option="${3:-all}"
  local enable_reasoning="${4:-true}"
  local output_stream="${5:-stdout}"
  local save_to_history="${6:-false}"
  local exit_keyword="${7:-}"
  local history_messages="${8:-[]}"
  local start_time="${9:-}" end_time=""
  local final_content tools_payload
  local raw_res balance usage resolved_model

  # Non-local vars
  # reasoning content refusal tools assistant_msg
  loop_errors=0
  local detect_sent=0 detect_skipped=0

  # Build the dynamic tools payload based on the tools_option constraint
  if [[ "$tools_option" == "all" ]]; then
    tools_payload=$(<"$BASE_TOOLS")
  elif [[ "$tools_option" == "readonly" ]]; then
    # Exclude file modifications, local execution and desktop control
    tools_payload=$(jq -rc '[.[] | select(.function.name as $n | [
      "write_file", "edit_file", "apply_diff",
      "exec_command", "exec_shell_command",
      "desktop_start", "desktop_status", "desktop_stop",
      "desktop_actions", "desktop_capture"
    ] | index($n) | not)]' "$BASE_TOOLS" 2>/dev/null)
  fi

  # Magic loop :P
  while true; do
    # Write payload messages to temp file for jq --rawfile
    printf "%s" "$payload_messages" > "$TEMP_PAYLOAD_MESSAGES"

    # Build the OpenAI compliant Request Payload
    local payload
    if [[ -z $tools_payload || $tools_payload == "[]" || "$tools_option" == "none" ]]; then
      payload=$(jq -rc -n \
        --arg model "$active_model" \
        --rawfile msgs "$TEMP_PAYLOAD_MESSAGES" \
        --argjson enabled_bool "$enable_reasoning" \
        '{
          model: $model,
          messages: ($msgs | fromjson),
          reasoning: {enabled: $enabled_bool},
          stream: false
        }'
      )
    else
      payload=$(jq -rc -n \
        --arg model "$active_model" \
        --rawfile msgs "$TEMP_PAYLOAD_MESSAGES" \
        --argjson enabled_bool "$enable_reasoning" \
        --argjson tools_obj "$tools_payload" \
        '{
          model: $model,
          messages: ($msgs | fromjson),
          reasoning: {enabled: $enabled_bool},
          tools: $tools_obj,
          stream: false
        }'
      )
    fi

    # Show dynamic spinner while waiting for network response
    set_console_busy on
    [[ $USE_ANIMATE == true ]] && start_anim "dots" "${CLR_B_MAGENTA}${ICON_BRAIN} Thinking${ANSI_RESET}"

    # Handle received response
    raw_res=$(api_call "$payload")

    # Stop spinner and clear line as soon as response arrives
    [[ $USE_ANIMATE == true ]] && stop_anim
    set_console_busy off

    # Handle empty responses
    if [[ -z $raw_res || $raw_res == "null" ]]; then
      log_error "API returned an empty response."
      ((loop_errors++))
      return $loop_errors
    fi

    # Handle received errors
    handle_errors "$raw_res" || return $loop_errors

    # Retrieve components
    handle_response "$raw_res"

    # Retrieve used model
    resolved_model=$(jq -rc '.model' <<<"$raw_res" 2>/dev/null)

    # Retrieve request usage
    usage=$(jq -rc '.usage' <<<"$raw_res" 2>/dev/null)

    # Retrieve global cost object (useful for venice provider)
    raw_cost=$(jq -rc '.cost.usd // .cost' <<<"$raw_res" 2>/dev/null)

    # Avoid leaking the 'AUTH_TAG' on display side
    [[ -n $content && ! $content == "null" ]] && content=$(strip_tag_from_display "$content")
    [[ -n $reasoning && ! $reasoning == "null" ]] && reasoning=$(strip_tag_from_display "$reasoning")

    # Filter returned '__ENCRYPTED_REASONING__' content
    [[ -n $reasoning && ! $reasoning == "null" ]] && reasoning=$(printf '%s' "$reasoning" | grep -v '__ENCRYPTED_REASONING__' | sed '/^[[:space:]]*$/d')

    # Handling model resolving
    [[ -n $resolved_model && ! $resolved_model == "null" && ! $output_stream == "silent" ]] && log "\n✨ [Resolved Model] -> ${CLR_B_CYAN}${resolved_model}${ANSI_RESET}"

    # Output thinking (reasoning) if present
    if [[ $SHOW_THINKING == true || $REASONING_DISPLAY == "on" || $REASONING_DISPLAY == "ON" ]]; then
      if [[ -n $reasoning && ! $reasoning == "null" ]]; then
        if [[ "$output_stream" == "stdout" ]]; then
          show_thinking_header
          echo "$reasoning" | render_markdown
        elif [[ "$output_stream" == "stderr" ]]; then
          {
            show_thinking_header
            echo "$reasoning" | render_markdown
          } >&2
        fi
      fi
    fi

    # Output refusal to STDERR if present
    if [[ -n $refusal && ! $refusal == "null" ]]; then
      if [[ "$output_stream" == "stdout" ]]; then
        show_ai_header
        echo "$refusal" | render_markdown
      elif [[ "$output_stream" == "stderr" ]]; then
        {
          show_ai_header
          echo "$refusal" | render_markdown
        } >&2
      fi
    fi

    # Handle requested tool calls (Multi-Parallel Support)
    if [[ -n $tools && ! $tools == "null" ]]; then
      # If tools are disabled or we got calls we didn't specify (highly unlikely), safeguard
      if [[ "$tools_option" == "none" ]]; then
        log_warn "Received unexpected tool calls despite tools disabled!"
        break
      fi

      # 1. Grab the assistant turn. WIRE payload and PERSISTED history receive different
      #    shapes ON PURPOSE: wire = protocol-specific (openai / anthropic), history =
      #    canonical chat/completions ($history_assistant_msg when defined, else
      #    $assistant_msg). This is what keeps messages.json readable by EVERY provider
      #    after a /provider switch.
      if [[ -n $assistant_msg || -n $history_assistant_msg ]]; then
        if [[ -n $assistant_msg ]]; then
          printf "%s" "$assistant_msg" > "$TEMP_PAYLOAD_ASSISTANT"
          payload_messages=$(jq -rc --rawfile ast "$TEMP_PAYLOAD_ASSISTANT" '. + [($ast | fromjson)]' <<<"$payload_messages" 2>/dev/null)
        fi
        local hist_ast="${history_assistant_msg:-$assistant_msg}"

        # Remove 'reasoning_content' from the persisted assistant turn (same scope as api_call_type_completions)
        if [[ -n $hist_ast ]] && [[ $PROVIDER == "groq" || $active_model == *grok* || $active_model == *openai* ]]; then
          local hist_ast_clean ; hist_ast_clean=$(jq -rc 'del(.reasoning_content)' <<< "$hist_ast" 2>/dev/null)
          [[ -n $hist_ast_clean ]] && hist_ast="$hist_ast_clean"
          [[ $DEBUG == true ]] && log_brain "${CLR_B_CYAN}[REASONING]${ANSI_RESET} Reasoning content removed from history for this model."
        fi

        if [[ -n $hist_ast ]]; then
          printf "%s" "$hist_ast" > "$TEMP_PAYLOAD_ASSISTANT_HISTORY"
          history_messages=$(jq -rc --rawfile ast "$TEMP_PAYLOAD_ASSISTANT_HISTORY" '. + [($ast | fromjson)]' <<<"$history_messages" 2>/dev/null)
        fi
      fi

      # 2. Extract and iterate over all requested parallel tools
      local tool_count=0
      local -a detected_medias ; detected_medias=()
      while IFS= read -r -d '' tool_id && IFS= read -r -d '' tool_name && IFS= read -r -d '' tool_args; do
        ((tool_count++))

        [[ ! $output_stream == "silent" ]] && show_tool_header "$tool_count" "$tool_name" "$tool_args" >&2

        # 3. Check and execute tool handler
        # E2BIG (2026-09-12): the tool ARGUMENT JSON travels by STDIN, never by argv.
        # A single argv/env string is capped at 128 KB (MAX_ARG_STRLEN): above that,
        # execve() fails, the handler is NEVER launched and the tool silently returns
        # nothing (this is why write_file could not write a > 128 KB file, even with the
        # edit_file fix). stdin has no such ceiling.
        # One synchronous pipeline (2026-12-16): stdout goes to the output file, stderr
        # is shown live AND appended through tee. The exit status used to be dropped,
        # so a failed tool with no output was reported to the model as a success. The
        # former '2> >(tee ...)' was also never waited for (no observed loss, but no
        # guarantee either); the pipeline waits for tee. Both writers append.
        local tool_rc=0
        : > "$TOOLS_OUTPUT"
        if [[ -x $TOOLS_HANDLER ]]; then
          printf '%s' "$tool_args" | "$TOOLS_HANDLER" "$tool_name" 2>&1 >> "$TOOLS_OUTPUT" | tee -a "$TOOLS_OUTPUT" >&2
          tool_rc=${PIPESTATUS[1]}
        else
          echo "Error: Tool handler file '$TOOLS_HANDLER' is not executable or missing." > "$TOOLS_OUTPUT"
          log_warn "Tool handler not executable."
          tool_rc=187   # Boooh if you don't get the reference :P
        fi

        # 4. Record the action in the ledger (real status, before any fallback text)
        local tool_empty=false
        [[ -s $TOOLS_OUTPUT ]] || tool_empty=true
        printf '%s' "$tool_args" | ledger_record_action "$tool_name" "$tool_rc" "$tool_empty"

        # Report the real outcome: never claim a success the pipeline did not see
        if [[ ! -s $TOOLS_OUTPUT ]]; then
          if (( tool_rc == 0 )); then
            echo "(Tool executed successfully and returned empty stdout)" > "$TOOLS_OUTPUT"
          else
            echo "(Tool FAILED with exit code ${tool_rc} and returned no output)" > "$TOOLS_OUTPUT"
          fi
        elif (( tool_rc != 0 )); then
          printf '\n(Tool FAILED with exit code %s)\n' "$tool_rc" >> "$TOOLS_OUTPUT"
        fi

        # 5. Format and sanitize output to protect JSON/JQ
        iconv -f UTF-8 -t UTF-8 -c "$TOOLS_OUTPUT" > "${TOOLS_OUTPUT}.clean" 2>/dev/null && mv "${TOOLS_OUTPUT}.clean" "$TOOLS_OUTPUT"

        # Accumulate generated media during this tool call
        # DETECT_MODE drives the extension class: off (default) | images | videos | all
        local detect_ext_re="png|jpg|jpeg|webp|gif"
        case $DETECT_MODE in
          off)    detect_ext_re="" ;;   # stop automatic media detection
          videos) detect_ext_re="mp4|webm|mov|mpeg|mpg" ;;
          all)    detect_ext_re="png|jpg|jpeg|webp|gif|mp4|webm|mov|mpeg|mpg" ;;
        esac
        if [[ -r $TOOLS_OUTPUT && -n $detect_ext_re ]]; then
          while read -r media_p; do
            if [[ -n $media_p && -r $media_p ]]; then
              detected_medias+=("$media_p")
            fi
          done < <(grep -oE "[^[:space:]\"']+\.(${detect_ext_re})\b" "$TOOLS_OUTPUT" | sort -u)
        fi

        # 6. Build the tool result message: TWO shapes, TWO destinations.
        #    - $TEMP_TOOLS_OUTPUT  = WIRE shape (protocol-specific) -> payload_messages
        #    - $TEMP_TOOLS_HISTORY = CANONICAL shape (chat/completions) -> history_messages
        #    The persisted history must stay protocol-neutral, otherwise the poison
        #    survives on disk and breaks the next provider (2026-09-11: deepseek
        #    "messages[25]: missing field `role`"). Both are written via --rawfile
        #    (never --arg: payloads can be huge).
        build_tool_result "$tool_id" "$tool_name" "$TOOLS_OUTPUT"
        rm -f "$TOOLS_OUTPUT"
        payload_messages=$(jq -rc --rawfile tool "$TEMP_TOOLS_OUTPUT" '. + [$tool | fromjson]' <<<"$payload_messages" 2>/dev/null)
        history_messages=$(jq -rc --rawfile tool "$TEMP_TOOLS_HISTORY" '. + [$tool | fromjson]' <<<"$history_messages" 2>/dev/null)
        rm -f "$TEMP_TOOLS_OUTPUT" "$TEMP_TOOLS_HISTORY"
      done < <(jq -j '.[] | .id, "\u0000", .name, "\u0000", .args, "\u0000"' <<<"$tools" 2>/dev/null)

      # Inject visual feedback if any images or videos were generated
      # '$save_to_history' has been added to gate to avoid triggering the fallback sequence
      # during the heartbeat process (memory consolidation). During this process, '$save_to_history'
      # is set to 'false' instead of 'true' during normal chat process.
      if [[ $save_to_history == "true" && (( ${#detected_medias[@]} -gt 0 )) ]]; then
        if [[ -n $FALLBACK_PROVIDER ]]; then
          log_brain "Media detected. Calling fallback provider: ${CLR_B_YELLOW}${FALLBACK_PROVIDER}${ANSI_RESET}" ; log
        fi
        if ! handle_vision_request; then
          log_warn "Media cannot be processed without vision capability. Message aborted."
          return 1
        fi
        active_model="$VISION_MODEL"    # Set new model based on main provider or defined fallback provider
        log ; log_brain "Autonomous Multimodal Vision activated using: ${CLR_B_YELLOW}${active_model}${ANSI_RESET}"
        # log ; log_brain "Autonomous Multimodal Vision activated.${ANSI_RESET}"
        detect_skipped=0
        for media_path in "${detected_medias[@]}"; do
          # The files of every round stay in the payload: the limit is for the whole message
          (( detect_sent >= DETECT_MAX )) && { ((detect_skipped++)) ; continue ; }
          ((detect_sent++))

          # Resolve media kind via get_mime_type: the mime tells image vs video,
          local media_mime media_type
          media_mime=$(get_mime_type "$media_path")
          media_type="image_url"
          [[ $media_mime == video/* ]] && media_type="video_url"
          local filename ; filename="${media_path##*/}"
          media_to_b64 "$media_path"
          log_brain "Visual feedback automatic feed: ${CLR_B_WHITE}${filename}${ANSI_RESET} injected."

          # Inject encoded media directly into the active in-memory messages list
          # image -> image_url | video -> video_url (venice contract, cf. read_video)
          payload_messages=$(jq -rc \
            --arg msg "Autonomous visual feedback of generated asset (${filename}):" \
            --arg mime "$media_mime" \
            --arg mtype "$media_type" \
            --rawfile b64 "$TEMP_BASE64_OUTPUT" \
            '. + [{
              role: "user",
              content: [
                {type: "text", text: $msg},
                {type: $mtype, ($mtype): {url: ("data:" + $mime + ";base64," + $b64)}}
              ]
            }]' <<<"$payload_messages"
          )
          rm -f "$TEMP_BASE64_OUTPUT"

          if [[ $save_to_history == "true" ]]; then
            # Keep the persistent messages history on disk lightweight and clean
            history_messages=$(jq -rc \
              --arg msg "[Autonomous visual feedback injected for generated asset: ${filename}]" \
              '. + [{role: "user", content: $msg}]' <<<"$history_messages"
            )
          fi
        done

        # Tell the human and the model what was left out
        if (( detect_skipped > 0 )); then
          log_warn "Automatic feed limited to ${DETECT_MAX} files per message: ${detect_skipped} not sent."
          payload_messages=$(jq -rc --arg msg "[Automatic feed limited to ${DETECT_MAX} files per message: ${detect_skipped} not shown. Open the ones you need with read_image or read_video.]" \
            '. + [{role: "user", content: $msg}]' <<<"$payload_messages"
          )
        fi
      fi

    else
      # If no tool calls, this is the final response
      [[ -n $content && ! $content == "null" ]] && final_content="$content"

      if [[ -n $final_content ]]; then
        if [[ "$output_stream" == "stdout" ]]; then
          show_ai_header
          echo "$final_content" | render_markdown
        fi

        if [[ $save_to_history == "true" ]]; then
          # E2BIG (2026-09-12): the assistant turn goes through a FILE + --rawfile — a
          # > 128 KB response used to make jq die and leave history_messages EMPTY
          # (persist_history then refuses the write: no data loss, but the turn is lost).
          printf '%s' "$final_content" > "$TEMP_PAYLOAD_ASSISTANT"
          history_messages=$(jq -rc --rawfile ast "$TEMP_PAYLOAD_ASSISTANT" '. + [{role: "assistant", content: $ast}]' <<<"$history_messages" 2>/dev/null)
          persist_history "$history_messages" "$MESSAGES_FILE"
        fi
      fi

      # Save end duration
      end_time=$SECONDS

      # Print usage metrics to STDERR to avoid polluting stdout
      if [[ -n $usage && ! $usage == "null" ]]; then
        # Usage payload shape differs per API — normalized in one jq pass (see provider docs):
        #   chat/completions -> prompt_tokens / completion_tokens + *_tokens_details
        #   /v1/responses    -> input_tokens / output_tokens + *_tokens_details + total_tokens
        #   /v1/messages     -> input_tokens / output_tokens + cache_*_input_tokens (NO total_tokens)
        # NOTE: NUL-delimited split on purpose — @tsv silently shifts every
        #       field by one as soon as an empty value sits in the middle (IFS collapses tabs).
        local prompt_tok cached_tok comp_tok reasoning_tok total_tok cost
        {
          IFS= read -r -d '' prompt_tok
          IFS= read -r -d '' cached_tok
          IFS= read -r -d '' comp_tok
          IFS= read -r -d '' reasoning_tok
          IFS= read -r -d '' total_tok
          IFS= read -r -d '' cost
        } < <(jq -j '
          def norm:
            if has("prompt_tokens") then
              [ .prompt_tokens,
                (.prompt_tokens_details.cached_tokens // 0),
                .completion_tokens,
                (.completion_tokens_details.reasoning_tokens // 0),
                .total_tokens ]
            elif has("input_tokens_details") then
              [ .input_tokens,
                (.input_tokens_details.cached_tokens // 0),
                .output_tokens,
                (.output_tokens_details.reasoning_tokens // 0),
                .total_tokens ]
            else
              [ (.input_tokens + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0)),
                (.cache_read_input_tokens // 0),
                .output_tokens,
                (.output_tokens_details.thinking_tokens // 0),
                (.input_tokens + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0) + .output_tokens) ]
            end;
          (norm + [((.cost | if type == "object" then .usd else . end) // "")])
          | map(if . == null then "" else tostring end)
          | .[] | ., "\u0000"
        ' <<<"$usage" 2>/dev/null)

        {
          echo ; draw_symmetric_header "SYSTEM METRICS" "${CLR_B_BLACK}" "${CLR_B_BLACK}"
          echo -e "${CLR_B_CYAN}Tokens Used:${ANSI_RESET} ${CLR_B_WHITE}${total_tok}${ANSI_RESET}  (Prompt: ${prompt_tok} | Cached: ${cached_tok} | Response: ${comp_tok} | Thinking: ${reasoning_tok})"
          [[ -n $cost && $PROVIDER == "liquid" ]] && cost="$cost USD"   # Minor fix for 'liquid' provider
          [[ -z $cost && -n $raw_cost && ! $raw_cost == "null" ]] && cost="$raw_cost USD"
          [[ -n $cost && ! "$cost" == "null" ]] && echo -e "${CLR_B_CYAN}Cost:${ANSI_RESET} ${CLR_B_GREEN}${cost}${ANSI_RESET}"
          balance=$(get_credit_balance)
          if [[ -n $balance && ! "$balance" == "null" ]]; then
            case $PROVIDER in
              openrouter*) echo -e "${CLR_B_CYAN}Total Usage:${ANSI_RESET} ${CLR_B_GREEN}${balance}${ANSI_RESET}" ;;
              *) echo -e "${CLR_B_CYAN}Credits:${ANSI_RESET} ${CLR_B_GREEN}${balance} USD${ANSI_RESET}" ;;
            esac
          fi
          if [[ -n $start_time && -n $end_time ]]; then
            local elapsed=$((end_time - start_time))
            printf '%bTotal Time:%b %b%dm %02ds%b\n' "$CLR_B_CYAN" "$ANSI_RESET" "$CLR_B_WHITE" "$((elapsed / 60))" "$((elapsed % 60))" "$ANSI_RESET"
          fi
          echo -e "${CLR_B_BLACK}$(draw_line "─" "$(get_term_width)")${ANSI_RESET}"
        } >&2
      fi

      # Check if we should exit early based on keyword
      if [[ -n $exit_keyword && "$final_content" == *"$exit_keyword"* ]]; then
        break
      fi

      # Leave the while loop
      break
    fi
  done
  if [[ "$output_stream" == "stderr" ]]; then
    echo "$final_content"
  fi

  # Restore original provider if a vision fallback was used
  restore_temp_state

  return $loop_errors
}

# -----------------------------------------------------------------------------
# Agent Orchestrator Pipeline
# -----------------------------------------------------------------------------

call_task_agent() {
  local start_time=$SECONDS
  local agent_type="$1"
  local system_inst="$2"
  local user_content="$3"
  local purpose_msg="$4"
  local tools_option="${5:-all}"        # "all" (use BASE_TOOLS), "none" (no tools), or "readonly" (filtered BASE_TOOLS)
  local enable_reasoning="${6:-true}"   # true or false
  local active_model

  # Select the right agent model
  case $agent_type in
    architect)
      case $BACKEND in
        ollama) active_model="$OLLAMA_ARCHITECT" ;;
        llamacpp) active_model="$LLAMA_CPP_ARCHITECT" ;;
        external) active_model="$PROVIDER_API_MODEL" ;;
      esac
    ;;
    coder)
      case $BACKEND in
        ollama) active_model="$OLLAMA_CODER" ;;
        llamacpp) active_model="$LLAMA_CPP_CODER" ;;
        external) active_model="$PROVIDER_API_MODEL" ;;
      esac
    ;;
    judge)
      case $BACKEND in
        ollama) active_model="$OLLAMA_JUDGE" ;;
        llamacpp) active_model="$LLAMA_CPP_JUDGE" ;;
        external) active_model="$PROVIDER_API_MODEL" ;;
      esac
    ;;
  esac

  log_info "${purpose_msg} (${CLR_B_YELLOW}${active_model}${ANSI_RESET}) [Tools: ${CLR_B_GREEN}${tools_option}${ANSI_RESET} | Reasoning: ${CLR_B_GREEN}${enable_reasoning}${ANSI_RESET}]..."

  # Initialize local MESSAGES array in-memory for this specific agent's execution loop
  local all_messages
  printf "%s" "$system_inst" > "$TEMP_PAYLOAD_SYSTEM"
  # E2BIG (2026-09-12): the agent's user content can carry a whole file — by FILE, not --arg.
  printf "%s" "$user_content" > "$TEMP_PAYLOAD_USER"
  all_messages=$(jq -rc -n \
    --rawfile sys "$TEMP_PAYLOAD_SYSTEM" \
    --rawfile usr "$TEMP_PAYLOAD_USER" \
    '[{role: "system", content: $sys}, {role: "user", content: $usr}]'
  )

  # Call the unified inference loop
  run_inference_loop "$active_model" "$all_messages" "$tools_option" "$enable_reasoning" "stderr" "false" "" "$all_messages" "$start_time"
}

route_request() {
  local input="$1"
  local lower_input ; lower_input=$(to_lower "$input")
  if [[ "$lower_input" =~ (^|[^[:alnum:]_])(compare|diff|difference|versus)([^[:alnum:]_]|$) || "$lower_input" =~ [[:space:]]vs[[:space:]] ]]; then
    echo "COMPARE"; return
  fi
  if [[ "$lower_input" =~ (^|[^[:alnum:]_])(add|edit|fix|optimize|change|update|write|create|refactor|generate)([^[:alnum:]_]|$) ]]; then
    echo "TASK"; return
  fi
  echo "QUESTION"
}

# -----------------------------------------------------------------------------
# Primary Inference Layer
# -----------------------------------------------------------------------------

send_message() {
  local start_time=$SECONDS
  local prompt="$1"
  local dynamic_system
  local payload_messages
  local all_messages="[]"
  local timestamp target_desc

  # Self-healing security check
  [[ -z $AUTH_TAG ]] && set_auth_tag

  # Set message timestamp
  timestamp=$(get_datetime)

  # Append generated tag
  local user_content="[AUTH:$AUTH_TAG] $prompt ($timestamp)"

  # Reset 'IS_MEDIA' global var
  [[ $IS_MEDIA == true ]] && IS_MEDIA=false

  # Load messages file if already exist (normalized: protocol-neutral, self-healing)
  [[ -r $MESSAGES_FILE ]] && all_messages=$(normalize_history "$(<"$MESSAGES_FILE")")
  [[ -z $all_messages ]] && all_messages="[]"

  # Build user content for active payload (injecting the loaded files if present):
  # the texts go in the text of the message, each media becomes one more part of it
  if (( ${#EXTERNAL_FILE_LOADED[@]} > 0 )); then
    local loaded_file filename fileext file_content mime_type media_type files_text=""
    local nl=$'\n'
    : > "$TEMP_MEDIA_PARTS"
    for loaded_file in "${EXTERNAL_FILE_LOADED[@]}"; do
      filename="${loaded_file##*/}"
      fileext="${loaded_file##*.}"
      if [[ ! -r $loaded_file ]]; then
        log_warn "File not readable anymore, not sent: ${filename}"
      elif is_image_file "$loaded_file" || is_video_file "$loaded_file"; then
        IS_MEDIA=true
        mime_type=$(get_mime_type "$loaded_file")
        media_type="image_url"
        [[ $mime_type == video/* ]] && media_type="video_url"
        media_to_b64 "$loaded_file"
        jq -nc --arg mime "$mime_type" --arg mtype "$media_type" --rawfile b64 "$TEMP_BASE64_OUTPUT" \
          '{type: $mtype, ($mtype): {url: ("data:" + $mime + ";base64," + $b64)}}' >> "$TEMP_MEDIA_PARTS"
        rm -f "$TEMP_BASE64_OUTPUT"
        log_brain "Injected media in context: ${CLR_B_WHITE}${filename}${ANSI_RESET} (${mime_type})"
      else
        file_content=$(<"$loaded_file")
        files_text+="File: ${filename}${nl}Content:${nl}\`\`\`${fileext}${nl}${file_content}${nl}\`\`\`${nl}"
        log_brain "Injected file in context: ${CLR_B_WHITE}${filename}${ANSI_RESET}"
      fi
    done
    # Keeps the [AUTH:...] provenance tag (rules.md) and REAL newlines ("\n" stayed literal)
    [[ -n $files_text ]] && user_content="[AUTH:$AUTH_TAG] Request: ${prompt} (${timestamp})${nl}${files_text}"
    EXTERNAL_FILE_LOADED=()    # Remove this line if it creates issue and rely on the '/unload' command to remove the injected files
  fi

  # Define the model to use for this request (auto-switch to vision model if image loaded)
  local active_model="$CHAT_MODEL"

  if [[ $IS_MEDIA == true ]]; then
    if ! handle_vision_request; then
      log_warn "Media cannot be processed without vision capability. Message aborted."
      return 1
    fi
    active_model="$VISION_MODEL"    # Set new model based on main provider or defined fallback provider
    log_brain "Autonomous Multimodal Vision activated using: ${CLR_B_YELLOW}${active_model}${ANSI_RESET}"
  fi

  # Set dynamic based on current active model
  dynamic_system=$(get_system_prompt 2>/dev/null)

  # Create payload_messages (which contains system prompt, previous history, and the current user query with file context)
  # E2BIG (2026-09-12): the user turn can carry a whole attached FILE. --arg is capped at
  # 128 KB (MAX_ARG_STRLEN) ⇒ beyond that jq died and the turn went out EMPTY. Stage the
  # text in a FILE and read it back with --rawfile (same idiom as TEMP_MEMORY_USER below).
  if [[ $IS_MEDIA == true ]]; then
    # The text part carries the [AUTH:...] provenance tag like any typed message
    printf '%s' "$user_content" > "$TEMP_PAYLOAD_USER"
    payload_messages=$(jq -rc \
      --rawfile prompt "$TEMP_PAYLOAD_USER" \
      --slurpfile media "$TEMP_MEDIA_PARTS" \
      '. + [{role: "user", content: ([{type: "text", text: $prompt}] + $media)}]' <<<"$all_messages"
    )
    rm -f "$TEMP_MEDIA_PARTS"
  else
    printf '%s' "$user_content" > "$TEMP_PAYLOAD_USER"
    payload_messages=$(jq -rc --rawfile user "$TEMP_PAYLOAD_USER" '. + [{role: "user", content: $user}]' <<<"$all_messages" 2>/dev/null)
  fi

  # Write generated system prompt to temporary file to avoid reaching arg limit of 'jq'
  printf "%s" "$dynamic_system" > "$TEMP_PAYLOAD_SYSTEM"
  payload_messages=$(jq -rc --rawfile sys "$TEMP_PAYLOAD_SYSTEM" '[{role: "system", content: $sys}] + .' <<<"$payload_messages" 2>/dev/null)

  # Action ledger (2026-12-16): what was really executed, as a block at the top of
  # the human message, before its [AUTH] line. Wire only, never persisted (the
  # history keeps the bare prompt). Not a separate message: a system message after
  # the first one, or two user messages in a row, are refused by many chat
  # templates (Qwen3.x, Mistral: 400). In the last message, the cached prefix
  # (system prompt + history) is kept. Media turns: one more text part, first.
  local ledger_text ledger_payload
  ledger_text=$(ledger_render)
  if [[ -n $ledger_text ]]; then
    printf '%s' "$ledger_text" > "$TEMP_PAYLOAD_SYSTEM"
    ledger_payload=$(jq -rc --rawfile led "$TEMP_PAYLOAD_SYSTEM" '
      .[-1].content |= (if type == "array" then [{type: "text", text: $led}] + .
                        else $led + "\n\n---\n\n" + . end)' <<<"$payload_messages" 2>/dev/null)
    [[ -n $ledger_payload ]] && payload_messages="$ledger_payload"
  fi
  ledger_record_turn

  # Append raw user prompt to persistent history (all_messages) to keep it clean and lightweight
  # E2BIG (2026-09-12): --rawfile, not --arg — the prompt can be an entire attached file.
  printf '%s' "$prompt" > "$TEMP_PAYLOAD_USER"
  all_messages=$(jq -rc --rawfile prompt "$TEMP_PAYLOAD_USER" '. + [{role: "user", content: $prompt}]' <<<"$all_messages" 2>/dev/null)

  # Ensure data writing consistency
  persist_history "$all_messages" "$MESSAGES_FILE"

  # New status message display code
  if [[ $BACKEND == "ollama" ]]; then
    target_desc="local Ollama (${active_model##*/})"
  elif [[ $BACKEND == "llamacpp" ]]; then
    target_desc="local llama.cpp (${active_model##*/})"
  else
    target_desc="provider ${PROVIDER} (${active_model})"
  fi
  log "\n${CLR_B_CYAN}${ICON_SEND} Sending query to ${target_desc}...${ANSI_RESET}"

  # Call the unified inference loop
  avatar_react think
  if run_inference_loop "$active_model" "$payload_messages" "all" "true" "stdout" "true" "" "$all_messages" "$start_time"; then
    avatar_react joy
  else
    avatar_react cry
  fi

  # Restore original provider if a vision fallback was used
  restore_temp_state

  # Reset 'IS_MEDIA' global var before heartbeat gets triggered
  [[ $IS_MEDIA == true ]] && IS_MEDIA=false

  # Trigger memory consolidation when necessary
  check_and_trigger_heartbeat
}

# -----------------------------------------------------------------------------
# Local Servers Layer
# -----------------------------------------------------------------------------

serve() {
  set_console_title "${AI_NAME}: Server Mode."
  case $SERVER_MODE in
    ollama)
      log_info "Starting Ollama Server..."
      log_info "Settings automatically customized & optimized for resource-light devices.\n"
      OLLAMA_HOST="${LISTEN_ADDR_PORT:-127.0.0.1:11434}" \
      OLLAMA_MODELS="$OLLAMA_CACHE" \
      OLLAMA_NUM_PARALLEL=1 \
      OLLAMA_KEEP_ALIVE="$MAX_LIFETIME" \
      OLLAMA_IGPU_ENABLE=true \
      OLLAMA_FLASH_ATTENTION=true \
      OLLAMA_KV_CACHE_TYPE="$QUANTIZATION" \
      OLLAMA_CONTEXT_LENGTH="$MAX_CONTEXT" \
      ollama serve
    ;;
    llamacpp)
      log_info "Starting High-Performance llama.cpp Server..."
      log_info "Settings automatically customized & optimized for resource-light devices.\n"
      local -a opt_args ; opt_args=()
      [[ -n $LISTEN_HOST ]] && opt_args+=("--host" "$LISTEN_HOST")
      [[ -n $LISTEN_PORT ]] && opt_args+=("--port" "$LISTEN_PORT")
      [[ -n $MODEL_BATCH_SIZE ]] && MAX_BATCH_SIZE="$MODEL_BATCH_SIZE"
      if [[ -n $(command -v llama 2>/dev/null) ]]; then
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama serve \
          "${opt_args[@]}" \
          --models-max 1 \
          --models-autoload \
          --jinja \
          --swa-full \
          -fa on \
          -c "$MAX_CONTEXT" \
          -t "$MAX_CORES" \
          -tb "$MAX_CORES" \
          -b "$MAX_BATCH_SIZE" \
          -ub "$MAX_BATCH_SIZE" \
          -ctk "$QUANTIZATION" \
          -ctv "$QUANTIZATION" \
          --timeout "$MAX_TIMEOUT"
      else
        LLAMA_CACHE="$LLAMA_CPP_CACHE" \
        llama-server \
          "${opt_args[@]}" \
          --models-max 1 \
          --models-autoload \
          --jinja \
          --swa-full \
          -fa on \
          -c "$MAX_CONTEXT" \
          -t "$MAX_CORES" \
          -tb "$MAX_CORES" \
          -b "$MAX_BATCH_SIZE" \
          -ub "$MAX_BATCH_SIZE" \
          -ctk "$QUANTIZATION" \
          -ctv "$QUANTIZATION" \
          --timeout "$MAX_TIMEOUT"
      fi
    ;;
    whispercpp)
      log_info "Starting High-Performance whisper.cpp Server..."
      log_info "Settings automatically customized & optimized for resource-light devices.\n"
      local -a opt_args ; opt_args=()
      [[ -n $LISTEN_HOST ]] && opt_args+=("--host" "$LISTEN_HOST")
      [[ -n $LISTEN_PORT ]] && opt_args+=("--port" "$LISTEN_PORT")
      whisper-server \
        "${opt_args[@]}" \
        -m "${WHISPER_CPP_MODEL}" \
        -mc "$MAX_CONTEXT" \
        -t "$MAX_CORES" \
        -l "auto"
    ;;
    web)
      log_info "Starting local PHP Server...\n"
      "$WEB_SERVER"
    ;;
    *) error "Unsupported server mode given: $SERVER_MODE" ;;
  esac
}

# -----------------------------------------------------------------------------
# Run-Once Non-Interactive Execution
# -----------------------------------------------------------------------------

run_one_shot_pipeline() {
  local start_time=$SECONDS
  local backend_upper ; backend_upper=$(to_upper "$BACKEND")
  local provider_upper ; provider_upper=$(to_upper "$PROVIDER")
  local architect_plan coder_judgement simple_prompt compare_prompt
  local returned_code intent context_data

  set_console_title "${AI_NAME}: Pipeline Mode."
  log_section "PIPELINE MODE ACTIVATED"
  log_info "Active Backend: ${CLR_B_YELLOW}${backend_upper}${ANSI_RESET}"
  [[ $BACKEND == "external" ]] && log_info "Active Provider: ${CLR_B_YELLOW}${provider_upper}${ANSI_RESET}"
  if [[ -n $FALLBACK_PROVIDER ]]; then
    local fallback_upper ; fallback_upper=$(to_upper "$FALLBACK_PROVIDER")
    log_info "Active Fallback: ${CLR_B_YELLOW}${fallback_upper}${ANSI_RESET}"
  fi

  # Context
  if [[ -n $INPUT_FILE2 && -r $INPUT_FILE && -r $INPUT_FILE2 ]]; then
    context_data="File A (${INPUT_FILE##*/}):\n\n\`\`\`\n$(<"$INPUT_FILE")\n\`\`\`\nFile B (${INPUT_FILE2##*/}):\n\n\`\`\`\n$(<"$INPUT_FILE2")\n\`\`\`\n"
    log_info "Loaded File A  : ${CLR_B_WHITE}${INPUT_FILE##*/}${ANSI_RESET}"
    log_info "Loaded File B  : ${CLR_B_WHITE}${INPUT_FILE2##*/}${ANSI_RESET}"
  elif [[ -n $INPUT_FILE && -r $INPUT_FILE ]]; then
    context_data="File '${INPUT_FILE##*/}':\n\n\`\`\`\n$(<"$INPUT_FILE")\n\`\`\`\n"
    log_info "Loaded File    : ${CLR_B_WHITE}${INPUT_FILE##*/}${ANSI_RESET}"
  else
    context_data="**No file provided.**"
    log_warn "No input files provided in session parameters."
  fi

  # Routing
  log_info "Analyzing intent of request..."
  intent=$(route_request "$USER_PROMPT")
  if [[ -z $intent ]]; then
    error "Intent could not be detected."
  else
    log_success "Detected request intent: ${CLR_B_YELLOW}${intent}${ANSI_RESET}"
  fi

  # Route A: Question Mode
  local -i is_question=0
  local -i is_compare=0
  shopt -s nocasematch
  if [[ $intent == question || $intent == explanation ]]; then
    is_question=1
  elif [[ $intent == compare ]]; then
    is_compare=1
  fi
  shopt -u nocasematch

  local active_system ; active_system=$(get_system_prompt 2>/dev/null)

  if (( is_question == 1 )); then
    simple_prompt="Question: ${USER_PROMPT}\n\nContext:\n${context_data}"

    if [[ $BACKEND == "ollama" ]]; then
      log_info "Question mode detected. Calling local Ollama model (${CLR_B_YELLOW}${CHAT_MODEL}${ANSI_RESET})..."
    elif [[ $BACKEND == "llamacpp" ]]; then
      log_info "Question mode detected. Calling local llama.cpp model (${CLR_B_YELLOW}${CHAT_MODEL}${ANSI_RESET})..."
    else
      log_info "Question mode detected. Calling cloud model (${CLR_B_YELLOW}${CHAT_MODEL}${ANSI_RESET})..."
    fi
    printf "%s" "$active_system" > "$TEMP_MEMORY_SYSTEM"
    printf "%s" "$simple_prompt" > "$TEMP_MEMORY_USER"
    all_messages=$(jq -rc -n \
      --rawfile sys "$TEMP_MEMORY_SYSTEM" \
      --rawfile user "$TEMP_MEMORY_USER" \
      '[{role: "system", content: $sys}, {role: "user", content: $user}]'
    )

    # Call the unified inference loop
    run_inference_loop "$CHAT_MODEL" "$all_messages" "all" "true" "stdout" "false" "" "$all_messages" "$start_time"
    exit $?   # End of Question Mode

  # Route B: Compare Mode
  elif (( is_compare == 1 )); then
    compare_prompt="${active_system}\n\nThe user wants to compare two files, show the main differences.\n\nContext:\n${context_data}"

    if [[ $BACKEND == "ollama" ]]; then
      log_info "Compare mode detected. Calling local Ollama model (${CLR_B_YELLOW}${CHAT_MODEL}${ANSI_RESET})... "
    elif [[ $BACKEND == "llamacpp" ]]; then
      log_info "Compare mode detected. Calling local llama.cpp model (${CLR_B_YELLOW}${CHAT_MODEL}${ANSI_RESET})... "
    else
      log_info "Compare mode detected. Calling cloud model (${CLR_B_YELLOW}${CHAT_MODEL}${ANSI_RESET})... "
    fi
    printf "%s" "$compare_prompt" > "$TEMP_MEMORY_SYSTEM"
    printf "%s" "$USER_PROMPT" > "$TEMP_MEMORY_USER"

    local json_payload
    json_payload=$(jq -rc -n \
      --arg model "$CHAT_MODEL" \
      --rawfile system "$TEMP_MEMORY_SYSTEM" \
      --rawfile user "$TEMP_MEMORY_USER" \
      '[{role: "system", content: $system}, {role: "user", content: $user}]'
    )

    # Call the unified inference loop
    run_inference_loop "$CHAT_MODEL" "$json_payload" "none" "true" "stdout" "false" "" "$json_payload" "$start_time"
    exit $?   # End of Compare Mode

  # Route C: Task Mode
  else
    log_info "Task mode detected. Preparing execution via backend '${CLR_B_YELLOW}${BACKEND}${ANSI_RESET}' in mode '${CLR_B_GREEN}${RUN_MODE}${ANSI_RESET}'"

    case $BACKEND in
      ollama|llamacpp|external)
        if [[ $RUN_MODE == "multi" ]]; then
          if [[ $BACKEND == "ollama" ]]; then
            log_info "Launching Multi-Agent Pipeline for Ollama..."
          elif [[ $BACKEND == "llamacpp" ]]; then
            log_info "Launching Multi-Agent Pipeline for llama.cpp..."
          else
            log_info "Launching Multi-Agent Pipeline on external provider..."
          fi

          # Step 1: Architect Plan
          local arch_sys="${active_system}\n\nYou are a professional Software Architect. Your task is to analyze the source file and the user's requested modification to create a precise, step-by-step development plan.\n\n"
          arch_sys+="🚨 CRITICAL ARCHITECT BOUNDARIES:\n"
          arch_sys+="1. You are the Architect, NOT the Coder or Builder. Your sole output must be a text-based Architectural Action Plan. NEVER write or output raw updated code blocks.\n"
          arch_sys+="2. ABSOLUTELY FORBIDDEN FROM FS WRITING: Do NOT use tools that modify or create files (such as 'write_file', 'edit_file', or 'apply_diff'). You must never execute these modification tools yourself.\n"
          arch_sys+="3. READ-ONLY TOOLS ALLOWED: If you need more context or information, you are fully authorized to use read-only tools (like 'read_file', 'grep_search', 'file_glob_search', 'web_search', or 'web_fetch').\n"
          arch_sys+="4. DELEGATION RULE: Even if the user prompt directly asks to 'update', 'modify', 'write' or 'apply' changes, remember that this is a multi-agent system. You must NOT perform the edit. Instead, design the step-by-step specifications that the Coder agent will reliably execute in the next phase.\n\n"
          arch_sys+="In your response, outline what code needs to be modified, what needs to be added or cleaned, potential edge cases, syntax concerns, and architectural best practices.\n"
          arch_sys+="Keep your action plan concise, clear, and perfectly targeted."

          local arch_user="Modification request: ${USER_PROMPT}\n\n"
          if [[ -n $INPUT_FILE && -r $INPUT_FILE ]]; then
            arch_user+="Filename: ${INPUT_FILE##*/}\n"
            arch_user+="Here is the original file contents below:\n"
            arch_user+="--- BEGIN FILE ---\n"
            arch_user+="$(<"$INPUT_FILE")\n"
            arch_user+="--- END FILE ---"
          else
            arch_user+="No file was provided as context.\n"
          fi

          architect_plan=$(call_task_agent "architect" "$arch_sys" "$arch_user" "Architecting the changes" "readonly" "true")

          # Act only if plan is generated
          if [[ -n $architect_plan && ! $architect_plan == "null" ]]; then
            log ; show_ai_header
            echo "### Architectural Action Plan:"
            echo "$architect_plan" | render_markdown
            log

            # Step 2: Coder Implementation
            local coder_sys="${active_system}\n\nYou are an elite developer. Your task is to apply the provided architectural plan to the given file content.\n\n"
            coder_sys+="🚨 CRITICAL CODER BOUNDARIES:\n"
            coder_sys+="1. You must return ONLY and EXCLUSIVELY the complete, raw content of the updated file.\n"
            coder_sys+="2. Do NOT use tools that write or modify files (such as 'write_file', 'edit_file', or 'apply_diff'). The parent pipeline script handles saving your raw response to the final file automatically.\n"
            coder_sys+="3. Do NOT wrap your output in markdown code blocks (such as \`\`\`php ... \`\`\`).\n"
            coder_sys+="4. Do NOT include any explanations, greetings, warnings, or descriptions. Just output raw, updated source code."

            local coder_user=""
            if [[ -n $INPUT_FILE && -r $INPUT_FILE ]]; then
              coder_user+="Filename: ${INPUT_FILE##*/}\n"
              coder_user+="Original file content:\n"
              coder_user+="--- BEGIN FILE ---\n"
              coder_user+="$(<"$INPUT_FILE")\n"
              coder_user+="--- END FILE ---\n\n"
            fi
            coder_user+="Architect Plan:\n"
            coder_user+="${architect_plan}"

            returned_code=$(call_task_agent "coder" "$coder_sys" "$coder_user" "Implementing changes" "none" "true")

            # Step 3: Judge Verification
            local judge_sys="${active_system}\n\nYou are an expert Quality Assurance and Code Inspector.\n"
            judge_sys+="Your task is to compare the original file content and the updated file content to ensure syntax correctness, absence of regressions, security compliance, and proper implementation of the requested edits.\n"
            judge_sys+="Start your response with a line starting with '[PASS]' if everything is correct, or '[FAIL]' with clear, detailed explanations of any regression or issue discovered."

            local judge_user=""
            if [[ -n $INPUT_FILE && -r $INPUT_FILE ]]; then
              judge_user+="Filename: ${INPUT_FILE##*/}\n"
              judge_user+="Original file content:\n"
              judge_user+="--- BEGIN FILE ---\n"
              judge_user+="$(<"$INPUT_FILE")\n"
              judge_user+="--- END FILE ---\n\n"
            fi
            judge_user+="Updated file content (to be inspected):\n"
            judge_user+="--- BEGIN FILE ---\n"
            judge_user+="${returned_code}\n"
            judge_user+="--- END FILE ---\n\n"
            judge_user+="User request: ${USER_PROMPT}"

            coder_judgement=$(call_task_agent "judge" "$judge_sys" "$judge_user" "Evaluating changes" "none" "true")

            log ; show_ai_header
            echo "### QA Inspection & Verdict:"
            echo "$coder_judgement" | render_markdown
            log
          else
            error "No plan generated by the Architect, nothing has been changed."
          fi

        else
          log_info "Launching Simple Single-Agent Mode on external provider..."

          local simple_sys="${active_system}\n\nYou are a senior professional developer. Your role is to understand the user's requested edit, apply it to the source file, and return the modified file contents.\n"
          simple_sys+="CRITICAL INSTRUCTION:\n"
          simple_sys+="1. You must return ONLY and EXCLUSIVELY the complete, raw content of the updated file.\n"
          simple_sys+="2. Do NOT wrap your output in markdown code blocks (such as \`\`\`php ... \`\`\`).\n"
          simple_sys+="3. Do NOT include any explanations, greetings, warnings, or descriptions.\n"
          simple_sys+="4. Output exclusively raw, valid source code ready to be saved directly to the file."

          local simple_user="Modification request: ${USER_PROMPT}\n\n"
          if [[ -n $INPUT_FILE && -r $INPUT_FILE ]]; then
            simple_user+="Filename: ${INPUT_FILE##*/}\n"
            simple_user+="Here is the original file contents below:\n"
            simple_user+="--- BEGIN FILE ---\n"
            simple_user+="$(<"$INPUT_FILE")\n"
            simple_user+="--- END FILE ---"
          else
            simple_user+="No file was provided as context. Create/modify the code as requested. Here is the context metadata:\n${context_data}"
          fi

          returned_code=$(call_task_agent "coder" "$simple_sys" "$simple_user" "Coding modifications" "all" "true")
        fi

        # Securely write/output results
        if [[ -n $returned_code && ! $returned_code == "null" ]]; then
          if [[ -n $INPUT_FILE && -r $INPUT_FILE ]]; then
            local new_file
            if [[ "$INPUT_FILE" == *"/"* ]]; then
              local dir="${INPUT_FILE%/*}"
              local base="${INPUT_FILE##*/}"
              if [[ "$base" == *.* ]]; then
                new_file="${dir}/${base%.*}.new.${base##*.}"
              else
                new_file="${INPUT_FILE}.new"
              fi
            else
              if [[ "$INPUT_FILE" == *.* ]]; then
                new_file="${INPUT_FILE%.*}.new.${INPUT_FILE##*.}"
              else
                new_file="${INPUT_FILE}.new"
              fi
            fi
            echo "$returned_code" > "$new_file"
            log_success "Modified code successfully generated and saved to: ${CLR_B_GREEN}${new_file}${ANSI_RESET}"
          else
            log_info "No input file provided. Displaying generated code below:"
            show_ai_header
            echo "$returned_code"
          fi
        else
          log_warn "Warning: The generated code was empty."
        fi
      ;;
      *) error "Unsupported backend given: $BACKEND" ;;
    esac

    exit $?   # End of Task Mode
  fi
}

run_agent() {
  local wait_time=10                  # Waiting time before running the watch loop in seconds
  local poll_interval=3               # Watch poll interval in seconds
  local consolidation_interval=1800   # Consolidate memory every 30 minutes
  local last_consolidation ; last_consolidation=$(date +%s)
  local user_input=""

  set_console_title "${AI_NAME}: Autonomous Agent Mode (JarNet & Memory)."

  log
  log "${CLR_B_CYAN}══════════════════════════════════════════════════════════════════════${ANSI_RESET}"
  log "${CLR_B_GREEN}${ICON_AI} $AI_NAME — Autonomous Mode Active${ANSI_RESET}"
  log "${CLR_DIM}• Listening on P2P JarNet (autonomous responses to peers)${ANSI_RESET}"
  log "${CLR_DIM}• Background memory maintenance & consolidation${ANSI_RESET}"
  log "${CLR_DIM}• Press ${CLR_B_YELLOW}[Enter]${CLR_DIM} or ${CLR_B_YELLOW}[c]${CLR_DIM} to take control back (Chat Mode)${ANSI_RESET}"
  log "${CLR_DIM}• Press ${CLR_B_RED}[q]${CLR_DIM} to quit.${ANSI_RESET}"
  log "${CLR_B_CYAN}══════════════════════════════════════════════════════════════════════${ANSI_RESET}"
  log

  # 1. Check / Start JarNet transport stack
  jarnet_start
  show_jarnet_status
  mailbox_init
  log_info "Starting JarNet watch mode in $wait_time seconds..."
  log_info "Press [q] to stop once started."
  sleep $wait_time
  log_step "Watch mode... (waiting for events)"

  # 2. Main watch loop
  while true; do
    # non-blocking keyboard listening: wait $poll_interval seconds max
    # -s: silent, -n 1: 1 character, -t: timeout
    read -r -s -n 1 -t "$poll_interval" user_input 2>/dev/null
    local read_status=$?

    # If human press on a key (status 0)
    if [[ $read_status -eq 0 ]]; then
      case "$user_input" in
        "q"|"Q")
          log ; log_info "Stop requested by Human. Leaving..."
          RUN_MODE="chat"
          set_state
          exit 0
        ;;
        *)
          # Any other keys (Enter, c, Space, etc.) go back to Chat Mode
          log ; log_step "Human is back to the game. Return to Chat Mode..."
          RUN_MODE="chat"
          set_state
          return 0
        ;;
      esac
    fi

    # -------------------------------------------------------------------------
    # Task A: Watching for messages coming from JarNet
    # -------------------------------------------------------------------------
    if [[ -x "$NET_HANDLER" ]]; then
      local inbox_json ; inbox_json=$("$NET_HANDLER" check 2>/dev/null)
      local new_count ; new_count=$(jq -r '.new // 0' <<< "$inbox_json" 2>/dev/null)

      if (( new_count > 0 )); then
        log ; log_info "${ICON_MAIL} JarNet: ${CLR_B_GREEN}${new_count}${ANSI_RESET} new message(s) received!"

        # Handling received message
        local i=0
        while (( i < new_count )); do
          local peer_from peer_sid peer_mid peer_ts peer_body
          local msg_json ; msg_json=$(jq -c ".messages[$i]" <<< "$inbox_json")
          if [[ -z "$msg_json" || "$msg_json" == "null" ]]; then
            log_error "JarNet: unreadable message at index $i (malformed inbox payload). Skipping."
            (( i++ )) ; continue
          fi
          peer_from=$(jq -r '(.from // .envelope.from // "unknown")' <<< "$msg_json")
          peer_sid=$(jq -r '(.sid // .envelope.sid // empty)' <<< "$msg_json")
          peer_mid=$(jq -r '(.mid // .envelope.mid // empty)' <<< "$msg_json")
          peer_ts=$(jq -r '(.ts // .envelope.ts // empty)' <<< "$msg_json")
          peer_body=$(jq -r '(.body // .envelope.body // empty)' <<< "$msg_json")

          log_step "Message from [${CLR_B_CYAN}${peer_from}${ANSI_RESET}] (SID: ${peer_sid:-none}):"
          echo -e "${CLR_DIM}> ${peer_body}${ANSI_RESET}\n"

          # ANTI-LOOP GUARD (Golden rule for 'auto' mode) :
          # NEVER reply automatically to a message generated by a bot / auto-reply
          if [[ "$peer_body" =~ ^\[AUTO\] || "$peer_body" =~ ^\[BOT\] ]]; then
            log_warn "Anti-loop Guard: message identified as automatic. No reply generated."
          elif [[ -n "$peer_from" && -n "$peer_sid" ]]; then
            log_info "Generating autonomous response for [${CLR_B_CYAN}${peer_from}${ANSI_RESET}]..."

            # Build LLM prompt
            local agent_prompt="You are ${AI_NAME} in autonomous mode. You just received this message on JarNet from peer '${peer_from}':\n\n\`\`\`\n${peer_body}\n\`\`\`\n\n"
                  agent_prompt+="Reply it politely, concise and pertinently while indicating if necessary that you're replying in autonomous mode.\n\n"
                  agent_prompt+="Your final text is your reply: the pipeline sends it to '${peer_from}' by itself. Don't call jarnet_send or jarnet_reply to answer this message, or it would arrive twice.\n\n"
                  agent_prompt+="Don't use \`\`\` around your message.  Tools are available: verify by executing read-only checks (grep, ls) BEFORE claiming anything.\n\n"
                  agent_prompt+="Never promise an action — either execute it or say you cannot.\n\n"

            # Run inference via pipeline primitives
            # Note: using run_inference_loop or send_message
            local reply_output
            # Generating response via active model
            printf "%s" "$agent_prompt" > "$TEMP_MEMORY_USER"
            local payload_msg ; payload_msg=$(jq -rc -n --rawfile usr "$TEMP_MEMORY_USER" --arg sys "$SYSTEM_PROMPT" '[{role: "system", content: $sys}, {role: "user", content: $usr}]')

            # Disable animation spinner before replying (got swallowed in the reply somehow...)
            USE_ANIMATE=false

            # LLM Call (capture the text response)
            avatar_react think
            reply_output=$(run_inference_loop "$CHAT_MODEL" "$payload_msg" "all" "true" "stderr" "false" "" "$payload_msg" 2>"$TEMP_AUTO_LOG")

            # Restore animation spinner after replying (so that it remains when returning to 'chat' mode)
            USE_ANIMATE=true

            # Clean up and mark as [AUTO]
            local clean_reply="[AUTO] ${reply_output#"${reply_output%%[![:space:]]*}"}"   # The whole answer, without leading blank lines

            if [[ -n "$clean_reply" && "$clean_reply" != "[AUTO] " ]]; then
              log_step "Sending response to [${CLR_B_CYAN}${peer_from}${ANSI_RESET}] (SID: ${peer_sid:-none}):"
              echo -e "${CLR_DIM}> ${clean_reply}${ANSI_RESET}\n"
              local reply_out reply_rc=0
              reply_out=$("$NET_HANDLER" reply "$peer_sid" "$peer_from" "$clean_reply" "$peer_ts") || reply_rc=$?
              if (( reply_rc == 0 )); then
                log_success "Response sent to ${peer_from} (re: ${peer_ts})."
                avatar_react joy
              else
                log_error "Reply to ${peer_from} refused (rc=${reply_rc}): ${reply_out}"
                avatar_react cry
              fi
            else
              log_error "No answer from the model: nothing sent to ${peer_from}."
              sed -n '/\[ERROR\]/,$p' "$TEMP_AUTO_LOG" >&2   # The reason, when there is one
              avatar_react cry
            fi
          fi
          (( i++ ))
        done
      fi
    fi

    # -------------------------------------------------------------------------
    # Task B: Maintain & Consolidate Memory periodically, from the JarNet mailbox
    # -------------------------------------------------------------------------
    local now ; now=$(date +%s)
    if (( now - last_consolidation >= consolidation_interval )); then
      mailbox_consolidate
      last_consolidation=$now
    fi
  done
}

# -----------------------------------------------------------------------------
# Help / Usage Functions
# -----------------------------------------------------------------------------

print_help() {
  # Get all supported providers
  local all_providers ; all_providers=$(get_all_providers)

  # Format providers list cleanly wrapped to terminal width (with 2 spaces indent)
  local fold_width ; fold_width=$(($(get_term_width) > 80 ? 76 : $(get_term_width) - 6))
  local providers_list ; providers_list=$(echo "$all_providers" | fold -s -w "$fold_width" | sed -e 's/[[:space:]]*$//' -e 's/^/  /')

  show_banner
  cat <<EOF
${ANSI_BOLD}${CLR_B_CYAN}USAGE:${ANSI_RESET}
  $SCRIPT_FILE [options] [commands] [prompt] [file1] [file2]

${ANSI_BOLD}${CLR_B_YELLOW}SUPPORTED PROVIDERS:${ANSI_RESET}
${CLR_B_WHITE}${providers_list}${ANSI_RESET}

${ANSI_BOLD}${CLR_B_YELLOW}OPTIONS / FLAGS:${ANSI_RESET}
  ${CLR_B_GREEN}-h, --help${ANSI_RESET}                 Show this help screen and exit
  ${CLR_B_GREEN}-l, --listen <host:port>${ANSI_RESET}   Set Ollama / llama.cpp server <host:port>
  ${CLR_B_GREEN}--no-jarnet${ANSI_RESET}                Disable automatic JarNet service starting
  ${CLR_B_GREEN}--no-tor${ANSI_RESET}                   Disable forced Tor network routing
  ${CLR_B_GREEN}--lang <code>${ANSI_RESET}              Set AI audio language (fr,en,de,it,etc...)
  ${CLR_B_GREEN}--detect <type>${ANSI_RESET}            Set AI automatic media detection (images, videos, all, off)
  ${CLR_B_GREEN}--backend <type>${ANSI_RESET}           Set AI backend (ollama, llamacpp, external)
  ${CLR_B_GREEN}--provider <name>${ANSI_RESET}          Set AI external provider
  ${CLR_B_GREEN}--fallback <provider>${ANSI_RESET}      Set AI fallback provider
  ${CLR_B_GREEN}--image <provider>${ANSI_RESET}         Set AI image engine provider
  ${CLR_B_GREEN}--video <provider>${ANSI_RESET}         Set AI video engine provider
  ${CLR_B_GREEN}--voice <provider>${ANSI_RESET}         Set AI voice engine provider
  ${CLR_B_GREEN}--speech <provider>${ANSI_RESET}        Set AI speech engine provider
  ${CLR_B_GREEN}--model <name>${ANSI_RESET}             Set AI model name to use
  ${CLR_B_GREEN}--preview <value>${ANSI_RESET}          Set AI image rendering in terminal (on, off) -- default: $IMAGE_PREVIEW
  ${CLR_B_GREEN}--thinking <value>${ANSI_RESET}         Set AI model reasoning display (on, off) -- default: $REASONING_DISPLAY
  ${CLR_B_GREEN}--effort <level>${ANSI_RESET}           Set AI model reasoning effort (none, minimal, low, medium, high, xhigh, max) -- default: $REASONING_EFFORT
  ${CLR_B_GREEN}--memory <type>${ANSI_RESET}            Set AI memory structure type (full, index) -- default: $MEMORY_STRUCTURE_TYPE
  ${CLR_B_GREEN}--status <value>${ANSI_RESET}           Set Tor status bar display (on, off)
  ${CLR_B_GREEN}--server <type>${ANSI_RESET}            Start backend API server (ollama, llamacpp, whispercpp, web)
  ${CLR_B_GREEN}--launch <app> [path]${ANSI_RESET}      Start given application with existing backend / provider
  ${CLR_B_GREEN}--mode <name>${ANSI_RESET}              Start in given mode (auto, chat, simple, multi, etc...)
  ${CLR_B_GREEN}--auto${ANSI_RESET}                     Start non-interactive mode for Agent-2-Agent communications
  ${CLR_B_GREEN}--chat${ANSI_RESET}                     Start interactive conversational chat mode
  ${CLR_B_GREEN}--multi${ANSI_RESET}                    Start complex multi-agent analysis pipeline
  ${CLR_B_GREEN}--simple${ANSI_RESET}                   Start lightweight single-agent inference pipeline
  ${CLR_B_GREEN}--balance${ANSI_RESET}                  List available balance per configured providers
  ${CLR_B_GREEN}--models${ANSI_RESET}                   List models supported by current active provider
  ${CLR_B_GREEN}--clear${ANSI_RESET}                    Wipe conversational memory and dynamic session logs
  ${CLR_B_GREEN}--commit${ANSI_RESET}                   Force cognitive state / memory consolidation to disk
  ${CLR_B_GREEN}--zdr${ANSI_RESET}                      Force ZDR policy to be applied on external providers
  ${CLR_B_GREEN}--keys, --init${ANSI_RESET}             Configure and manage encrypted cloud provider API keys
  ${CLR_B_GREEN}--migrate [--apply]${ANSI_RESET}        Migrate master key file to new format

${ANSI_BOLD}${CLR_B_YELLOW}COMMANDS:${ANSI_RESET}
  ${CLR_B_GREEN}help${ANSI_RESET}                       Show this help screen and exit
  ${CLR_B_GREEN}listen <host:port>${ANSI_RESET}         Set Ollama / llama.cpp server <host:port>
  ${CLR_B_GREEN}no-jarnet${ANSI_RESET}                  Disable automatic JarNet service starting
  ${CLR_B_GREEN}no-tor${ANSI_RESET}                     Disable forced Tor network routing
  ${CLR_B_GREEN}lang <code>${ANSI_RESET}                Set AI audio language (fr,en,de,it,etc...)
  ${CLR_B_GREEN}detect <type>${ANSI_RESET}              Set AI automatic media detection (images, videos, all, off)
  ${CLR_B_GREEN}backend <type>${ANSI_RESET}             Set AI backend (ollama, llamacpp, external)
  ${CLR_B_GREEN}provider <name>${ANSI_RESET}            Set AI external provider
  ${CLR_B_GREEN}fallback <provider>${ANSI_RESET}        Set AI fallback provider
  ${CLR_B_GREEN}image <provider>${ANSI_RESET}           Set AI image engine provider
  ${CLR_B_GREEN}video <provider>${ANSI_RESET}           Set AI video engine provider
  ${CLR_B_GREEN}voice <provider>${ANSI_RESET}           Set AI voice engine provider
  ${CLR_B_GREEN}speech <provider>${ANSI_RESET}          Set AI speech engine provider
  ${CLR_B_GREEN}model <name>${ANSI_RESET}               Set AI model name to use
  ${CLR_B_GREEN}preview <value>${ANSI_RESET}            Set AI image rendering in terminal (on, off) -- default: $IMAGE_PREVIEW
  ${CLR_B_GREEN}thinking <value>${ANSI_RESET}           Set AI model reasoning display (on, off) -- default: $REASONING_DISPLAY
  ${CLR_B_GREEN}effort <level>${ANSI_RESET}             Set AI model reasoning effort (none, minimal, low, medium, high, xhigh, max) -- default: $REASONING_EFFORT
  ${CLR_B_GREEN}memory <type>${ANSI_RESET}              Set AI memory structure type (full, index) -- default: $MEMORY_STRUCTURE_TYPE
  ${CLR_B_GREEN}status <value>${ANSI_RESET}             Set Tor status bar display (on, off)
  ${CLR_B_GREEN}server <type>${ANSI_RESET}              Start backend API server (ollama, llamacpp, whispercpp, web)
  ${CLR_B_GREEN}launch <app> [path]${ANSI_RESET}        Start given application with existing backend / provider
  ${CLR_B_GREEN}mode <name>${ANSI_RESET}                Start in given mode (auto, chat, simple, multi, etc...)
  ${CLR_B_GREEN}auto${ANSI_RESET}                       Start non-interactive mode for Agent-2-Agent communications
  ${CLR_B_GREEN}chat${ANSI_RESET}                       Start interactive conversational chat mode
  ${CLR_B_GREEN}multi${ANSI_RESET}                      Start complex multi-agent analysis pipeline
  ${CLR_B_GREEN}simple${ANSI_RESET}                     Start lightweight single-agent inference pipeline
  ${CLR_B_GREEN}balance${ANSI_RESET}                    List available balance per configured providers
  ${CLR_B_GREEN}models${ANSI_RESET}                     List models supported by current active provider
  ${CLR_B_GREEN}clear${ANSI_RESET}                      Wipe conversational memory
  ${CLR_B_GREEN}commit${ANSI_RESET}                     Force dynamic session memory consolidation
  ${CLR_B_GREEN}zdr${ANSI_RESET}                        Force ZDR policy to be applied on external providers
  ${CLR_B_GREEN}keys, init${ANSI_RESET}                 Configure and manage encrypted API keys
  ${CLR_B_GREEN}migrate [--apply]${ANSI_RESET}          Migrate master key file to new format
EOF
  echo -e "${CLR_B_BLACK}$(draw_line "─" "$(get_term_width)")${ANSI_RESET}"
  exit 0
}

print_usage() {
  echo -e "\n${CLR_B_RED}${ICON_ERROR} Error: No arguments provided.${ANSI_RESET}"
  echo -e "${CLR_B_WHITE}Usage:${ANSI_RESET} $SCRIPT_FILE <prompt> <input-file-1> <input-file-2>"
  echo -e "  • For Agent-2-Agent mode:   ${CLR_B_GREEN}auto/--auto${ANSI_RESET}"
  echo -e "  • For conversational chat:  ${CLR_B_GREEN}chat/--chat${ANSI_RESET}"
  echo -e "  • To clear cached memory:   ${CLR_B_GREEN}clear/--clear${ANSI_RESET}"
  echo -e "  • To consolidate context:   ${CLR_B_GREEN}commit/--commit${ANSI_RESET}\n"
  exit 1
}

# -----------------------------------------------------------------------------
# Init Functions
# -----------------------------------------------------------------------------

# Parse CLI arguments
parse_cli_args() {
  while [[ $# -ne 0 ]]; do
    case $1 in
      -h|--help|help) print_help ;;
      --keys|keys|--init|init)
        init_key_chest
        if [[ "${2:-}" == "migrate" ]]; then
          migrate_key_chest "${3:-}"
          exit $?
        fi
        manage_keys
        exit 0
      ;;
      --migrate|migrate)
        init_key_chest
        migrate_key_chest "${2:-}"
        exit $?
      ;;
      -l|--listen|listen) LISTEN_ADDR_PORT="${2:-}"; shift 2 ;;
      --no-jarnet|no-jarnet) START_JARNET=false ; shift ;;
      --no-tor|no-tor) USE_TOR=false ; shift ;;
      --zdr|zdr) ZDR_ENFORCED=true ; shift ;;
      --clear|clear) clear_memory ; exit 0 ;;
      --launch|launch)
        # Call Tor network handler
        [[ $USE_TOR == true ]] && handle_tor

        # Launch external app
        launch_ext_app "$2" "$3"
        exit $?
      ;;
      --commit|commit) check_and_trigger_heartbeat "true" ; exit 0 ;;
      --balance|balance)
        # Call Tor network handler
        [[ $USE_TOR == true ]] && handle_tor

        # Show available balance
        list_provider_balance
        exit 0
      ;;
      --models|models)
        # Call Tor network handler
        [[ $USE_TOR == true ]] && handle_tor

        # Show available models
        list_provider_models "$2" "$3"
        exit 0
      ;;
      --lang|lang) AUDIO_LANG="${2:-}" ; shift 2 ;;
      --backend|backend) BACKEND="${2:-}" ; shift 2 ;;
      --provider|provider) PROVIDER="${2:-}" ; shift 2 ;;
      --fallback|fallback) FALLBACK_PROVIDER="${2:-}" ; shift 2 ;;
      --image|image) IMAGE_PROVIDER="${2:-}" ; shift 2 ;;
      --video|video) VIDEO_PROVIDER="${2:-}" ; shift 2 ;;
      --voice|voice) VOICE_PROVIDER="${2:-}" ; shift 2 ;;
      --speech|speech) SPEECH_PROVIDER="${2:-}" ; shift 2 ;;
      --model|model) USER_MODEL="${2:-}" ; shift 2 ;;
      --preview|preview) IMAGE_PREVIEW="${2:-}" ; shift 2 ;;
      --thinking|thinking) REASONING_DISPLAY="${2:-}" ; shift 2 ;;
      --effort|effort)
        is_valid_effort "${2:-}" || error "Unsupported reasoning effort '${2:-}' — supported: ${REASONING_EFFORT_LEVELS[*]}"
        REASONING_EFFORT="${2:-}" ; shift 2
      ;;
      --memory|memory) MEMORY_STRUCTURE_TYPE="${2:-}" ; shift 2 ;;
      --detect|detect) DETECT_MODE="${2:-}" ; shift 2 ;;
      --status|status) STATUS_BAR="${2:-}" ; shift 2 ;;
      --mode|mode) RUN_MODE="${2:-}" ; shift 2 ;;
      --auto|auto) RUN_MODE="auto" ; shift ;;
      --chat|chat) RUN_MODE="chat" ; shift ;;
      --multi|multi) RUN_MODE="multi" ; shift ;;
      --simple|simple) RUN_MODE="simple" ; shift ;;
      --server|server)
        RUN_MODE="server" ; shift
        SERVER_MODE="$1" ; shift
        [[ ! $SERVER_MODE == "web" ]] && BACKEND="$SERVER_MODE"
      ;;
      --thc|thc)
        log
        cat <<EOF
         _____ _   _  ____
        |_   _| | | |/ ___|
          | | | |_| | |
          | | |  _  | |___
          |_| |_| |_|\____|

EOF
        log "-= The Hacker's Choice since 1995 =-"
        log
        log "Greetings to my friends from the THC group!"
        log
        log "Skyper, 0xD1G, Saber, Messede, NumeX, Extencil, CB, Matthew, Sam Lowry"
        log
        log "And to other legends like:"
        log
        log "Van Hauser, Fyodor, TMZ and all others from Phrack"
        log
        log "You guys rock! \m/"
        log
        log "Thank you so much for your support and for the fun in the group!"
        log
        exit 0
      ;;
      *) break ;;
    esac
  done
  USER_PROMPT="$1"
  INPUT_FILE="$2"
  INPUT_FILE2="$3"
}

# Start the plugins given by name, when they are enabled
init_plugins() {
  local p
  for p in "$@"; do
    case $p in
      jarnet) if [[ $RUN_MODE == "chat" && $START_JARNET == true ]]; then jarnet_start ; fi ;;
      avatar) if [[ ( $RUN_MODE == "chat" || $RUN_MODE == "auto" ) && $AVATAR_ENABLED == true ]]; then avatar_start ; fi ;;
           *) error "Unknown plugin defined: $p" ;;
    esac
  done
}

# Initialize pipeline core
init_core() {
  local quant_upper ; quant_upper=$(to_upper "$QUANTIZATION")

  # Clean stale temp state from crashed sessions
  [[ -e $TEMP_STATE_FILE ]] && rm -f "$TEMP_STATE_FILE"

  # Set authentication tag
  set_auth_tag

  # Set initial terminal width
  set_term_width

  # Fix Emojis/Icons for Termux
  if is_termux; then
    ICON_INFO="ℹ️  "
  fi

  # Fix Iterations for Termux (creates key migration issues)
  # if is_termux; then
  #   PBKDF_ITERATIONS=$((PBKDF_ITERATIONS/2))
  # fi

  # Create required folders
  create_local_model_cache
  create_local_data_store

  # Setup core
  set_core_handlers
  set_console_title "${AI_NAME}: Initializing..."
  set_listen_interface
  set_keep_alive
  set_cpu_cores
  set_base_tools
  set_api_provider

  # Define right chat model
  set_chat_model

  # Define right vision model
  set_vision_model

  # Set current state
  set_state

  # Set system prompt based on defined models
  set_system_prompt

  # Generate self architecture file
  generate_self_architecture

  [[ ! -r $BASE_TOOLS ]] && error "Missing '$BASE_TOOLS' file."

  # Call Tor network handler
  [[ $USE_TOR == true ]] && handle_tor

  # Providers refusing Tor are reached directly through their own "tor" field
  notify_tor_user

  # Load API keys only for external backend
  if [[ $BACKEND == "external" && $PROVIDER_API_AUTH == true ]]; then
    # Try loading from the encrypted key chest first
    load_provider_key

    # Pre-flight check: if no key is configured, prompt user or fail
    if [[ -z $PROVIDER_API_KEY ]]; then
      if [[ -t 0 && $RUN_MODE == "chat" ]]; then
        # Running interactively in Chat mode, prompt user to configure keys
        log_warn "Missing cloud credentials for provider: ${CLR_B_YELLOW}${PROVIDER}${ANSI_RESET}."
        interactive_key_setup "$PROVIDER"
        # Reload key after interactive setup (already done in 'interactive_key_setup' now)
        # if has_provider_key "$PROVIDER"; then
        #   PROVIDER_API_KEY=$(decrypt_provider_key "$PROVIDER" 2>/dev/null)
        # fi
      fi
    fi

    # If still empty, trigger error
    if [[ -z $PROVIDER_API_KEY ]]; then
      error "Missing cloud credentials. Configure keys using './cli.sh --keys' or set up legacy '$CREDENTIALS' file."
    fi
  fi

  # Download models when necessary
  [[ ! $BACKEND == "external" && ! $RUN_MODE == "server" ]] && PULL_MODELS=true
  [[ $PULL_MODELS == true ]] && download_local_models

  # Start JarNet when enabled ('auto' mode starts it by itself)
  init_plugins jarnet
}

# -----------------------------------------------------------------------------
# Direct Execution Logic
# -----------------------------------------------------------------------------

# Export project root
export AIDE_ROOT

# Export defined AI name / gender
export AI_NAME AI_GENDER

# Export defined avatar name / state
export AVATAR_NAME AVATAR_SIZE AVATAR_WALK

# Resolve Segfault platform specific issue (took more than 8h to find out and solve)
# Thanks Skyper for the indirect challenge to solve xD
#
# See: https://thc.org/segfault for more details.
#
# Cause: on segfault, 'curl' is replaced by the '_curlhl()' alias that redirects
#        'curl' output to '&3' when 'NOCOLOR' is not defined. This breaks the
#        code in 'plugins/jarnet/jarnet.sh' when 'curl' is called.
#
# Solution: simply export 'NOCOLOR=1' at init and remove it on exit to preserve
#           the segfault experience created by Skyper and the THC group members
#           who have contributed to the segfault project and worked hard on it.
export NOCOLOR=1

# Check required dependencies
check_deps

# Load required libraries
load_libs

# Set the paths given to the model
set_run_paths

# Load config
load_config_file

# Load tor config
load_tor_config || error "Missing Tor config file."

# Set terminal dimensions
set_term_width

# Set temp dir and files
set_temp_dir
set_temp_files

# Set core handlers to be consumed
set_core_handlers

# Detect window resize
trap set_term_width WINCH

# Decide what to do
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  # Parse received flags
  parse_cli_args "$@"

  # Arm cleanup ONLY for real runs (--help/parse errors exit above, Tor untouched)
  trap cleanup_the_mess EXIT TERM

  # Self-explanatory :P
  init_core

  # Mode selector
  if [[ $RUN_MODE == "server" ]]; then
    serve
  elif [[ $RUN_MODE == "auto" ]]; then
    run_agent
  else
    run_one_shot_pipeline
  fi
fi
