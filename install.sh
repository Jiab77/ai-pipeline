#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# install.sh — Project installer and updater
# ==============================================================================
# Installs or updates the AI pipeline. Missing runtime dependencies are
# installed for real: package manager first, then pinned and checksum-verified
# prebuilt binaries, then cargo. Creates the 'aide' launcher and puts it on the
# PATH. Every change to the system is shown before it runs and confirmed
# (the package manager's own prompt, or ours), unless --yes is given.
#
# Usage: install.sh [-y|--yes] [-c|--check | -u|--update | -h|--help]
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.3.4
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x
set -o pipefail

# -----------------------------------------------------------------------------
# Configuration
# -----------------------------------------------------------------------------

PROJECT_URL="https://github.com/jiab77/ai-pipeline"
AI_NAME="A.I.D.E"
BIN_NAME="aide"
CLI_FILE="cli.sh"

# Commands the pipeline uses (command names: packages are resolved at run time)
BIN_DEPS=("git" "curl" "tor" "glow" "figlet" "awk" "sed" "openssl" "iconv" "jq" "htmlq" "websocat" "curl-impersonate" "socat" "ffmpeg" "ffprobe" "exiftool" "chafa" "file" "grep" "cut" "tr" "printf")
BIN_DEPS_LINUX=("arecord")                        # Mic recording (Alt+V), desktop Linux only
BIN_DEPS_TERMUX=("adb" "nmap" "termux-clipboard-get")    # termux-api provides the termux-* commands, nmap finds the wireless ADB port (web-browse)
BIN_DEPS_WSL=("chromium")                         # web_browse: WSL comes without any Linux browser

# Browsers web_browse can drive (same names as in tools/web-browse.sh): one of them is enough
BROWSERS=("brave" "brave-browser" "brave-browser-stable" "chromium" "chromium-browser" "google-chrome" "google-chrome-stable" "google-chrome-beta" "chrome")

# Commands that may be built with cargo when neither a package nor a prebuilt binary provides them
# (any command listed in PREBUILTS below is tried as a prebuilt binary first)
CRATE_DEPS=("htmlq" "websocat")

# Pinned prebuilt binaries: "command|os|arch|sha256|url|archive member (empty = raw binary)"
# - htmlq publishes no checksum: its digest was computed from the release asset (2026-12-07)
# - websocat and curl-impersonate digests are the ones GitHub publishes for each asset
# - websocat_nossl on armv7 Linux: no TLS, enough for web_browse (CDP over ws://127.0.0.1)
PREBUILTS=(
  "htmlq|linux|x86_64|4f63c8d9d835aa1f18f472da2eb5fc88295ede6aebcc7949fd428403707fc74a|https://github.com/mgdm/htmlq/releases/download/v0.4.0/htmlq-x86_64-linux.tar.gz|htmlq"
  "websocat|linux|x86_64|cd26f92cb507f620e2d54fe6e126f4dc191f3eee90f2b53bccf07eac0645ec84|https://github.com/vi/websocat/releases/download/v1.14.2/websocat.x86_64-unknown-linux-musl|"
  "websocat|linux|aarch64|cdd6b0bee24c81c537cb9ef257b433625355e0bbe002235f8df1e70acbd2c1dd|https://github.com/vi/websocat/releases/download/v1.14.2/websocat.aarch64-unknown-linux-musl|"
  "websocat|linux|armv7|b4f304813d6d3b64b68a55f8e31e5bdde8d4352689677665b327c1448f2a5a99|https://github.com/vi/websocat/releases/download/v1.14.2/websocat_nossl.arm-unknown-linux-musleabi|"
  "websocat|android|aarch64|dcc0c235ef385831b2ddb7734dab4ad024c95108218effee586ff93dadb3af3b|https://github.com/vi/websocat/releases/download/v1.14.2/websocat.aarch64-linux-android|"
  "websocat|android|armv7|7661e3c6c47e96fb100d4d225ffbeea6e900f4e8dabd840e7314d68b0c971012|https://github.com/vi/websocat/releases/download/v1.14.2/websocat.armv7-linux-androideabi|"
  "curl-impersonate|linux|x86_64|bc9bd2522fe1850dd54c0fff189c8dd606df3f222ab2a905f2dd255123c3f495|https://github.com/lexiforest/curl-impersonate/releases/download/v2.3.2/curl-impersonate-v2.3.2.x86_64-linux-gnu.tar.gz|curl-impersonate"
  "curl-impersonate|linux|aarch64|35a351db883f5ce82945bd8280c727b08e27aa48594d4eb9e091d8c80e936d52|https://github.com/lexiforest/curl-impersonate/releases/download/v2.3.2/curl-impersonate-v2.3.2.aarch64-linux-gnu.tar.gz|curl-impersonate"
  "curl-impersonate|linux|armv7|a5bc29ea22c15286d8cecfed601cd222f569cd734a8d17232aece7bea0e6fe42|https://github.com/lexiforest/curl-impersonate/releases/download/v2.3.2/curl-impersonate-v2.3.2.arm-linux-gnueabihf.tar.gz|curl-impersonate"
  "curl-impersonate|android|aarch64|89485c596d8122af8b64f7dd938a41f377e28b3145baaad46a6c83c6528b4a14|https://github.com/lexiforest/curl-impersonate/releases/download/v2.3.2/curl-impersonate-v2.3.2.aarch64-linux-android.tar.gz|curl-impersonate"
  "curl-impersonate|android|armv7|b653d1634fb0a59f0079cc9b37c8b991c2de3633481a443a697ab1f8f4a4eec1|https://github.com/lexiforest/curl-impersonate/releases/download/v2.3.2/curl-impersonate-v2.3.2.armv7-linux-android.tar.gz|curl-impersonate"
  "curl-impersonate|android|x86_64|621dbef84b4817ae8031279fae1e8aa4769262d9a4895cda7659e27a523799a1|https://github.com/lexiforest/curl-impersonate/releases/download/v2.3.2/curl-impersonate-v2.3.2.x86_64-linux-android.tar.gz|curl-impersonate"
)

# Homebrew's official installer. Homebrew dropped Intel Macs, and its installer aborts
# on any CPU but arm64: on Intel Macs that check (and nothing else) is removed before
# it runs. Homebrew itself is not modified: 'brew install' works as usual.
BREW_INSTALLER_URL="https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"
BREW_CPU_ABORT="only supported on Apple Silicon"

# -----------------------------------------------------------------------------
# Internals
# -----------------------------------------------------------------------------

SCRIPT_VERSION="0.3.4"
PROJECT_DIR="${PROJECT_URL##*/}"
INSTALL_DIR="${HOME}/${PROJECT_DIR}"
BIN_DIR="${HOME}/.local/bin"
CARGO_BIN_DIR="${HOME}/.cargo/bin"
LAUNCHER_MARK="aide launcher, created by install.sh"
RC_MARK="added by the ${BIN_NAME} installer"
ASSUME_YES=false
IS_UPDATE=false
WORK_DIR=""
ORIG_PATH="$PATH"                               # The user's PATH, before this script extends its own

# Set by detect_platform
PLATFORM=""                                     # debian | arch | macos | termux | other
PKG_MANAGER=""                                  # apt | pacman | brew | (empty)
OS=""                                           # linux | android | darwin
ARCH=""                                         # x86_64 | aarch64 | armv7 | raw uname -m
SUDO=()
BREW_PREFIXES=("/opt/homebrew" "/usr/local")
BREW_BIN_DIR=""                                 # Set by find_brew
PATHS_FILE="/etc/paths"                         # macOS path_helper sources
PATHS_DIR="/etc/paths.d"

# Set by resolve_deps
MISSING=()
PKGS=()
PREBUILT_PLAN=()
CRATE_PLAN=()
UNRESOLVED=()
CARGO_USED=false

# Set by add_to_path when it writes to a startup file
RELOAD_HINT=""

# -----------------------------------------------------------------------------
# Terminal Formatting
# -----------------------------------------------------------------------------

ANSI_RESET="[0m"
CLR_DIM="[2m"
CLR_B_RED="[91m"
CLR_B_GREEN="[92m"
CLR_B_YELLOW="[93m"
CLR_B_MAGENTA="[95m"
CLR_B_CYAN="[96m"
CLR_B_WHITE="[97m"

ICON_INFO="ℹ️ "
ICON_SUCCESS="✅"
ICON_WARNING="⚠️ "
ICON_ERROR="❌"

# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------

# Logging
log() { echo -e "$*" >&2; }
log_info() { log "${CLR_B_CYAN}${ICON_INFO}${ANSI_RESET} ${CLR_B_WHITE}$*${ANSI_RESET}"; }
log_success() { log "${CLR_B_GREEN}${ICON_SUCCESS}${ANSI_RESET} ${CLR_B_GREEN}$*${ANSI_RESET}"; }
log_warn() { log "${CLR_B_YELLOW}${ICON_WARNING}${ANSI_RESET} ${CLR_B_YELLOW}$*${ANSI_RESET}"; }
log_error() { log "${CLR_B_RED}${ICON_ERROR}${ANSI_RESET} ${CLR_B_RED}[ERROR] $*${ANSI_RESET}"; }

# Log and exit
error() {
  log_error "$*"
  exit 255
}

# System
is_macos() { [[ $OSTYPE == darwin* ]]; }

is_termux() {
  [[ -n "${TERMUX_VERSION:-}" ]] && return 0
  [[ -d "/data/data/com.termux" ]] && return 0
  return 1
}

is_wsl() {
  [[ -n "${WSL_DISTRO_NAME:-}" ]] && return 0
  [[ -r /proc/sys/kernel/osrelease && $(</proc/sys/kernel/osrelease) == *[Mm]icrosoft* ]]
}

has_cmd() { command -v "$1" >/dev/null 2>&1; }

has_browser() {
  local cmd
  for cmd in "${BROWSERS[@]}"; do
    has_cmd "$cmd" && return 0
  done
  return 1
}

path_has() { [[ ":$ORIG_PATH:" == *":$1:"* ]]; }

# Folders this script installs into, visible to its own lookups
extend_path() {
  export PATH="${BIN_DIR}:${CARGO_BIN_DIR}:${ORIG_PATH}"
}

has_tty() { { : < /dev/tty; } 2>/dev/null; }

# Interactive tools (package managers) read their prompt from stdin:
# under 'curl | bash' stdin is the script, so they get the terminal instead
run_interactive() {
  if [[ $ASSUME_YES == true ]]; then
    run_cmd "$@" < /dev/null
  elif has_tty; then
    run_cmd "$@" < /dev/tty
  else
    log_warn "No terminal to answer '$1': skipped (rerun with --yes to accept)."
    return 1
  fi
}

set_console_title() {
  echo -ne "\033]0;$1\007" >&2
}

# Digest chain: GNU first, BSD 'shasum' next, 'openssl' as last resort (reads stdin)
_sha256sum() {
  if has_cmd sha256sum; then
    sha256sum
  elif has_cmd shasum; then
    shasum -a 256
  else
    openssl dgst -sha256 | awk '{print $NF}'
  fi
}

# Shows a command, then runs it
run_cmd() {
  log "${CLR_DIM}\$ $*${ANSI_RESET}"
  "$@"
}

# Yes/no question, read from the terminal: under 'curl | bash' stdin is the script itself
confirm() {
  local answer=""
  [[ $ASSUME_YES == true ]] && return 0
  if ! has_tty; then
    log_warn "No terminal to ask: '$1' skipped (rerun with --yes to accept)."
    return 1
  fi
  printf '\n%s [Y/n] ' "$1" > /dev/tty
  read -r answer < /dev/tty
  case $answer in
    ""|[yY]|[yY][eE][sS]) return 0 ;;
    [nN]|[nN][oO]) return 1 ;;
    *) log_warn "Unrecognized answer $(printf '%q' "$answer"): taken as no." ; return 1 ;;
  esac
}

# -----------------------------------------------------------------------------
# Functions
# -----------------------------------------------------------------------------

# Clickable link: same as create_link in lib/ui.sh, this script runs without the other files
create_link() { printf '\e]8;;%s\e\\%s\e]8;;\e\\\n' "$1" "$2"; }

show_banner() {
  local launch_mode="Install"
  [[ $IS_UPDATE == true ]] && launch_mode="Update"
  echo -e "${CLR_B_MAGENTA}"
  if has_cmd figlet; then
    figlet <<<"$AI_NAME"
  else
    cat << 'EOF'
    _      ___   ____   _____
   / \    |_ _| |  _ \ | ____|
  / _ \    | |  | | | ||  _|
 / ___ \ _ | | _| |_| || |___
/_/   \_(_)___(_)____(_)_____|

EOF
  fi
  echo -e "${CLR_B_CYAN}🔮 ${AI_NAME} $launch_mode Script | Version $SCRIPT_VERSION 🔮${ANSI_RESET}"
  echo -e "${CLR_DIM}Lead: Jiab77 | AI Sorcerers: $(create_link "https://github.com/aide-agent-007" "Jarvis") / $(create_link "https://github.com/claude" "Claude")${ANSI_RESET}\n"
}

print_help() {
  show_banner
  cat <<EOF

Usage: install.sh [flags]
Flags:

  -h | --help | help              Print this message and exit
  -c | --check | check            Report dependencies and PATH, change nothing
  -u | --update | update          Update existing repo and exit
  -y | --yes                      Accept every confirmation (non-interactive)
EOF
  exit 0
}

# --- Platform -----------------------------------------------------------------

detect_platform() {
  local key value os_ids=""

  if is_termux; then
    PLATFORM="termux" ; PKG_MANAGER="apt" ; OS="android"
  elif is_macos; then
    PLATFORM="macos" ; OS="darwin"
    find_brew && PKG_MANAGER="brew"
  else
    OS="linux"
    # Read ID and ID_LIKE only: never source a system file into this shell
    if [[ -r /etc/os-release ]]; then
      while IFS='=' read -r key value; do
        case $key in
          ID|ID_LIKE) value="${value//\"/}" ; os_ids+=" ${value}" ;;
        esac
      done < /etc/os-release
    fi
    case $os_ids in
      *debian*|*ubuntu*) PLATFORM="debian" ; PKG_MANAGER="apt" ;;
      *arch*) PLATFORM="arch" ; PKG_MANAGER="pacman" ;;
      *) PLATFORM="other" ;;
    esac
  fi

  ARCH=$(uname -m)
  case $ARCH in
    x86_64|amd64) ARCH="x86_64" ;;
    aarch64|arm64) ARCH="aarch64" ;;
    armv7*|armv8l) ARCH="armv7" ;;   # armv8l: 32-bit userland on a 64-bit kernel
  esac

  # Root, Termux and Homebrew install without sudo
  SUDO=()
  if [[ $EUID -ne 0 && ( $PLATFORM == "debian" || $PLATFORM == "arch" ) ]]; then
    SUDO=("sudo")
  fi
}

# --- Dependency resolution ----------------------------------------------------

# Package names that may provide a command, tried in order against the index
set_pkg_candidates() {
  case $1 in
    exiftool) PKG_CANDIDATES=("libimage-exiftool-perl" "perl-image-exiftool" "exiftool") ;;
    ffprobe) PKG_CANDIDATES=("ffmpeg") ;;
    adb) PKG_CANDIDATES=("android-tools" "adb") ;;
    termux-clipboard-get) PKG_CANDIDATES=("termux-api") ;;
    arecord) PKG_CANDIDATES=("alsa-utils") ;;
    chromium) PKG_CANDIDATES=("chromium" "chromium-browser") ;;   # Ubuntu: chromium-browser installs the snap
    iconv) PKG_CANDIDATES=("libc-bin" "glibc" "iconv" "libiconv") ;;
    cargo) PKG_CANDIDATES=("cargo" "rust") ;;
    curl-impersonate) PKG_CANDIDATES=("lexiforest/tap/curl-impersonate" "curl-impersonate") ;;   # Homebrew tap on macOS
    *) PKG_CANDIDATES=("$1") ;;
  esac
}

pkg_available() {
  case $PKG_MANAGER in
    apt) [[ -n $(apt-cache show "$1" 2>/dev/null) ]] ;;   # A name without a real package succeeds too, but prints nothing
    pacman) pacman -Si "$1" >/dev/null 2>&1 ;;
    brew) brew info --formula "$1" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# Adds the first available package for a command to PKGS (deduplicated)
resolve_pkg() {
  local pkg known
  [[ -z $PKG_MANAGER ]] && return 1
  set_pkg_candidates "$1"
  for pkg in "${PKG_CANDIDATES[@]}"; do
    if pkg_available "$pkg"; then
      for known in "${PKGS[@]}"; do
        [[ $known == "$pkg" ]] && return 0
      done
      PKGS+=("$pkg")
      [[ $pkg == "chromium-browser" ]] && PKGS+=("chromium-browser-l10n" "chromium-codecs-ffmpeg-extra")   # The set tested on WSL
      return 0
    fi
  done
  return 1
}

find_prebuilt() {
  local entry
  PREBUILT=""
  for entry in "${PREBUILTS[@]}"; do
    if [[ $entry == "$1|$OS|$ARCH|"* ]]; then
      PREBUILT="$entry"
      return 0
    fi
  done
  return 1
}

is_crate_dep() {
  local crate
  for crate in "${CRATE_DEPS[@]}"; do
    [[ $1 == "$crate" ]] && return 0
  done
  return 1
}

# Builds the cargo command for a crate: binstall on Termux, --locked on ARM boards
set_cargo_cmd() {
  if [[ $PLATFORM == "termux" ]]; then
    CARGO_CMD=("cargo-binstall")
    [[ $ASSUME_YES == true ]] && CARGO_CMD+=("--no-confirm")
    CARGO_CMD+=("$1")
  else
    case $ARCH in
      aarch64|arm*) CARGO_CMD=("cargo" "install" "--locked" "$1") ;;
      *) CARGO_CMD=("cargo" "install" "$1") ;;
    esac
  fi
}

# Missing commands, then how each one will be provided
resolve_deps() {
  local cmd tool
  local -a deps ; deps=("${BIN_DEPS[@]}")
  case $PLATFORM in
    termux) deps+=("${BIN_DEPS_TERMUX[@]}") ;;
    debian|arch|other) deps+=("${BIN_DEPS_LINUX[@]}") ;;
  esac
  is_wsl && ! has_browser && deps+=("${BIN_DEPS_WSL[@]}")

  MISSING=() ; PKGS=() ; PREBUILT_PLAN=() ; CRATE_PLAN=() ; UNRESOLVED=() ; CARGO_USED=false
  for cmd in "${deps[@]}"; do
    has_cmd "$cmd" || MISSING+=("$cmd")
  done

  for cmd in "${MISSING[@]}"; do
    if resolve_pkg "$cmd"; then
      continue
    elif find_prebuilt "$cmd"; then
      PREBUILT_PLAN+=("$PREBUILT")
    elif is_crate_dep "$cmd"; then
      CRATE_PLAN+=("$cmd")
    else
      UNRESOLVED+=("$cmd")
    fi
  done

  # The cargo route needs its own tool: cargo-binstall alone on Termux (no Rust stack)
  if [[ ${#CRATE_PLAN[@]} -gt 0 ]]; then
    CARGO_USED=true
    tool="cargo"
    [[ $PLATFORM == "termux" ]] && tool="cargo-binstall"
    if ! has_cmd "$tool"; then
      resolve_pkg "$tool" || UNRESOLVED+=("$tool")
    fi
  fi
}

show_plan() {
  local entry cmd
  if [[ ${#PKGS[@]} -gt 0 ]]; then
    log_info "Packages (${PKG_MANAGER}): ${PKGS[*]}"
  fi
  for entry in "${PREBUILT_PLAN[@]}"; do
    IFS='|' read -r cmd _ <<< "$entry"
    log_info "Prebuilt binary, pinned and SHA-256 verified: ${cmd} (${entry##*/})"
  done
  for cmd in "${CRATE_PLAN[@]}"; do
    set_cargo_cmd "$cmd"
    log_info "Built with cargo: ${CARGO_CMD[*]}"
  done
  if [[ ${#UNRESOLVED[@]} -gt 0 ]]; then
    log_warn "Not available from ${PKG_MANAGER:-any package manager} here, install manually: ${UNRESOLVED[*]}"
  fi
}

# --- Homebrew -----------------------------------------------------------------

# brew on the PATH, or in a prefix the PATH misses until Homebrew's shellenv is set up
find_brew() {
  local cmd prefix
  if cmd=$(command -v brew 2>/dev/null); then
    BREW_BIN_DIR="${cmd%/*}"
    return 0
  fi
  for prefix in "${BREW_PREFIXES[@]}"; do
    if [[ -x "${prefix}/bin/brew" ]]; then
      BREW_BIN_DIR="${prefix}/bin"
      export PATH="${BREW_BIN_DIR}:${PATH}"
      return 0
    fi
  done
  return 1
}

# Copies the Homebrew installer without its arm64-only check, nothing else.
# Refuses unless the check is found exactly once, in its known shape:
#   if [[ "${UNAME_MACHINE}" != "arm64" ]] / then / abort "...Apple Silicon..." / fi
patch_brew_installer() {
  local src="$1" dst="$2" line i at=-1 hits=0
  local -a lines=()

  while IFS= read -r line || [[ -n $line ]]; do
    lines+=("$line")
  done < "$src"

  for ((i = 0; i < ${#lines[@]}; i++)); do
    if [[ ${lines[i]} == *"$BREW_CPU_ABORT"* ]]; then
      at=$i
      hits=$((hits + 1))
    fi
  done
  [[ $hits -eq 1 && $at -ge 2 ]] || return 1
  [[ ${lines[at-2]} == *'if [['*UNAME_MACHINE*'"arm64"'* ]] || return 1
  [[ ${lines[at-1]} =~ ^[[:space:]]*then[[:space:]]*$ ]] || return 1
  [[ ${lines[at+1]} =~ ^[[:space:]]*fi[[:space:]]*$ ]] || return 1

  {
    for ((i = 0; i < ${#lines[@]}; i++)); do
      if [[ $i -lt $((at - 2)) || $i -gt $((at + 1)) ]]; then
        printf '%s\n' "${lines[i]}"
      fi
    done
  } > "$dst"
}

# Installs Homebrew with its official installer (patched first on Intel Macs)
install_brew() {
  local installer="${WORK_DIR}/brew-install.sh"
  local patched="${WORK_DIR}/brew-install.patched.sh"

  confirm "Homebrew is required on macOS and is not installed. Install it now?" || return 1

  # Under Rosetta an Apple Silicon Mac reports x86_64: the native installer must run there
  if [[ $ARCH == "x86_64" && $(sysctl -n sysctl.proc_translated 2>/dev/null) == "1" ]]; then
    log_error "This terminal runs under Rosetta: open a native terminal and run the installer again."
    return 1
  fi

  log_info "Downloading the Homebrew installer..."
  if ! curl -fsSL --proto '=https' --tlsv1.2 -o "$installer" "$BREW_INSTALLER_URL"; then
    log_error "Download failed: $BREW_INSTALLER_URL"
    return 1
  fi

  if [[ $ARCH == "x86_64" ]]; then
    if ! patch_brew_installer "$installer" "$patched"; then
      log_error "The Homebrew installer changed: its Intel CPU check is not where expected. Not run."
      return 1
    fi
    log_warn "Intel Mac: the Apple Silicon only check was removed from the Homebrew installer (Homebrew itself is unchanged)."
    installer="$patched"
  fi

  if [[ $ASSUME_YES == true ]]; then
    run_interactive env NONINTERACTIVE=1 /bin/bash "$installer" || return 1
  else
    run_interactive /bin/bash "$installer" || return 1
  fi

  if ! find_brew; then
    log_error "Homebrew was installed but 'brew' cannot be found in: ${BREW_PREFIXES[*]}"
    return 1
  fi
  PKG_MANAGER="brew"
  log_success "Homebrew installed in ${BREW_BIN_DIR%/bin}"
}

# --- Installation steps -------------------------------------------------------

refresh_index() {
  case $PLATFORM in
    debian|termux) run_interactive "${SUDO[@]}" apt update --fix-missing -y ;;
    *) return 0 ;;
  esac
}

# The package manager shows its own summary and prompt (skipped with --yes)
install_packages() {
  local -a cmd
  [[ ${#PKGS[@]} -eq 0 ]] && return 0
  if [[ ${#SUDO[@]} -gt 0 ]] && ! has_cmd sudo; then
    log_error "'sudo' is missing: run as root, or install these packages yourself: ${PKGS[*]}"
    return 1
  fi
  case $PLATFORM in
    debian) cmd=("${SUDO[@]}" apt install) ; [[ $ASSUME_YES == true ]] && cmd+=("-y") ;;
    termux) cmd=(pkg install) ; [[ $ASSUME_YES == true ]] && cmd+=("-y") ;;
    arch) cmd=("${SUDO[@]}" pacman -S --needed) ; [[ $ASSUME_YES == true ]] && cmd+=("--noconfirm") ;;
    macos)
      cmd=(brew install)
      confirm "Install with Homebrew: ${PKGS[*]}?" || return 1
    ;;
    *) return 1 ;;
  esac
  run_interactive "${cmd[@]}" "${PKGS[@]}"
}

# Downloads one pinned binary, verifies its digest, then installs it in BIN_DIR
install_prebuilt() {
  local cmd sha url member asset got src
  IFS="|" read -r cmd _ _ sha url member <<< "$1"
  asset="${WORK_DIR}/${url##*/}"

  log_info "Downloading '${cmd}' (${url##*/})..."
  if ! curl -fsSL --proto '=https' --tlsv1.2 -o "$asset" "$url"; then
    log_error "Download failed for '${cmd}': $url"
    return 1
  fi

  read -r got _ < <(_sha256sum < "$asset")
  if [[ $got != "$sha" ]]; then
    log_error "Checksum mismatch for '${cmd}': expected $sha, got ${got:-nothing}. Not installed."
    return 1
  fi

  src="$asset"
  if [[ -n $member ]]; then
    if ! tar -xzf "$asset" -C "$WORK_DIR" "$member"; then
      log_error "Cannot extract '${member}' from ${url##*/}"
      return 1
    fi
    src="${WORK_DIR}/${member}"
  fi

  if ! { mkdir -p "$BIN_DIR" && cp "$src" "${BIN_DIR}/${cmd}" && chmod 0755 "${BIN_DIR}/${cmd}"; }; then
    log_error "Cannot install '${cmd}' in $BIN_DIR"
    return 1
  fi
  log_success "'${cmd}' installed in $BIN_DIR (SHA-256 verified)"
}

install_crates() {
  local crate rc=0
  for crate in "${CRATE_PLAN[@]}"; do
    set_cargo_cmd "$crate"
    run_interactive "${CARGO_CMD[@]}" || rc=1
  done
  return $rc
}

install_deps() {
  local entry rc=0

  resolve_deps
  if [[ ${#MISSING[@]} -eq 0 ]]; then
    log_success "All required dependencies are already installed."
    return 0
  fi

  log_info "Detected: ${PLATFORM} (${OS}, ${ARCH}). Missing: ${MISSING[*]}"
  if [[ $PLATFORM == "macos" && -z $PKG_MANAGER ]]; then
    if install_brew; then
      resolve_deps
    else
      log_warn "Homebrew is required to install dependencies on macOS: https://brew.sh/"
    fi
  fi

  # A fresh index first, so that the resolution sees what the distribution really has
  if [[ $PLATFORM == "debian" || $PLATFORM == "termux" ]]; then
    if confirm "Refresh the package index before installing?"; then
      refresh_index && resolve_deps
    fi
  fi

  show_plan
  install_packages || rc=1

  if [[ ${#PREBUILT_PLAN[@]} -gt 0 ]] && confirm "Download and verify the prebuilt binaries listed above?"; then
    for entry in "${PREBUILT_PLAN[@]}"; do
      install_prebuilt "$entry" || rc=1
    done
  fi

  if [[ ${#CRATE_PLAN[@]} -gt 0 ]]; then
    if confirm "Build the commands listed above with cargo (this can take a while on small boards)?"; then
      install_crates || rc=1
    fi
  fi

  return $rc
}

# --- Project, launcher, PATH --------------------------------------------------

clone_repo() {
  has_cmd git || error "Missing 'git' binary. Please install it and try again."

  if [[ -d $INSTALL_DIR ]]; then
    log_info "'${PROJECT_DIR}' is already installed in '${INSTALL_DIR}'."
    if confirm "Update it instead?"; then
      run_cmd git -C "$INSTALL_DIR" pull --recurse-submodules
      return $?
    fi
    return 0
  fi

  set_console_title "Cloning repo..."
  log ; log_info "Cloning repo to '${INSTALL_DIR}'...\n"
  run_cmd git clone --recursive "${PROJECT_URL}.git" "$INSTALL_DIR"
}

update_repo() {
  set_root_paths
  has_cmd git || error "Missing 'git' binary. Please install it and try again."
  [[ -d $INSTALL_DIR ]] || error "Nothing found. Please install '${PROJECT_DIR}' first."

  IS_UPDATE=true
  show_banner
  set_console_title "Updating repo..."
  log ; log_info "Updating repo in '${INSTALL_DIR}'...\n"
  run_cmd git -C "$INSTALL_DIR" pull --recurse-submodules
  exit $?
}

create_launcher() {
  local launcher="${BIN_DIR}/${BIN_NAME}"

  # Ours: the marker, or a launcher of the previous installer (it calls cli.sh)
  if [[ -e $launcher ]] && ! grep -qsF -e "$LAUNCHER_MARK" -e "/${CLI_FILE}\"" "$launcher"; then
    confirm "'${launcher}' exists and was not created by this installer. Replace it?" || return 1
  fi

  set_console_title "Installing..."
  mkdir -p "$BIN_DIR" || return 1
  # shellcheck disable=SC2016  # $AIDE_ROOT and $@ belong to the generated launcher
  printf '#!/usr/bin/env bash\n# %s\nexport AIDE_ROOT=%q\nexec bash "${AIDE_ROOT}/%s" "$@"\n' \
    "$LAUNCHER_MARK" "$INSTALL_DIR" "$CLI_FILE" > "$launcher" || return 1
  chmod 0755 "$launcher" || return 1
  log_success "Launcher created: $launcher"
}

# Startup file of the user's shell (fish: our own conf.d file)
set_shell_rc() {
  RC_FILE="" ; RC_KIND="posix"
  case ${SHELL##*/} in
    zsh) RC_FILE="${HOME}/.zshrc" ;;
    bash)
      RC_FILE="${HOME}/.bashrc"
      if is_macos; then
        RC_FILE="${HOME}/.bash_profile"
        grep -qs '\.bashrc' "$RC_FILE" && RC_FILE="${HOME}/.bashrc"
      fi
    ;;
    fish) RC_FILE="${HOME}/.config/fish/conf.d/${BIN_NAME}.fish" ; RC_KIND="fish" ;;
  esac
}

# Whether a startup file already puts a folder on the PATH, in any usual spelling
rc_mentions() {
  local file="$1" dir="$2" rel="${2#"$HOME"}"
  grep -qsF -e "$dir" -e "\$HOME${rel}" -e "\${HOME}${rel}" -e "~${rel}" "$file" && return 0
  # rustup's env script puts ~/.cargo/bin on the PATH
  [[ $dir == "$CARGO_BIN_DIR" ]] && grep -qsF '.cargo/env' "$file" && return 0
  return 1
}

# Login bash on Linux reads ~/.profile only when ~/.bash_profile and ~/.bash_login are absent
profile_handles() {
  is_macos && return 1
  [[ ${SHELL##*/} == "bash" ]] || return 1
  [[ -e "${HOME}/.bash_profile" || -e "${HOME}/.bash_login" ]] && return 1
  rc_mentions "${HOME}/.profile" "$1"
}

# macOS login shells get /etc/paths and /etc/paths.d from path_helper (fish reads them too);
# the Homebrew installer registers /opt/homebrew/bin there when it can
path_helper_handles() {
  local file line
  is_macos || return 1
  for file in "$PATHS_FILE" "$PATHS_DIR"/*; do
    [[ -f $file ]] || continue
    while IFS= read -r line || [[ -n $line ]]; do
      [[ $line == "$1" ]] && return 0
    done < "$file"
  done
  return 1
}

# Puts one directory on the PATH through a single startup file, once
add_to_path() {
  local dir="$1"

  path_has "$dir" && return 0

  # Debian/Ubuntu ~/.profile adds ~/.local/bin by itself once the folder exists
  if profile_handles "$dir"; then
    log_info "'${dir}' will be on the PATH at your next login (handled by ~/.profile)."
    return 0
  fi
  if path_helper_handles "$dir"; then
    log_info "'${dir}' is on the system PATH of macOS: open a new terminal."
    return 0
  fi

  # Set the right RC file to use
  set_shell_rc
  if [[ -z $RC_FILE ]]; then
    log_warn "Unknown shell '${SHELL##*/}': add '${dir}' to your PATH yourself."
    return 1
  fi
  if rc_mentions "$RC_FILE" "$dir"; then
    log_info "'${dir}' is already referenced in '${RC_FILE}'."
    return 0
  fi

  # Detect if 'fish' is being used
  if [[ $RC_KIND == "fish" ]]; then
    confirm "Add '${dir}' to the PATH with '${RC_FILE}'?" || return 1
    mkdir -p "${RC_FILE%/*}" || return 1
    printf '# %s\nfish_add_path "%s"\n' "$RC_MARK" "$dir" >> "$RC_FILE" || return 1
  else
    # Only the startup file of the user's own shell, created on request (a fresh macOS has no ~/.zshrc)
    if [[ -f $RC_FILE ]]; then
      confirm "Add '${dir}' to the PATH in '${RC_FILE}'?" || return 1
    else
      confirm "'${RC_FILE}' does not exist yet. Create it to add '${dir}' to the PATH?" || return 1
    fi
    # shellcheck disable=SC2016  # $PATH must stay literal in the startup file
    printf '\n# %s\nexport PATH="%s:$PATH"\n' "$RC_MARK" "$dir" >> "$RC_FILE" || return 1
  fi
  # The command that loads the new PATH in the current terminal (bash, zsh and fish all have 'source')
  RELOAD_HINT="source ${RC_FILE}"
  [[ $RC_FILE == "$HOME"/* ]] && RELOAD_HINT="source ~/${RC_FILE#"$HOME"/}"
  log_success "'${dir}' added to the PATH in '${RC_FILE}' (open a new terminal)."
}

setup_path() {
  local rc=0
  add_to_path "$BIN_DIR" || rc=1
  if [[ $CARGO_USED == true || -d $CARGO_BIN_DIR ]]; then
    add_to_path "$CARGO_BIN_DIR" || rc=1
  fi
  # /opt/homebrew/bin is not on a fresh macOS PATH
  if [[ $PLATFORM == "macos" && -n $BREW_BIN_DIR ]]; then
    add_to_path "$BREW_BIN_DIR" || rc=1
  fi
  return $rc
}

# --- Modes --------------------------------------------------------------------

# Root installs system-wide
set_root_paths() {
  if [[ $EUID -eq 0 ]]; then
    INSTALL_DIR="/opt/${PROJECT_DIR}"
    BIN_DIR="/usr/local/bin"
  fi
}

check_install() {
  set_root_paths
  extend_path
  detect_platform
  show_banner
  log_info "Platform: ${PLATFORM} (${OS}, ${ARCH}), package manager: ${PKG_MANAGER:-none}"
  resolve_deps
  if [[ ${#MISSING[@]} -eq 0 ]]; then
    log_success "All required dependencies are installed."
  else
    log_warn "Missing: ${MISSING[*]}"
    show_plan
  fi
  if [[ -d $INSTALL_DIR ]]; then
    log_success "Project found in '${INSTALL_DIR}'."
  else
    log_warn "Project not installed in '${INSTALL_DIR}'."
  fi
  if path_has "$BIN_DIR"; then
    log_success "'${BIN_DIR}' is on the PATH."
  else
    log_warn "'${BIN_DIR}' is not on the PATH."
  fi
  [[ ${#MISSING[@]} -eq 0 ]]
  exit $?
}

summary() {
  local status="$1"
  resolve_deps
  log
  if [[ ${#MISSING[@]} -gt 0 ]]; then
    log_warn "Still missing: ${MISSING[*]}"
    show_plan
  fi
  if [[ $status -eq 0 && ${#MISSING[@]} -eq 0 ]]; then
    log_success "Installed."
  else
    log_warn "Installed with remaining steps (see above). Rerun the installer once they are fixed."
  fi
  # A PATH change made by this script never reaches the current terminal: tell how to load it
  if [[ -n $RELOAD_HINT ]]; then
    log_info "PATH updated. In this terminal, run: ${CLR_B_YELLOW}${RELOAD_HINT}${ANSI_RESET}"
    log_info "Then start it with: ${CLR_B_YELLOW}${BIN_NAME}${CLR_B_WHITE} (new terminals are ready already)${ANSI_RESET}"
  elif path_has "$BIN_DIR"; then
    log_info "Start it with: ${CLR_B_YELLOW}${BIN_NAME}${ANSI_RESET}"
  else
    log_info "Start it with: ${CLR_B_YELLOW}${BIN_DIR}/${BIN_NAME}${CLR_B_WHITE} (or '${CLR_B_YELLOW}${BIN_NAME}${CLR_B_WHITE}' in a new terminal)${ANSI_RESET}"
  fi
}

init_install() {
  local status=0

  set_root_paths
  extend_path
  detect_platform
  show_banner

  WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/aide-install.XXXXXX") || error "Cannot create a temporary folder."
  trap 'rm -rf "$WORK_DIR"' EXIT

  install_deps || status=1
  clone_repo || error "Cannot install '${PROJECT_DIR}' in '${INSTALL_DIR}'."
  create_launcher || status=1
  setup_path || status=1
  summary "$status"
  return $status
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------

MODE="install"
while [[ $# -gt 0 ]]; do
  case $1 in
    -h|--help|help) print_help ;;
    -c|--check|check) MODE="check" ;;
    -u|--update|update) MODE="update" ;;
    -y|--yes) ASSUME_YES=true ;;
    *) error "Unsupported argument given: $1" ;;
  esac
  shift
done

case $MODE in
  check) check_install ;;
  update) update_repo ;;
  *) init_install ;;
esac
