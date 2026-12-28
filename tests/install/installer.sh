#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2030,SC2031,SC2034  # literal $ in generated scripts; subshell-local state; globals read by the sourced installer
# ==============================================================================
# tests/install/installer.sh — offline check of install.sh
# ==============================================================================
# Sources install.sh without its composition root, then drives its functions
# against stub package managers (apt-cache, apt-get, pacman, sudo), a stub
# cargo, git and curl, and fake prebuilt assets with their own SHA-256.
# Covers: dependency resolution per platform and architecture, the cargo
# commands (--locked on ARM, cargo-binstall on Termux), checksum refusal,
# stdin handling under 'curl | bash', startup-file edits, the launcher and a
# full --yes install. Nothing leaves the machine; no real package is installed.
#
# Usage: bash tests/install/installer.sh     (exit 0 = all OK)
# ==============================================================================

[[ -e $HOME/.debug ]] && set -x

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/installer.XXXXXX")" || { echo "FATAL: cannot create a temporary folder" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

pass=0 fail=0
check() {
  if [[ $2 == "$3" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$3" "$2"
  fi
}

# --- Sandbox: a PATH holding only basic tools and the stubs -------------------

mkdir -p "$T/core" "$T/stub" "$T/sys" "$T/assets" "$T/tools" "$T/tmp"
for tool in bash env grep sed tar gzip mktemp id uname cat chmod cp mkdir rm sha256sum awk tr cut dirname head wc ls ln touch readlink basename stat diff; do
  ln -s "$(command -v "$tool")" "$T/core/$tool"
done

# apt-cache: a package exists when it is listed in FAKE_AVAIL
cat > "$T/stub/apt-cache" <<'EOF'
#!/bin/sh
[ "$1" = show ] || exit 1
case " $FAKE_AVAIL " in *" $2 "*) echo "Package: $2" ; exit 0 ;; *" virtual:$2 "*) exit 0 ;; esac
exit 100
EOF

# apt / apt-get / pkg / pacman: log the call and where stdin comes from, "install" the commands
cat > "$T/stub/apt-get" <<'EOF'
#!/bin/bash
echo "$(basename "$0") $* <$(readlink /proc/self/fd/0)" >> "$FAKE_LOG"
[[ $1 == update ]] && exit 0
[[ $1 == install ]] || [[ $(basename "$0") == pacman ]] || exit 1
for p in "$@"; do
  case $p in
    -*|install|-S|--needed) continue ;;
    libimage-exiftool-perl|perl-image-exiftool) cmds="exiftool" ;;
    ffmpeg) cmds="ffmpeg ffprobe" ;;
    alsa-utils) cmds="arecord" ;;
    libc-bin) cmds="iconv" ;;
    cargo|rust) cp "$FAKE_TOOLS/cargo" "$FAKE_SYS/cargo" ; continue ;;
    cargo-binstall) cp "$FAKE_TOOLS/cargo" "$FAKE_SYS/cargo-binstall" ; continue ;;
    termux-api) cmds="termux-clipboard-get" ;;
    android-tools) cmds="adb" ;;
    *) cmds="$p" ;;
  esac
  for c in $cmds; do printf '#!/bin/sh\nexit 0\n' > "$FAKE_SYS/$c"; chmod +x "$FAKE_SYS/$c"; done
done
EOF
cp "$T/stub/apt-get" "$T/stub/apt"
cp "$T/stub/apt-get" "$T/stub/pkg"
cp "$T/stub/apt-get" "$T/stub/pacman"

cat > "$T/stub/sudo" <<'EOF'
#!/bin/sh
echo "sudo $*" >> "$FAKE_LOG"
exec "$@"
EOF

# cargo / cargo-binstall (installed by the package stubs): log, then drop the crate's command in ~/.cargo/bin
cat > "$T/tools/cargo" <<'EOF'
#!/bin/bash
echo "$(basename "$0") $* <$(readlink /proc/self/fd/0)" >> "$FAKE_LOG"
crate="${*: -1}"
mkdir -p "$HOME/.cargo/bin" && printf '#!/bin/sh\nexit 0\n' > "$HOME/.cargo/bin/$crate" && chmod +x "$HOME/.cargo/bin/$crate"
EOF
chmod +x "$T/tools/cargo"

# curl: serve the fake assets by file name
cat > "$T/stub/curl" <<'EOF'
#!/bin/bash
out="" url=""
while [[ $# -gt 0 ]]; do
  case $1 in
    -o) out="$2" ; shift ;;
    --proto|--tlsv1.2) [[ $1 == --proto ]] && shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
echo "curl $url" >> "$FAKE_LOG"
cp "$FAKE_ASSETS/${url##*/}" "$out"
EOF

# git: clone creates a project whose cli.sh reports how it was started
cat > "$T/stub/git" <<'EOF'
#!/bin/bash
echo "git $*" >> "$FAKE_LOG"
if [[ $1 == clone ]]; then
  dir="${*: -1}"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\necho "cli root=$AIDE_ROOT pwd=$PWD args=$*"\n' > "$dir/cli.sh"
fi
exit 0
EOF
chmod +x "$T"/stub/*

# Fake prebuilt assets: a raw binary and a tarball
printf '#!/bin/sh\necho fake-websocat\n' > "$T/assets/websocat.bin"
mkdir -p "$T/tarsrc" && printf '#!/bin/sh\necho fake-htmlq\n' > "$T/tarsrc/htmlq"
tar -czf "$T/assets/htmlq.tar.gz" -C "$T/tarsrc" htmlq
printf '#!/bin/sh\necho fake-curl-impersonate\n' > "$T/tarsrc/curl-impersonate"
tar -czf "$T/assets/curl-impersonate.tar.gz" -C "$T/tarsrc" curl-impersonate
read -r SHA_WS _ < <(sha256sum "$T/assets/websocat.bin")
read -r SHA_HQ _ < <(sha256sum "$T/assets/htmlq.tar.gz")
read -r SHA_CI _ < <(sha256sum "$T/assets/curl-impersonate.tar.gz")

export FAKE_LOG="$T/log" FAKE_SYS="$T/sys" FAKE_TOOLS="$T/tools" FAKE_ASSETS="$T/assets" FAKE_AVAIL=""
export PATH="$T/stub:$T/sys:$T/core"

# --- Load the installer's functions -------------------------------------------

# shellcheck source=/dev/null
source <(sed '/^MODE="install"$/,$d' "$ROOT/install.sh")

# The test never has a terminal to answer: run from an interactive shell, the
# real has_tty opens /dev/tty (the controlling terminal, even with stdin on
# /dev/null), so every "no terminal" case asked the human and waited (2026-12-16)
has_tty() { return 1; }
# Same results when the tests themselves run on WSL
# shellcheck disable=SC2329  # called by resolve_deps
is_wsl() { return 1; }
set +x

PREBUILTS=(
  "htmlq|linux|x86_64|${SHA_HQ}|https://example.invalid/htmlq.tar.gz|htmlq"
  "websocat|linux|x86_64|${SHA_WS}|https://example.invalid/websocat.bin|"
  "websocat|linux|aarch64|${SHA_WS}|https://example.invalid/websocat.bin|"
  "curl-impersonate|linux|x86_64|${SHA_CI}|https://example.invalid/curl-impersonate.tar.gz|curl-impersonate"
  "curl-impersonate|linux|aarch64|${SHA_CI}|https://example.invalid/curl-impersonate.tar.gz|curl-impersonate"
  "curl-impersonate|android|aarch64|${SHA_CI}|https://example.invalid/curl-impersonate.tar.gz|curl-impersonate"
)
DEBIAN_AVAIL="git curl tor glow figlet openssl libc-bin jq socat ffmpeg libimage-exiftool-perl chafa file alsa-utils cargo"

# Fresh HOME and system state for each scenario
reset_home() {
  export HOME="$T/home$1"
  rm -rf "$HOME" ; mkdir -p "$HOME"
  rm -f "${T:?}"/sys/* "$FAKE_LOG" ; touch "$FAKE_LOG"
  BIN_DIR="${HOME}/.local/bin" CARGO_BIN_DIR="${HOME}/.cargo/bin" INSTALL_DIR="${HOME}/${PROJECT_DIR}"
  ORIG_PATH="$PATH"
  ASSUME_YES=false
  RELOAD_HINT=""
}

platform() { PLATFORM=$1 PKG_MANAGER=$2 OS=$3 ARCH=$4 SUDO=() ; [[ $PLATFORM == debian ]] && SUDO=("sudo") ; }

# --- 1. Resolution per platform and architecture ------------------------------

reset_home 1
FAKE_AVAIL="$DEBIAN_AVAIL"
platform debian apt linux x86_64
resolve_deps
check "debian x86_64: ffmpeg/ffprobe share one package, iconv from libc-bin" "${PKGS[*]}" "tor glow figlet openssl libc-bin jq socat ffmpeg libimage-exiftool-perl chafa file alsa-utils"
check "debian x86_64: htmlq, websocat and curl-impersonate from pinned prebuilts" "${#PREBUILT_PLAN[@]} ${PREBUILT_PLAN[0]%%|*} ${PREBUILT_PLAN[1]%%|*} ${PREBUILT_PLAN[2]%%|*}" "3 htmlq websocat curl-impersonate"
check "debian x86_64: no cargo needed" "${#CRATE_PLAN[@]} $CARGO_USED" "0 false"

platform debian apt linux aarch64
resolve_deps
check "debian aarch64: htmlq has no prebuilt, goes to cargo" "${CRATE_PLAN[*]} $CARGO_USED" "htmlq true"
check "debian aarch64: websocat prebuilt, cargo from apt" "${PREBUILT_PLAN[0]%%|*} ${PKGS[*]: -1}" "websocat cargo"
check "debian aarch64: curl-impersonate prebuilt (never cargo, not a crate)" "${PREBUILT_PLAN[1]%%|*} ${CRATE_PLAN[*]}" "curl-impersonate htmlq"
set_cargo_cmd htmlq
check "aarch64 board: cargo install --locked" "${CARGO_CMD[*]}" "cargo install --locked htmlq"

platform debian apt linux armv6l
set_cargo_cmd htmlq
check "armv6 board (raw uname): cargo install --locked" "${CARGO_CMD[*]}" "cargo install --locked htmlq"
platform arch pacman linux x86_64
set_cargo_cmd htmlq
check "other platforms: plain cargo install" "${CARGO_CMD[*]}" "cargo install htmlq"

FAKE_AVAIL="git curl tor glow figlet openssl iconv jq websocat socat ffmpeg exiftool chafa file android-tools termux-api rust cargo-binstall"
platform termux apt android aarch64
resolve_deps
check "termux: htmlq through cargo-binstall alone (no rust), websocat and termux-api packaged" "${CRATE_PLAN[*]}|${PKGS[*]}" "htmlq|tor glow figlet openssl iconv jq websocat socat ffmpeg exiftool chafa file android-tools termux-api cargo-binstall"
check "termux: curl-impersonate from its android prebuilt" "${#PREBUILT_PLAN[@]} ${PREBUILT_PLAN[0]%%|*}" "1 curl-impersonate"
set_cargo_cmd htmlq
check "termux: cargo-binstall" "${CARGO_CMD[*]}" "cargo-binstall htmlq"
ASSUME_YES=true ; set_cargo_cmd htmlq ; ASSUME_YES=false
check "termux --yes: cargo-binstall --no-confirm" "${CARGO_CMD[*]}" "cargo-binstall --no-confirm htmlq"

FAKE_AVAIL=""
# WSL: Chromium for web_browse, unless a browser it can drive is already there
# shellcheck disable=SC2329  # is_wsl is called by resolve_deps
is_wsl() { return 0; }
FAKE_AVAIL="$DEBIAN_AVAIL chromium"
platform debian apt linux x86_64
resolve_deps
check "wsl without a browser: chromium is added" "${PKGS[*]: -1}" "chromium"
printf "#!/bin/sh\n" > "$T/sys/brave-browser" ; chmod +x "$T/sys/brave-browser"
resolve_deps
check "wsl with another browser: nothing is added" "${PKGS[*]: -1}" "alsa-utils"
rm -f "$T/sys/brave-browser"
FAKE_AVAIL="$DEBIAN_AVAIL virtual:chromium chromium-browser chromium-browser-l10n chromium-codecs-ffmpeg-extra"
resolve_deps
check "wsl on Ubuntu: chromium is only a name there, chromium-browser and its two companions are the packages" "${PKGS[*]: -3}" "chromium-browser chromium-browser-l10n chromium-codecs-ffmpeg-extra"
is_wsl() { return 1; }
resolve_deps
check "not wsl: the browser is left to the human" "${PKGS[*]: -1}" "alsa-utils"
FAKE_AVAIL=""

platform other "" linux x86_64
resolve_deps
check "unknown distro: prebuilts still used, the rest reported" "${#PREBUILT_PLAN[@]} ${UNRESOLVED[0]}" "3 tor"

# Architecture names from uname
for m in "x86_64 x86_64" "amd64 x86_64" "aarch64 aarch64" "arm64 aarch64" "armv7l armv7" "armv8l armv7" "armv6l armv6l"; do
  printf '#!/bin/sh\n[ "$1" = -m ] && echo %s || echo Linux\n' "${m% *}" > "$T/stub/uname" ; chmod +x "$T/stub/uname"
  detect_platform
  check "uname -m ${m% *} -> ${m#* }" "$ARCH" "${m#* }"
done
rm -f "$T/stub/uname"

# --- 2. Prebuilt download, checksum, extraction -------------------------------

reset_home 2
platform debian apt linux x86_64
WORK_DIR="$T/work2" ; mkdir -p "$WORK_DIR"
install_prebuilt "${PREBUILTS[0]}" 2>/dev/null
check "tarball member extracted and installed 0755" "$(stat -c %a "$BIN_DIR/htmlq" 2>&1) $("$BIN_DIR/htmlq")" "755 fake-htmlq"
install_prebuilt "${PREBUILTS[1]}" 2>/dev/null
check "raw binary installed" "$("$BIN_DIR/websocat")" "fake-websocat"

bad="htmlq|linux|x86_64|0000000000000000000000000000000000000000000000000000000000000000|https://example.invalid/htmlq.tar.gz|htmlq"
rm -f "$BIN_DIR/htmlq"
out=$(install_prebuilt "$bad" 2>&1) ; rc=$?
check "checksum mismatch refused" "$rc $([[ -e $BIN_DIR/htmlq ]] && echo installed || echo absent)" "1 absent"
check "checksum mismatch explained" "$([[ $out == *"Checksum mismatch for 'htmlq'"* ]] && echo yes)" "yes"

# --- 3. stdin under 'curl | bash' ---------------------------------------------

ASSUME_YES=true
got=$(printf 'SCRIPT LINE\n' | run_interactive bash -c 'read -r x ; echo "read:[$x]"' 2>/dev/null)
check "--yes: interactive tools read /dev/null, never the script" "$got" "read:[]"
ASSUME_YES=false
got=$(printf 'SCRIPT LINE\n' | { run_interactive bash -c 'read -r x ; echo "read:[$x]"' 2>/dev/null ; echo "rc=$?" ; read -r rest ; echo "left:[$rest]" ; })
check "no terminal, no --yes: skipped and the script stays unread" "${got//$'\n'/ }" "rc=1 left:[SCRIPT LINE]"
confirm "Proceed?" 2>/dev/null
check "no terminal, no --yes: confirm says no" "$?" "1"

# --- 4. Startup files ---------------------------------------------------------

reset_home 4
ASSUME_YES=true SHELL=/bin/bash
printf '# my bashrc\n' > "$HOME/.bashrc"
add_to_path "$BIN_DIR" 2>/dev/null ; add_to_path "$BIN_DIR" 2>/dev/null
check "bash: one marked PATH line, idempotent" "$(grep -c "$BIN_DIR" "$HOME/.bashrc")|$(grep -c "$RC_MARK" "$HOME/.bashrc")" "1|1"
check "bash: reload hint for the current terminal" "$RELOAD_HINT" "source ~/.bashrc"

reset_home 4b
ASSUME_YES=true SHELL=/bin/bash
# shellcheck disable=SC2016
printf 'export PATH="$HOME/.local/bin:$PATH"\n' > "$HOME/.bashrc"
add_to_path "$BIN_DIR" 2>/dev/null
check "bash: \$HOME spelling recognized, file untouched" "$(wc -l < "$HOME/.bashrc")" "1"

reset_home 4c
ASSUME_YES=false SHELL=/usr/bin/zsh
add_to_path "$BIN_DIR" 2>/dev/null ; rc=$?
check "zsh without .zshrc, nobody to ask: not created" "$rc $([[ -e $HOME/.zshrc ]] && echo created || echo absent)" "1 absent"
ASSUME_YES=true
add_to_path "$BIN_DIR" 2>/dev/null ; rc=$?
check "zsh without .zshrc, accepted (fresh macOS): created with the PATH line" "$rc $(grep -c "$BIN_DIR" "$HOME/.zshrc")" "0 1"

reset_home 4d
ASSUME_YES=true SHELL=/usr/bin/fish
add_to_path "$BIN_DIR" 2>/dev/null
check "fish: conf.d file with fish_add_path" "$(grep -c "fish_add_path \"$BIN_DIR\"" "$HOME/.config/fish/conf.d/aide.fish")" "1"
check "fish: reload hint sources the conf.d file" "$RELOAD_HINT" "source ~/.config/fish/conf.d/aide.fish"

reset_home 4e
ASSUME_YES=true SHELL=/bin/bash
# shellcheck disable=SC2016
printf 'if [ -d "$HOME/.local/bin" ] ; then\n    PATH="$HOME/.local/bin:$PATH"\nfi\n' > "$HOME/.profile"
printf '# my bashrc\n' > "$HOME/.bashrc"
add_to_path "$BIN_DIR" 2>/dev/null
check "Debian ~/.profile handles ~/.local/bin: .bashrc untouched" "$(wc -l < "$HOME/.bashrc")" "1"
check "Debian ~/.profile handles ~/.local/bin: no reload hint" "$RELOAD_HINT" ""
touch "$HOME/.bash_profile"
add_to_path "$BIN_DIR" 2>/dev/null
check "\$HOME/.bash_profile present (.profile skipped by bash): .bashrc updated" "$(grep -c "$BIN_DIR" "$HOME/.bashrc")" "1"

reset_home 4f
ASSUME_YES=true SHELL=/bin/bash
# shellcheck disable=SC2016
printf '. "$HOME/.cargo/env"\n' > "$HOME/.bashrc"
add_to_path "$CARGO_BIN_DIR" 2>/dev/null
check "rustup env line counts for ~/.cargo/bin" "$(wc -l < "$HOME/.bashrc")" "1"

reset_home 4g
ASSUME_YES=true SHELL=/bin/bash
printf '# my bashrc\n' > "$HOME/.bashrc"
ORIG_PATH="$BIN_DIR:$PATH"
add_to_path "$BIN_DIR" 2>/dev/null
check "already on the user's PATH: nothing written" "$(wc -l < "$HOME/.bashrc")" "1"
check "already on the user's PATH: no reload hint" "$RELOAD_HINT" ""
# Unkernel (2026-12-10): ~/.local/bin on the PATH already, only ~/.cargo/bin added for htmlq.
# The summary said "Start it with: aide" and htmlq was not found until .bashrc was sourced.
add_to_path "$CARGO_BIN_DIR" 2>/dev/null
out=$(summary 0 2>&1)
shopt -s extglob ; out=${out//$'\e'\[+([0-9;])m/} ; shopt -u extglob   # Colors would split the matched text
check "only ~/.cargo/bin added: summary asks to source .bashrc" "$(grep -c 'PATH updated. In this terminal, run: source ~/.bashrc' <<< "$out")" "1"
check "only ~/.cargo/bin added: no bare 'Start it with: aide'" "$(grep -c 'Start it with: aide' <<< "$out")" "0"

# macOS: a folder registered in /etc/paths.d (Homebrew's installer does it) is not repeated
reset_home 4h
ASSUME_YES=true SHELL=/bin/zsh
mkdir -p "$HOME/etc/paths.d" && printf '/opt/homebrew/bin\n' > "$HOME/etc/paths.d/homebrew" && printf '/usr/bin\n/bin\n' > "$HOME/etc/paths"
printf '# my zshrc\n' > "$HOME/.zshrc"
# shellcheck disable=SC2329  # is_macos is called by add_to_path
got=$( is_macos() { return 0 ; } ; PATHS_FILE="$HOME/etc/paths" PATHS_DIR="$HOME/etc/paths.d" ; add_to_path /opt/homebrew/bin 2>/dev/null ; add_to_path "$BIN_DIR" 2>/dev/null ; cat "$HOME/.zshrc" )
check "macOS: /etc/paths.d entry not repeated, ~/.local/bin still added" "$(grep -c '/opt/homebrew/bin' <<< "$got") $(grep -c "$BIN_DIR" <<< "$got")" "0 1"

# --- 5. Launcher --------------------------------------------------------------

reset_home 5
INSTALL_DIR="$HOME/my projects/ai-pipeline"
mkdir -p "$INSTALL_DIR" "$BIN_DIR"
printf '#!/usr/bin/env bash\necho "cli root=$AIDE_ROOT pwd=$PWD args=$*"\n' > "$INSTALL_DIR/cli.sh"
printf '#!/bin/sh\necho someone else\n' > "$BIN_DIR/aide" ; chmod +x "$BIN_DIR/aide"
create_launcher 2>/dev/null ; rc=$?
check "foreign 'aide', no terminal: kept" "$rc $("$BIN_DIR/aide")" "1 someone else"

# Launcher of the previous installer: replaced without asking
printf '#!/usr/bin/env bash\ncd "%s" && bash "%s/cli.sh" "$@"\n' "$INSTALL_DIR" "$INSTALL_DIR" > "$BIN_DIR/aide"
create_launcher 2>/dev/null
check "old launcher replaced, path with a space, args kept, caller's folder kept" "$(cd "$T" && "$BIN_DIR/aide" -x "a b")" "cli root=$INSTALL_DIR pwd=$T args=-x a b"
check "launcher carries the marker" "$(grep -c "$LAUNCHER_MARK" "$BIN_DIR/aide")" "1"

# --- 6. Full --yes install (Debian, x86_64) -----------------------------------

reset_home 6
FAKE_AVAIL="$DEBIAN_AVAIL"
SHELL=/bin/bash
printf '# my bashrc\n' > "$HOME/.bashrc"
# shellcheck disable=SC2329  # called by init_install
detect_platform() { platform debian apt linux x86_64 ; }
out=$( (ASSUME_YES=true TMPDIR="$T/tmp" ; init_install) 2>&1 ) ; rc=$?
shopt -s extglob ; out=${out//$'\e'\[+([0-9;])m/} ; shopt -u extglob   # Colors would split the matched text
check "full install: exit 0 and 'Installed.'" "$rc $([[ $out == *"Installed."* ]] && echo yes)" "0 yes"
check "full install: index refreshed through sudo, stdin /dev/null" "$(grep -c '^apt update --fix-missing -y </dev/null' "$FAKE_LOG")" "1"
check "full install: apt install -y through sudo" "$(grep -c '^sudo apt install -y tor ' "$FAKE_LOG")" "1"
check "full install: all three prebuilts installed" "$("$BIN_DIR/htmlq") $("$BIN_DIR/websocat") $("$BIN_DIR/curl-impersonate")" "fake-htmlq fake-websocat fake-curl-impersonate"
check "full install: launcher runs the cloned cli.sh from the caller's folder" "$(cd "$T" && "$BIN_DIR/aide" hello)" "cli root=$INSTALL_DIR pwd=$T args=hello"
check "full install: PATH line added to .bashrc" "$(grep -c "$BIN_DIR" "$HOME/.bashrc")" "1"
check "full install: ends with the command to load the PATH in this terminal" "$(grep -c 'PATH updated. In this terminal, run: source ~/.bashrc' <<< "$out")" "1"
left=("$T"/tmp/*)
check "full install: temp dir removed" "${left[*]}" "$T/tmp/*"

# Second run: nothing to install, nothing duplicated
rm -f "$FAKE_LOG" ; touch "$FAKE_LOG"
out=$( (ASSUME_YES=true ; init_install) 2>&1 ) ; rc=$?
check "rerun: exit 0, deps already there" "$rc $([[ $out == *"already installed"* ]] && echo yes)" "0 yes"
check "rerun: offers update of the existing clone (pull)" "$(grep -c '^git -C .* pull --recurse-submodules' "$FAKE_LOG")" "1"
check "rerun: no package manager call" "$(grep -c '^apt\|^sudo apt' "$FAKE_LOG")" "0"
check "rerun: .bashrc unchanged" "$(grep -c "$BIN_DIR" "$HOME/.bashrc")" "1"
check "rerun: no reload hint (startup file untouched)" "$(grep -c 'PATH updated' <<< "$out")" "0"

# Debian aarch64 with --yes: cargo route
reset_home 6b
FAKE_AVAIL="$DEBIAN_AVAIL"
SHELL=/bin/bash
printf '# my bashrc\n' > "$HOME/.bashrc"
detect_platform() { platform debian apt linux aarch64 ; }
out=$( (ASSUME_YES=true ; init_install) 2>&1 ) ; rc=$?
check "aarch64 install: cargo installed by apt, then --locked build" "$(grep -c '^cargo install --locked htmlq </dev/null' "$FAKE_LOG")" "1"
check "aarch64 install: exit 0, htmlq found in ~/.cargo/bin" "$rc $([[ -x $HOME/.cargo/bin/htmlq ]] && echo yes)" "0 yes"
check "aarch64 install: ~/.cargo/bin added to PATH" "$(grep -c "$CARGO_BIN_DIR" "$HOME/.bashrc")" "1"

# --- 7. Homebrew on macOS ----------------------------------------------------

# A fake installer with Homebrew's real arm64-only block (copied from install.sh, 2026-12-07)
write_brew_installer() {
  {
    printf '#!/bin/bash\nabort() { echo "ABORT $*" ; exit 3 ; }\nUNAME_MACHINE="arm-free-%s"\n' "$1"
    printf '  # On macOS, support Apple Silicon only\n'
    [[ $2 != missing ]] && printf '  if [[ "${UNAME_MACHINE}" != "arm64" ]]\n  then\n    abort "Homebrew on macOS is only supported on Apple Silicon processors!"\n  fi\n'
    [[ $2 == twice ]] && printf 'abort "Homebrew on macOS is only supported on Apple Silicon processors!"\n'
    printf 'echo "brew-installer ran NONINTERACTIVE=${NONINTERACTIVE-}" >> "$FAKE_LOG"\n'
    printf 'mkdir -p "$FAKE_BREW/bin" && printf "#!/bin/sh\nexit 0\n" > "$FAKE_BREW/bin/brew" && chmod +x "$FAKE_BREW/bin/brew"\n'
  } > "$T/assets/install.sh"
}

brew_case() {
  reset_home "7$1"
  export FAKE_BREW="$HOME/brewprefix"
  BREW_PREFIXES=("$FAKE_BREW")
  WORK_DIR="$HOME/work" ; mkdir -p "$WORK_DIR"
  ASSUME_YES=true
  platform macos "" darwin "$1"
  write_brew_installer "$1" "$2"
  ( install_brew > "$HOME/brew.out" 2>&1 ; rc=$? ; out=$(< "$HOME/brew.out") ; msg=no ; [[ $out == *"is not where expected. Not run."* ]] && msg=yes ; echo "rc=$rc pm=${PKG_MANAGER:-none} refused=$msg" )
}

check "Intel Mac: CPU check removed, Homebrew installed non-interactively" "$(brew_case x86_64 ok) $(grep -c 'brew-installer ran NONINTERACTIVE=1' "$FAKE_LOG")" "rc=0 pm=brew refused=no 1"
check "Apple Silicon: installer run unpatched" "$(brew_case aarch64 ok | cut -d' ' -f1) $(grep -c 'brew-installer ran' "$FAKE_LOG")" "rc=1 0"
check "installer changed (check not found): never run" "$(brew_case x86_64 missing) $(grep -c 'brew-installer ran' "$FAKE_LOG")" "rc=1 pm=none refused=yes 0"
check "installer changed (check found twice): never run" "$(brew_case x86_64 twice) $(grep -c 'brew-installer ran' "$FAKE_LOG")" "rc=1 pm=none refused=yes 0"

lines=$(write_brew_installer x86_64 ok ; patch_brew_installer "$T/assets/install.sh" "$T/patched.sh" ; diff "$T/assets/install.sh" "$T/patched.sh" | grep -c '^<')
check "patch removes the 4-line block and nothing else" "$lines $(grep -c 'support Apple Silicon only' "$T/patched.sh")" "4 1"

reset_home 7p
export FAKE_BREW="$HOME/brewprefix"
mkdir -p "$FAKE_BREW/bin" && printf '#!/bin/sh\nexit 0\n' > "$FAKE_BREW/bin/brew" && chmod +x "$FAKE_BREW/bin/brew"
BREW_PREFIXES=("$FAKE_BREW")
check "brew installed but off the PATH: found in its prefix" "$( find_brew ; echo "rc=$? $BREW_BIN_DIR" )" "rc=0 $FAKE_BREW/bin"

# --- 8. Entry point -----------------------------------------------------------

out=$(bash "$ROOT/install.sh" --bogus 2>&1) ; rc=$?
check "unknown argument: exit 255" "$rc" "255"
out=$(bash "$ROOT/install.sh" --help 2>&1) ; rc=$?
check "--help lists --yes and --check" "$rc $([[ $out == *"--yes"* && $out == *"--check"* ]] && echo yes)" "0 yes"

reset_home 7
out=$(HOME="$HOME" bash "$ROOT/install.sh" --check 2>&1) ; rc=$?
written=("$HOME"/* "$HOME"/.[!.]*)
check "--check: reports missing deps (exit 1) and writes nothing" "$rc ${written[*]}" "1 $HOME/* $HOME/.[!.]*"

printf '\n%s passed, %s failure(s)\n' "$pass" "$fail"
(( fail == 0 ))
