#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2001,SC2016
# ==============================================================================
# tools/web-browse.sh — Stateless Chrome DevTools Protocol browser driver
# ==============================================================================
# Drives Chromium-based browsers through direct CDP WebSocket calls on desktop,
# or mobile devices through ADB forwarding on Termux. No Node.js or Puppeteer.
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.1.8
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Config
# TOR_HOST="127.0.0.1"
# TOR_PORT=9350
# TOR_PROXY="socks5://${TOR_HOST}:${TOR_PORT}"

# Global state variables
WS_URL=""
BROWSER_PID=""
BROWSER_BIN=""
USER_DATA_DIR=""
DEBUG_PORT=9222
ANDROID_BROWSERS=("com.android.chrome" "com.brave.browser" "com.kiwi_browser.browser" "org.cromite.cromite")
BROWSER_WOKEN=false
cdp_seq=0
SUCCESS="true"
ERROR_MSG=""
PAGE_TITLE=""
PAGE_URL=""
SCREENSHOT_PATHS=()
EVAL_RESULTS=()
WS_CLIENT=""

# Self-Discovery Paths (Dynamic Sandbox & Root Mounting)
AIDE_ROOT="${AIDE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DATA_STORE="${AIDE_DATA_DIR:-${AIDE_ROOT}/data}"
CONFIG_DIR="${AIDE_CONF_DIR:-${AIDE_ROOT}/config}"
LIB_DIR="${AIDE_LIB_DIR:-${AIDE_ROOT}/lib}"

# Internals
LIB_DEPS=("base64" "clients")
SCRIPT_FILE="${0##*/}"
SCRIPT_NAME="${SCRIPT_FILE%.*}"
LOG_DIR="${DATA_STORE}/logs"
LOG_FILE="${LOG_DIR}/${SCRIPT_NAME}.log"
# shellcheck disable=SC2034  # read by load_tor_config (lib/clients.sh)
TOR_CONFIG="${CONFIG_DIR}/torrc"

# Runtime mode flags
LOCAL_CHROME=false
LAUNCH_MODE="fullscreen"
ADB_MODE=false
ADB_CLEANUP=false
SHUTDOWN=false

# Persistent session: ONE agent tab (and on desktop one browser) per pipeline session,
# started by the first call, reused by the next ones, stopped by the pipeline on exit
# (`--shutdown`, called from core.sh cleanup_the_mess) -- same contract as Tor.
STATE_FILE="${TMPDIR:-/tmp}/web-browse.state"
LOCK_DIR="${STATE_FILE}.lock"
LOCK_HELD=false
ST_MODE="" ; ST_PORT="" ; ST_TARGET="" ; ST_PID="" ; ST_PROFILE="" ; ST_FPRINT=""

# Log and exit helper
die() {
  echo -e "[ERROR] $*" >&2
  exit 255
}
leave() {
  echo "[ERROR] $*"
  return 1
}

# Helper: Detect OS
is_macos() {
  [[ $OSTYPE == "darwin"* ]]
}

# Helper: Detect Termux
is_termux() {
  [[ -n "${TERMUX_VERSION:-}" ]] && return 0
  [[ -d "/data/data/com.termux" ]] && return 0
  return 1
}

# Load required libraries
load_libs() {
  local total_libs=0
  local found_libs=0
  local missing_libs=0
  local missing_libs_str=""
  total_libs="${#LIB_DEPS[@]}"
  for d in "${LIB_DEPS[@]}"; do
    if [[ -r "${LIB_DIR}/${d}.sh" && -s "${LIB_DIR}/${d}.sh" ]]; then
      # shellcheck source=/dev/null
      source "${LIB_DIR}/${d}.sh" || die "Failed to load '$d' library."
      ((found_libs++))
    else
      [[ $missing_libs -ne 0 ]] && missing_libs_str+=", "
      missing_libs_str+="$d"
      ((missing_libs++))
    fi
  done
  if [[ $found_libs -ne $total_libs ]]; then
    die "Missing libraries: $missing_libs_str"
  fi
}

# -----------------------------------------------------------------------------
# Portability helpers (stock macOS / BSD differences)
# -----------------------------------------------------------------------------
load_libs

# -----------------------------------------------------------------------------
# Shared Base64 compatibility layer (GNU / BSD)
# -----------------------------------------------------------------------------
# _WB_LIB_DIR="${AIDE_LIB_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)}"
# if [[ ! -r "${_WB_LIB_DIR}/base64.sh" ]]; then
#   echo "[ERROR] base64.sh not found in ${_WB_LIB_DIR} (set AIDE_LIB_DIR=<dir> to override)" >&2
#   exit 1
# fi
# # shellcheck source=/dev/null
# source "${_WB_LIB_DIR}/base64.sh" || exit 1
# unset _WB_LIB_DIR

# ── E2BIG-safe jq plumbing ────────────────────────────────────────────────────
# On Linux a SINGLE argument (argv) or environment variable is capped at
# 131 072 bytes (MAX_ARG_STRLEN). Past that, execve() fails with E2BIG: the
# command is NEVER launched and whatever consumed its output becomes EMPTY.
# jq's --arg/--argjson are exactly that trap: a > 128 KB page payload (console
# logs, evaluate result) silently produced an empty telemetry block instead of
# failing loudly. ⇒ Page content now travels by STDIN. bash builtins (printf)
# are in-process and therefore exempt; only external binaries pay the argv limit.

# JSON-encode a shell string without ever putting it in argv.
json_quote() {
  printf '%s' "$1" | jq -Rs '.'
}

# Assemble the standard telemetry block. Parameters are bash positional
# parameters (in-process: exempt from the argv limit); jq reads them by STDIN.
json_block() {
  local success="$1" logs="$2" results="$3" shots="$4" title="$5" url="$6" error="$7"
  {
    printf '%s\n' "$success" "$logs" "$results" "$shots"
    json_quote "$title"
    json_quote "$url"
    json_quote "$error"
  } | jq -cs '{
      success: .[0],
      consoleLogs: .[1],
      evaluateResults: .[2],
      screenshots: .[3],
      title: .[4],
      url: .[5],
      error: (if .[6] == "" then null else .[6] end)
    }'
}

# Guarantee a valid JSON document before jq consumes it (empty/garbage → default).
json_ok() {
  if [[ -n $1 ]] && jq -e . >/dev/null 2>&1 <<<"$1"; then
    printf '%s' "$1"
  else
    printf '%s' "$2"
  fi
}

# Cleanup on exit
# shellcheck disable=SC2329
cleanup() {
  # Desktop mode: kill the local browser process and remove its temp profile
  if [[ -n $BROWSER_PID ]]; then
    kill "$BROWSER_PID" 2>/dev/null
    local i
    for ((i=0; i<20; i++)); do
      kill -0 "$BROWSER_PID" 2>/dev/null || break
      sleep 0.1
    done
    kill -9 "$BROWSER_PID" 2>/dev/null
    wait "$BROWSER_PID" 2>/dev/null
  fi
  [[ -n "${USER_DATA_DIR:-}" && -d $USER_DATA_DIR ]] && rm -rf "$USER_DATA_DIR" 2>/dev/null

  # Mobile mode: the ADB forward is idempotent and persistent; removing it is
  # opt-in (--cleanup-adb) so that consecutive runs are near-instant (<200ms).
  if is_termux && [[ -n $ADB_CLEANUP && $ADB_CLEANUP == true ]]; then
    # Restore default settings
    adb shell settings delete global enable_freeform_support
    adb shell settings delete secure force_resizable_activities

    # Remove forwarding
    adb forward --remove tcp:"${DEBUG_PORT:-9222}" 2>/dev/null

    # Kill adb server
    adb kill-server
  fi

  lock_release
}
trap cleanup EXIT
# A signal ends the run, and the EXIT trap then cleans up: a signal trap that
# only cleaned up let the script carry on after Ctrl-C or SIGTERM (timeout)
trap 'exit 130' INT
trap 'exit 143' TERM

# Helper: Detect WebSocket client
detect_ws_client() {
  if command -v websocat &>/dev/null; then
    WS_CLIENT="websocat"
  elif command -v wscat &>/dev/null; then
    WS_CLIENT="wscat"
  else
    WS_CLIENT=""
  fi
}

# Helper: Send CDP command and return raw JSON response
cdp_send() {
  local method="$1"
  local params="${2:-"{}"}"
  local timeout="${3:-0.5}"  # Default to 0.5 seconds
  ((cdp_seq++))

  # [[ -n $PROXY ]] && timeout=1

  local cmd
  if [[ $params == "{}" || -z $params ]]; then
    cmd=$(printf '{"id":%d,"method":"%s"}' "$cdp_seq" "$method")
  else
    cmd=$(printf '{"id":%d,"method":"%s","params":%s}' "$cdp_seq" "$method" "$params")
  fi

  [[ -z $WS_CLIENT ]] && detect_ws_client
  local resp
  if [[ $WS_CLIENT == "websocat" ]]; then
    resp=$( (echo "$cmd"; sleep "$timeout") | websocat "$WS_URL" 2>/dev/null | tr -d '\r\n' | grep -E '^{"id":'"$cdp_seq"'(,|})')
  elif [[ $WS_CLIENT == "wscat" ]]; then
    resp=$(wscat --connect "$WS_URL" --execute "$cmd" --wait "$timeout" 2>/dev/null | tr -d '\r\n' | grep -E '^<|^{' | sed 's/^< //g' | grep -E '^{"id":'"$cdp_seq"'(,|})')
  fi
  echo "$resp"
}

cdp_eval() {
  local expr="$1"
  local params
  params=$(printf '%s' "$expr" | jq -Rs -c '{expression: ., returnByValue: true}')

  local resp
  resp=$(cdp_send "Runtime.evaluate" "$params")
  local exception ; exception=$(jq -rc '.result.exceptionDetails // empty' <<<"$resp" 2>/dev/null)
  if [[ -n $exception ]]; then
    local err_msg ; err_msg=$(jq -rc '.result.exceptionDetails.exception.description // "JavaScript exception"' <<<"$resp" 2>/dev/null)
    leave "$err_msg"
    return
  fi

  # Return the value
  jq -rc '.result.result.value // empty' <<<"$resp" 2>/dev/null
}

# Send a native input event (CDP Input domain). Chrome handles it like a real
# device: trusted events (isTrusted), user activation, default actions.
cdp_input() {
  local method="$1" params="$2"
  local resp ; resp=$(cdp_send "$method" "$params")
  local err ; err=$(jq -rc '.error.message // empty' <<<"$resp" 2>/dev/null)
  if [[ -z $resp || -n $err ]]; then
    leave "$method failed: ${err:-no response}"
    return
  fi
  return 0
}

# -----------------------------------------------------------------------------
# PERSISTENT SESSION (state file + lock)
# -----------------------------------------------------------------------------

# Read the state file as plain data (never sourced)
state_load() {
  ST_MODE="" ; ST_PORT="" ; ST_TARGET="" ; ST_PID="" ; ST_PROFILE="" ; ST_FPRINT=""
  [[ -r $STATE_FILE ]] || return 1
  local k v
  while IFS='=' read -r k v; do
    case $k in
      mode) ST_MODE=$v ;;
      port) ST_PORT=$v ;;
      target) ST_TARGET=$v ;;
      pid) ST_PID=$v ;;
      profile) ST_PROFILE=$v ;;
      fprint) ST_FPRINT=$v ;;
    esac
  done < "$STATE_FILE"
  return 0
}

# state_save <mode> <port> <target> <pid> <profile> <fprint>
state_save() {
  ( umask 077 ; printf 'mode=%s\nport=%s\ntarget=%s\npid=%s\nprofile=%s\nfprint=%s\n' "$@" > "${STATE_FILE}.tmp" ) \
    && mv -f "${STATE_FILE}.tmp" "$STATE_FILE"
}

# One driver at a time on the agent tab (mkdir is atomic, no dependency)
lock_acquire() {
  local i owner
  for ((i=0; i<100; i++)); do
    if mkdir "$LOCK_DIR" 2>/dev/null; then
      printf '%s' "$$" > "${LOCK_DIR}/pid"
      LOCK_HELD=true
      return 0
    fi
    # Stale lock left by a killed run
    owner=$(cat "${LOCK_DIR}/pid" 2>/dev/null)
    if [[ -n $owner ]] && ! kill -0 "$owner" 2>/dev/null; then
      rm -rf "$LOCK_DIR"
      continue
    fi
    sleep 0.1
  done
  return 1
}

# shellcheck disable=SC2329  # called from the cleanup() EXIT trap
lock_release() {
  [[ $LOCK_HELD == true ]] && rm -rf "$LOCK_DIR"
  LOCK_HELD=false
  return 0
}

# WebSocket URL of a page target by id (empty when the tab is gone)
target_ws() {
  [[ -n $1 ]] || return 1
  curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json" \
    | jq -rc --arg tid "$1" '.[] | select(.type=="page" and .id==$tid) | .webSocketDebuggerUrl' | head -n 1
}

# cdp_send on the browser socket: browser contexts are refused on a page
# socket (-32000 "Not allowed")
cdp_browser() {
  local WS_URL
  WS_URL=$(curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json/version" | jq -rc '.webSocketDebuggerUrl // empty' 2>/dev/null)
  [[ -n $WS_URL ]] || return 1
  cdp_send "$@"
}

# The recorded desktop browser is alive AND is really ours: a recycled PID must
# never be killed, so its command line must carry our profile directory.
session_browser_alive() {
  [[ -n $ST_PID && -n $ST_PROFILE ]] || return 1
  kill -0 "$ST_PID" 2>/dev/null || return 1
  local cmdline ; cmdline=$(ps -p "$ST_PID" -o command= 2>/dev/null)
  [[ $cmdline == *"--user-data-dir=${ST_PROFILE}"* ]]
}

# Close the recorded mobile agent tab (state loaded): disposing its browser
# context closes the tab it holds
close_agent_tab() {
  if [[ -n $ST_PROFILE ]]; then
    cdp_browser "Target.disposeBrowserContext" "{\"browserContextId\":\"${ST_PROFILE}\"}" &>/dev/null
  else
    WS_URL=$(target_ws "$ST_TARGET")
    [[ -n $WS_URL ]] && cdp_send "Target.closeTarget" "{\"targetId\":\"${ST_TARGET}\"}" &>/dev/null
  fi
  return 0
}

# Android freezes a hidden browser: it takes the connection but never answers.
# Put it back on screen, as a tap on its icon would (no new tab)
wake_mobile_browser() {
  local pkg
  adb shell cat /proc/net/unix 2>/dev/null | grep -q "chrome_devtools_remote" || return 0
  adb forward tcp:"${DEBUG_PORT}" "localabstract:chrome_devtools_remote" &>/dev/null
  curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json/version" &>/dev/null && return 0
  for pkg in "$@"; do
    [[ -n $(adb shell pidof "$pkg" 2>/dev/null) ]] || continue
    echo "[CDP] Bringing $pkg back on screen..." >&2
    BROWSER_WOKEN=true
    adb shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p "$pkg" &>/dev/null
    sleep 1
    curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json/version" &>/dev/null && return 0
  done
  return 1
}

# Package of the mobile browser this session launched (state loaded), if that
# very instance still holds the DevTools socket (same PID); fails otherwise
session_mobile_browser() {
  [[ -n $ST_PID ]] || return 1
  local pkg ; pkg=$(curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json/version" | jq -rc '."Android-Package" // empty' 2>/dev/null)
  [[ -n $pkg && $(adb shell pidof "$pkg" 2>/dev/null) == "$ST_PID" ]] || return 1
  echo "$pkg"
}

# Stop what the session started: desktop browser + profile, or the mobile agent
# tab (and the mobile browser when the session launched it)
stop_session() {
  state_load || return 0
  case $ST_MODE in
    desktop)
      if session_browser_alive; then
        kill "$ST_PID" 2>/dev/null
        local i
        for ((i=0; i<20; i++)); do
          kill -0 "$ST_PID" 2>/dev/null || break
          sleep 0.1
        done
        kill -9 "$ST_PID" 2>/dev/null
      fi
      # Only ever remove a profile directory this script created
      if [[ -n $ST_PROFILE && $ST_PROFILE == "${TMPDIR:-/tmp}/web-browse-"* && -d $ST_PROFILE ]]; then
        rm -rf "$ST_PROFILE"
      fi
    ;;
    android)
      # Close the agent tab only (the user's tabs are never recorded); the ADB
      # forward is still up: core.sh drops the ADB link after this call.
      DEBUG_PORT="${ST_PORT:-$DEBUG_PORT}"
      wake_mobile_browser "${ANDROID_BROWSERS[@]}"
      close_agent_tab
      # Stop the browser only if this session launched it and it is still that
      # very instance (same PID): a browser that was already open is never touched
      local pkg
      pkg=$(session_mobile_browser) && adb shell am force-stop "$pkg" 2>/dev/null
      # Give the screen back. By name (-n): Termux has no DEFAULT category, -p does not find it
      [[ $BROWSER_WOKEN == true ]] && adb shell am start -n com.termux/.app.TermuxActivity &>/dev/null
    ;;
  esac
  rm -f "$STATE_FILE"
  return 0
}

# Inject console logging overrides
# shellcheck disable=SC2016
inject_console_logger() {
  local src='
    window.__captured_logs = window.__captured_logs || [];
    if (!window.__console_patched) {
      window.__console_patched = true;
      const patch = (type) => {
        const orig = console[type];
        console[type] = (...args) => {
          const text = args.map(arg => typeof arg === "object" ? JSON.stringify(arg) : String(arg)).join(" ");
          window.__captured_logs.push({type: type === "log" ? "log" : type === "warn" ? "warning" : "error", text: text});
          if (orig) orig.apply(console, args);
        };
      };
      patch("log");
      patch("warn");
      patch("error");
      window.onerror = (msg, url, line, col) => {
        window.__captured_logs.push({type: "error", text: `${msg} at ${url}:${line}:${col}`});
        return false;
      };
    }
  '
  cdp_eval "$src" >/dev/null
}

# Action: Navigate
action_navigate() {
  local url="$1"
  local wait_until="${2:-complete}"
  local timeout=2   # Default to 2s
  [[ -n $PROXY ]] && timeout=5   # Tor/SOCKS cold-start needs more headroom

  # Mark the current document: if the answer to Page.navigate comes too late,
  # the wait below must not take this document for the new one
  cdp_eval "window.__wb_previous = true" >/dev/null

  # json_quote: a URL may hold characters that would break the JSON (e.g. a quote).
  local resp ; resp=$(cdp_send "Page.navigate" "{\"url\":$(json_quote "$url")}" "$timeout")
  local frame_id ; frame_id=$(jq -rc '.result.frameId // empty' <<<"$resp" 2>/dev/null)
  if [[ -n $resp && -z $frame_id ]]; then
    leave "Navigation failed"
    return
  fi

  # CDP spec: errorText is present if and only if the navigation failed
  # (refused connection, unknown host...); the page would be a chrome-error:// page.
  local nav_error ; nav_error=$(jq -rc '.result.errorText // empty' <<<"$resp" 2>/dev/null)
  if [[ -n $nav_error ]]; then
    leave "Navigation failed: $nav_error"
    return
  fi

  # No answer within the window (a slow Tor circuit): the browser keeps
  # navigating, so wait for the new (unmarked) document instead of failing
  local probe="document.readyState"
  if [[ -z $resp ]]; then
    echo "[CDP] No answer to Page.navigate within ${timeout}s: waiting for the page" >&2
    probe="window.__wb_previous ? 'previous' : document.readyState"
  fi

  # Wait for page readiness
  local readyState=""
  local retries=40
  if [[ $wait_until != "domcontentloaded" || -z $resp ]]; then
    for ((k=0; k<retries; k++)); do
      readyState=$(cdp_eval "$probe")
      if [[ $readyState == "complete" ]]; then
        break
      fi
      sleep 0.5
    done
  fi

  # Without an answer, only the page tells how the navigation ended
  if [[ -z $resp ]]; then
    if [[ $readyState == "previous" ]]; then
      leave "Navigation failed: no answer and the page never changed"
      return
    fi
    if [[ $(cdp_eval "location.href") == chrome-error://* ]]; then
      leave "Navigation failed: error page"
      return
    fi
  fi

  # Inject console logger immediately
  inject_console_logger

  return 0
}

# Action: Wait
action_wait() {
  local timeout="${1:-2000}"
  local selector="$2"

  if [[ -n $selector ]]; then
    # Wait for selector to exist in DOM
    local retries=$((timeout / 200))
    [[ $retries -eq 0 ]] && retries=1
    local escaped_selector ; escaped_selector="${selector//\\/\\\\}"
    escaped_selector="${escaped_selector//\'/\\\'}"
    escaped_selector=$(sed 's/`/\\`/g' <<< "$escaped_selector")
    for ((k=0; k<retries; k++)); do
      local found ; found=$(cdp_eval "document.querySelector('$escaped_selector') !== null")
      if [[ $found == "true" ]]; then
        return 0
      fi
      sleep 0.2
    done
    leave "Timeout waiting for selector: $selector"
    return
  else
    # Simple timeout sleep
    local sec=$((timeout / 1000))
    local ms=$((timeout % 1000))
    if [[ $ms -gt 0 ]]; then
      sleep "${sec}.${ms}" 2>/dev/null || sleep "$sec"
    else
      sleep "$sec"
    fi
    return 0
  fi
}

# Action: Click
# JS only locates the element (center of its box, in viewport CSS pixels) and
# checks that nothing covers it; the click itself is a native mousePressed +
# mouseReleased at that point, as for a human.
action_click() {
  local selector="$1"

  local escaped_selector ; escaped_selector="${selector//\\/\\\\}"
  escaped_selector="${escaped_selector//\'/\\\'}"
  escaped_selector=$(sed 's/`/\\`/g' <<< "$escaped_selector")

  # behavior 'instant': a page with CSS scroll-behavior: smooth would otherwise
  # still be scrolling when the box is measured.
  # elementFromPoint: what is really drawn at the click point. If it is not the
  # element (or inside it), something covers it (cookie banner, modal): fail and
  # name the cover, since the agent cannot see it as a human would.
  local src="
    (function() {
      const el = document.querySelector('$escaped_selector');
      if (!el) return 'NOT_FOUND';
      el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
      const rect = el.getBoundingClientRect();
      if (!rect.width || !rect.height) return 'NOT_VISIBLE';
      const x = Math.round(rect.left + rect.width / 2);
      const y = Math.round(rect.top + rect.height / 2);
      const hit = document.elementFromPoint(x, y);
      if (!hit) return 'NOT_VISIBLE';
      if (hit !== el && !el.contains(hit))
        return 'COVERED:' + hit.tagName.toLowerCase() + (hit.id ? '#' + hit.id : (hit.classList[0] ? '.' + hit.classList[0] : ''));
      return x + ' ' + y;
    })()
  "
  local res ; res=$(cdp_eval "$src")
  case $res in
    NOT_FOUND)       leave "Selector not found for click: $selector" ; return ;;
    NOT_VISIBLE)     leave "Element has no visible box to click: $selector" ; return ;;
    COVERED:*)       leave "Click target covered by ${res#COVERED:}: $selector" ; return ;;
    ''|*[!0-9\ -]*)  leave "Failed to locate element for click: $selector (${res:-no response})" ; return ;;
  esac

  local x="${res% *}" y="${res#* }" event
  for event in mousePressed mouseReleased; do
    cdp_input "Input.dispatchMouseEvent" \
      "{\"type\":\"$event\",\"x\":$x,\"y\":$y,\"button\":\"left\",\"clickCount\":1}" || return 1
  done
  return 0
}

# Action: Type
# JS focuses the field and selects its current value; one native insertText then
# replaces the selection as real typing would (the field is still cleared first).
action_type() {
  local selector="$1"
  local text="$2"

  local escaped_selector ; escaped_selector="${selector//\\/\\\\}"
  escaped_selector="${escaped_selector//\'/\\\'}"
  escaped_selector=$(sed 's/`/\\`/g' <<< "$escaped_selector")

  local src="
    (function() {
      const el = document.querySelector('$escaped_selector');
      if (!el) return 'NOT_FOUND';
      el.scrollIntoView({ block: 'center' });
      el.focus();
      if (document.activeElement !== el) return 'NOT_FOCUSED';
      if (typeof el.select === 'function') el.select();
      return 'READY';
    })()
  "
  local res ; res=$(cdp_eval "$src")
  case $res in
    READY)       ;;
    NOT_FOUND)   leave "Selector not found for typing: $selector" ; return ;;
    # e.g. a disabled field, or the rest of the page is inert while another
    # element is fullscreen: insertText would then go nowhere.
    NOT_FOCUSED) leave "Element cannot take focus for typing: $selector" ; return ;;
    *)           leave "Failed to focus element for typing: $selector (${res:-no response})" ; return ;;
  esac

  # Page text travels by STDIN (see E2BIG note above): json_quote, never --arg.
  cdp_input "Input.insertText" "{\"text\":$(json_quote "$text")}"
}

# Action: Press
# Native key stroke (keyDown + keyUp) on the focused element, so the browser runs
# the default action, as for a human: Enter submits, Tab moves focus, arrows move.
# Accepts a named key, a single character, or a combination with modifiers joined
# by "+" (e.g. Shift+Tab, Control+a).
# CDP spec: modifiers bit field Alt=1, Ctrl=2, Meta=4, Shift=8; text is not needed
# for rawKeyDown and keyUp, so keys that produce no text use rawKeyDown.
# vk = Windows virtual-key code (VK_*), which the CDP field is named after.
action_press() {
  local combo="$1"
  local key="${combo##*+}"
  [[ -z $key && $combo == *+ ]] && key="+"   # the "+" key itself: "+" or "Control++"
  local prefix="${combo%"$key"}" ; prefix="${prefix%+}"

  local mods=0 mod
  local -a mod_list=()
  [[ -n $prefix ]] && IFS='+' read -r -a mod_list <<< "$prefix"
  for mod in "${mod_list[@]}"; do
    case $mod in
      Alt)          (( mods |= 1 )) ;;
      Control|Ctrl) (( mods |= 2 )) ;;
      Meta)         (( mods |= 4 )) ;;
      Shift)        (( mods |= 8 )) ;;
      *) leave "Unsupported modifier for press: $mod (supported: Alt, Control, Meta, Shift)" ; return ;;
    esac
  done

  local code="" vk=0 text="" ord hex upper
  case $key in
    Enter)      code="Enter"     ; vk=13 ; text=$'\r' ;;
    Tab)        code="Tab"       ; vk=9  ;;
    Escape)     code="Escape"    ; vk=27 ;;
    Backspace)  code="Backspace" ; vk=8  ;;
    Delete)     code="Delete"    ; vk=46 ;;
    Space|' ')  key=" " ; code="Space" ; vk=32 ; text=" " ;;
    ArrowLeft)  code="$key" ; vk=37 ;;
    ArrowUp)    code="$key" ; vk=38 ;;
    ArrowRight) code="$key" ; vk=39 ;;
    ArrowDown)  code="$key" ; vk=40 ;;
    Home)       code="$key" ; vk=36 ;;
    End)        code="$key" ; vk=35 ;;
    PageUp)     code="$key" ; vk=33 ;;
    PageDown)   code="$key" ; vk=34 ;;
    F[1-9]|F1[0-2]) code="$key" ; vk=$((111 + ${key#F})) ;;
    ?)
      # One character types itself. Letters and digits also get their physical
      # key (code) and vk; Shift+letter gives the capital, as on a keyboard.
      text="$key"
      printf -v ord '%d' "'$key"
      (( ord >= 97 && ord <= 122 )) && (( ord -= 32 ))
      if (( ord >= 65 && ord <= 90 )); then
        printf -v hex '%x' "$ord" ; printf -v upper '%b' "\\x$hex"
        code="Key$upper" ; vk=$ord
        (( mods & 8 )) && { key="$upper" ; text="$upper" ; }
      elif (( ord >= 48 && ord <= 57 )); then
        code="Digit$key" ; vk=$ord
      fi
    ;;
    *) leave "Unsupported key for press: ${key:-<empty>}" ; return ;;
  esac
  # Alt, Control or Meta make it a shortcut: nothing is typed.
  (( mods & 7 )) && text=""

  # Escape leaving fullscreen is browser UI: CDP key events only reach the page
  # (seen headless and headful). Do what the browser does: leave fullscreen,
  # and the page does not get the key.
  if [[ $key == "Escape" && $mods -eq 0 ]]; then
    local fs ; fs=$(cdp_eval "document.fullscreenElement ? (document.exitFullscreen(), 'EXITED') : 'NONE'")
    [[ $fs == "EXITED" ]] && return 0
  fi

  # key and text may be any character (quotes included): json_quote them.
  local fields
  fields="\"key\":$(json_quote "$key"),\"code\":\"$code\",\"windowsVirtualKeyCode\":$vk,\"modifiers\":$mods"
  if [[ -n $text ]]; then
    cdp_input "Input.dispatchKeyEvent" "{\"type\":\"keyDown\",$fields,\"text\":$(json_quote "$text")}" || return 1
  else
    cdp_input "Input.dispatchKeyEvent" "{\"type\":\"rawKeyDown\",$fields}" || return 1
  fi
  cdp_input "Input.dispatchKeyEvent" "{\"type\":\"keyUp\",$fields}"
}

# Action: Screenshot
action_screenshot() {
  local path="$1"
  local full_page="${2:-false}"
  local timeout=15   # Increased default to 15s for Tor resilience (large base64 transmission)

  # Encoding derived from the target filename: Page.captureScreenshot accepts jpeg, png, webp
  # (protocol default is png). Unknown or missing extension keeps the legacy jpeg output.
  # NOTE: "quality" is jpeg-only per the protocol spec, so it is never sent for png/webp.
  local fmt
  case "${path##*.}" in
    [Pp][Nn][Gg])         fmt="png"  ;;
    [Ww][Ee][Bb][Pp])     fmt="webp" ;;
    *)                    fmt="jpeg" ;;
  esac

  local params
  params=$(jq -nc --arg f "$fmt" --arg fp "$full_page" '
    {format: $f}
    + (if $f == "jpeg" then {quality: 80} else {} end)
    + (if $fp == "true" then {captureBeyondViewport: true} else {} end)')

  if [[ -z $params ]]; then
    leave "Failed to build screenshot parameters."
    return
  fi

  local resp ; resp=$(cdp_send "Page.captureScreenshot" "$params" "$timeout")
  local base64_data ; base64_data=$(jq -rc '.result.data // empty' <<< "$resp" 2>/dev/null)

  if [[ -z $base64_data ]]; then
    leave "Failed to create screenshot."
    return
  fi

  local dir ; dir=$(dirname "$path")
  mkdir -p "$dir" 2>/dev/null

  echo "$base64_data" | b64d > "$path"

  if [[ ! -r $path ]]; then
    leave "Failed to write screenshot file: $path"
    return
  fi

  return 0
}

# Action: PDF
action_pdf() {
  local path="$1"
  local format="${2:-A4}"
  local timeout=15   # Increased default to 15s for Tor resilience (large base64 transmission)

  local params='{}'
  if [[ $format == "Letter" ]]; then
    params='{"paperWidth": 8.5, "paperHeight": 11}'
  elif [[ $format == "A4" ]]; then
    params='{"paperWidth": 8.27, "paperHeight": 11.69}'
  fi

  local resp ; resp=$(cdp_send "Page.printToPDF" "$params" "$timeout")
  local base64_data ; base64_data=$(jq -rc '.result.data // empty' <<< "$resp" 2>/dev/null)

  if [[ -z $base64_data ]]; then
    leave "Failed to print PDF"
    return
  fi

  local dir ; dir=$(dirname "$path")
  mkdir -p "$dir" 2>/dev/null

  echo "$base64_data" | b64d > "$path"

  if [[ ! -r $path ]]; then
    leave "Failed to write PDF file: $path"
    return
  fi

  return 0
}

# Action: Evaluate
action_evaluate() {
  local expression="$1"
  local val ; val=$(cdp_eval "$expression")
  # cdp_eval already prefixes a JavaScript exception with [ERROR]: hand back the
  # bare message (main puts it in the error field) and fail the action.
  if [[ $val == "[ERROR]"* ]]; then
    echo "${val#\[ERROR\] }"
    return 1
  fi
  echo "$val"
  return 0
}

# Action: Scroll
# Native mouse wheel (mouseWheel), as for a human: the browser scrolls whatever is
# under the pointer, the page or an inner scrollable list (window.scrollBy only
# moved the page). The pointer is over the element given by selector, else at the
# viewport center. top/bottom send one very large delta, which stops at the end.
action_scroll() {
  local direction="$1"
  local selector="$2"
  local delta
  case $direction in
    down|'') delta=500     ;;
    up)      delta=-500    ;;
    bottom)  delta=100000  ;;
    top)     delta=-100000 ;;
    *) leave "Unsupported scroll direction: $direction (supported: up, down, top, bottom)" ; return ;;
  esac

  local escaped_selector ; escaped_selector="${selector//\\/\\\\}"
  escaped_selector="${escaped_selector//\'/\\\'}"
  escaped_selector=$(sed 's/`/\\`/g' <<< "$escaped_selector")

  # With a selector: bring its box into view, aim at the center of its visible
  # part, and check nothing covers it (same check as click).
  local src="
    (function() {
      const sel = '$escaped_selector';
      if (!sel) return Math.round(innerWidth / 2) + ' ' + Math.round(innerHeight / 2);
      const el = document.querySelector(sel);
      if (!el) return 'NOT_FOUND';
      el.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
      const r = el.getBoundingClientRect();
      const left = Math.max(r.left, 0), right = Math.min(r.right, innerWidth);
      const top = Math.max(r.top, 0), bottom = Math.min(r.bottom, innerHeight);
      if (right <= left || bottom <= top) return 'NOT_VISIBLE';
      const x = Math.round((left + right) / 2), y = Math.round((top + bottom) / 2);
      const hit = document.elementFromPoint(x, y);
      if (!hit) return 'NOT_VISIBLE';
      if (hit !== el && !el.contains(hit))
        return 'COVERED:' + hit.tagName.toLowerCase() + (hit.id ? '#' + hit.id : (hit.classList[0] ? '.' + hit.classList[0] : ''));
      return x + ' ' + y;
    })()
  "
  local res ; res=$(cdp_eval "$src")
  case $res in
    NOT_FOUND)       leave "Selector not found for scroll: $selector" ; return ;;
    NOT_VISIBLE)     leave "Element has no visible box to scroll over: $selector" ; return ;;
    COVERED:*)       leave "Scroll target covered by ${res#COVERED:}: $selector" ; return ;;
    ''|*[!0-9\ -]*)  leave "Failed to locate scroll position (${res:-no response})" ; return ;;
  esac

  local x="${res% *}" y="${res#* }"
  cdp_input "Input.dispatchMouseEvent" \
    "{\"type\":\"mouseWheel\",\"x\":$x,\"y\":$y,\"deltaX\":0,\"deltaY\":$delta}"
}

# Detect Chrome binary candidate paths
detect_chrome_binary() {
  local -a candidates ; candidates=()

  # Override browser detection when necessary
  if [[ -n ${BROWSER_BIN:-} ]]; then
    local resolved ; resolved=$(command -v "$BROWSER_BIN" 2>/dev/null)
    if [[ -z $resolved || ! -x $resolved ]]; then
      leave "Invalid browser override: $BROWSER_BIN (not found or not executable)"
      return
    fi
    echo "$resolved"
    return 0
  fi

  if is_macos; then
    candidates=(
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
      "/Applications/Chromium.app/Contents/MacOS/Chromium"
      "/Applications/Brave.app/Contents/MacOS/Brave"
    )
  else
    candidates=(
      "/usr/bin/chromium"
      "/usr/bin/chromium-browser"
      "/usr/bin/google-chrome"
      "/usr/bin/google-chrome-stable"
      "/usr/bin/google-chrome-beta"
      "/usr/bin/brave"
      "/usr/bin/brave-browser"
      "/usr/bin/brave-browser-stable"
    )
  fi

  # Add binaries in path
  local -a path_binaries ; path_binaries=(brave brave-browser brave-browser-stable chromium chromium-browser google-chrome google-chrome-stable chrome)
  for pb in "${path_binaries[@]}"; do
    local resolved ; resolved=$(which "$pb" 2>/dev/null)
    [[ -n $resolved && -x $resolved ]] && candidates+=("$resolved")
  done

  for candidate in "${candidates[@]}"; do
    if [[ -n $candidate && -x $candidate ]]; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

# -----------------------------------------------------------------------------
# ADB / MOBILE MODE (duplicated from shizuku research, without Shizuku)
# -----------------------------------------------------------------------------

# Ensure the device is reachable via ADB (wireless debugging auto-detect).
ensure_adb_connected() {
  # If already connected on localhost, skip the (slow) port scan.
  if adb devices 2>/dev/null | grep -q "localhost:"; then
    echo "[ADB] Already connected to device." >&2
    return 0
  fi

  # Reset the ADB server once to guarantee a clean state (mirrors start-shizuku.sh).
  echo "[ADB] Resetting ADB server..." >&2
  adb kill-server &>/dev/null
  adb start-server &>/dev/null
  sleep 1

  if adb devices 2>/dev/null | grep -q "localhost:"; then
    echo "[ADB] Already connected to device." >&2
    return 0
  fi

  echo "[ADB] Detecting wireless debugging port (nmap scan)..." >&2
  local found_port
  found_port=$(nmap -v0 127.0.0.1 -T5 -p30000-65535 -oX - 2>/dev/null \
    | grep -m1 'state="open"' | grep -m1 "<port " | cut -d'"' -f4)

  if [[ -n $found_port ]]; then
    echo "[ADB] Connecting on localhost:${found_port}..." >&2
    adb connect "localhost:${found_port}" &>/dev/null
  else
    echo "{\"success\":false,\"error\":\"Wireless debugging not enabled or port not found\"}" >&2
    return 1
  fi

  if adb devices 2>/dev/null | grep -q "localhost:"; then
    return 0
  fi

  echo "{\"success\":false,\"error\":\"Failed to connect to device via ADB\"}" >&2
  return 1
}

# Open a dedicated, non-intrusive tab and return its websocket debugger URL.
create_new_tab() {
  local start_url="${1:-about:blank}"
  local params ; params=$(printf '%s' "$start_url" | jq -Rs -c '{url: .}')
  local resp ; resp=$(cdp_send "Target.createTarget" "$params" 2>/dev/null)
  local target_id ; target_id=$(jq -rc '.result.targetId // empty' <<<"$resp" 2>/dev/null)
  if [[ -z $target_id ]]; then
    echo ""
    return 1
  fi

  local new_ws
  # NB: $target_id is a CDP target id (bounded hex string) — a justified --arg,
  # unlike page content, which must go through json_quote()/json_block().
  new_ws=$(curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json" \
    | jq -rc --arg tid "$target_id" '.[] | select(.type=="page" and .id==$tid) | .webSocketDebuggerUrl' \
    | head -n 1)

  if [[ -z $new_ws ]]; then
    # Fallback: grab the most recently added page target.
    new_ws=$(curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json" \
      | jq -rc '.[] | select(.type=="page") | .webSocketDebuggerUrl' | tail -n 1)
  fi

  echo "$new_ws"
}

# -----------------------------------------------------------------------------
# MOBILE MODE (Android / Termux) browser session via ADB.
# -----------------------------------------------------------------------------

init_android_browser() {
  ensure_adb_connected || exit 1

  local launched=false
  local browser_pid=""
  local target_pkg window_mode

  # Browser override (schema 'browser'): on Android, the package to drive
  local -a candidates ; candidates=("${ANDROID_BROWSERS[@]}")
  if [[ -n ${BROWSER_BIN:-} ]]; then
    if [[ ! $BROWSER_BIN =~ ^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$ ]]; then
      echo "{\"success\":false,\"error\":\"Invalid browser override: Android expects a package name (e.g. com.android.chrome)\"}" >&2
      exit 1
    fi
    candidates=("$BROWSER_BIN")
  fi

  wake_mobile_browser "${candidates[@]}"

  # Android does not change the window mode of a running app: a browser in
  # another mode must be restarted. The browser this session launched has its
  # mode recorded with its PID: it is restarted only when the requested mode
  # differs. Any other browser was opened by hand, so fullscreen (freeform
  # needs adb): only a freeform launch restarts it.
  local restart=false own_browser=false
  if state_load && [[ $ST_MODE == "android" && $ST_PORT == "$DEBUG_PORT" ]] && session_mobile_browser >/dev/null; then
    own_browser=true
    [[ $ST_FPRINT == *"|launch=${LAUNCH_MODE}" ]] || restart=true
  elif [[ $LAUNCH_MODE != "fullscreen" ]]; then
    restart=true
  fi
  if [[ $restart == true ]]; then
    echo "[CDP] Launch mode '$LAUNCH_MODE' — killing any existing browser instance..." >&2
    for browser in "${ANDROID_BROWSERS[@]}"; do
      adb shell am force-stop "$browser" 2>/dev/null
    done
  fi

  if adb shell cat /proc/net/unix 2>/dev/null | grep -q "chrome_devtools_remote"; then
    echo "[CDP] Active Chrome DevTools socket detected. Reusing existing browser." >&2
  else
    echo "[CDP] No active socket. Detecting Chromium based browser..." >&2
    for pkg in "${candidates[@]}"; do
      if adb shell pm list packages 2>/dev/null | grep -q "$pkg"; then
        target_pkg="$pkg"
        break
      fi
    done

    if [[ -z $target_pkg ]]; then
      echo "{\"success\":false,\"error\":\"No compatible Chromium based browser found on device${BROWSER_BIN:+ (override: $BROWSER_BIN)}.\"}" >&2
      exit 1
    fi

    echo "[CDP] Launching $target_pkg..." >&2

    # Check defined launch mode
    case $LAUNCH_MODE in
      fullscreen)
        # Universal Intent launch: no hardcoded Activity name required.
        adb shell am start -a android.intent.action.VIEW -d "about:blank" -p "$target_pkg" &>/dev/null
      ;;
      freeform)
        # Set required settings for controlling browser window position
        adb shell settings put global enable_freeform_support 1
        adb shell settings put secure force_resizable_activities 1

        # Set required window mode
        # - Freeform + Movable = 5 (Works with '-p' and '-n')
        # - Freeform + Fixed = 4 (works only with '-n' because it requires exact activity name)
        #
        # For compatibility reason, only mode 5 will be supported because I don't want to pass
        # my time at finding and testing each specific activity can be used for each supported browsers.
        window_mode=5

        # Start browser in freeform mode (movable, not fixed)
        adb shell am start \
          -a android.intent.action.VIEW \
          -d "about:blank" \
          -p "$target_pkg" \
          --el com.samsung.android.sdk.multiwindow.extra.LAUNCH_BOUNDS_LEFT 200 \
          --el com.samsung.android.sdk.multiwindow.extra.LAUNCH_BOUNDS_TOP 300 \
          --el com.samsung.android.sdk.multiwindow.extra.LAUNCH_BOUNDS_RIGHT 880 \
          --el com.samsung.android.sdk.multiwindow.extra.LAUNCH_BOUNDS_BOTTOM 1500 \
          --windowingMode $window_mode &>/dev/null
      ;;
    esac

    launched=true

    # Poll the kernel socket instead of a fixed sleep (robust on slow devices).
    local ready=false
    for ((i=0; i<30; i++)); do
      if adb shell cat /proc/net/unix 2>/dev/null | grep -q "chrome_devtools_remote"; then
        ready=true
        break
      fi
      sleep 0.2
    done
    if [[ $ready == false ]]; then
      echo "{\"success\":false,\"error\":\"Chrome DevTools socket did not appear after launch\"}" >&2
      exit 1
    fi

    # This session launched the browser: --shutdown stops it (stop_session)
    browser_pid=$(adb shell pidof "$target_pkg" 2>/dev/null)
  fi

  echo "[CDP] Forwarding tcp:${DEBUG_PORT} -> localabstract:chrome_devtools_remote" >&2
  adb forward tcp:"${DEBUG_PORT}" "localabstract:chrome_devtools_remote" &>/dev/null

  # Wait for the remote debugging endpoint to be fully operational.
  local ready=false
  for ((retry=0; retry<15; retry++)); do
    if curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json/version" &>/dev/null; then
      ready=true
      break
    fi
    sleep 0.2
  done
  if [[ $ready == false ]]; then
    echo "{\"success\":false,\"error\":\"The browser holding the DevTools socket does not answer. On Android, one in the background may be frozen: bring it to the screen, or force-stop it.\"}" >&2
    exit 1
  fi

  # A browser that already held the DevTools socket may not be the requested
  # one (Chrome and Cromite listen on the same socket name)
  if [[ -n ${BROWSER_BIN:-} ]]; then
    local running_pkg
    running_pkg=$(curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json/version" | jq -rc '."Android-Package" // empty' 2>/dev/null)
    if [[ -n $running_pkg && $running_pkg != "$BROWSER_BIN" ]]; then
      echo "{\"success\":false,\"error\":$(json_quote "Browser override: ${running_pkg} holds the DevTools socket, not ${BROWSER_BIN}; close it first")}" >&2
      exit 1
    fi
  fi

  # Resolve the proxy first: in Tor mode the agent tab must be born behind it.
  # The device Chrome reaches Termux's Tor on the shared device loopback (port
  # from config/torrc).
  if [[ $NO_TOR == "false" && -z $PROXY ]]; then
    PROXY="$TOR_PROXY_BROWSER"
  fi
  [[ $PROXY == "null" || $PROXY == "false" ]] && PROXY=""

  # socks4 makes Chrome resolve the hostnames itself (DNS leak) and, unlike
  # desktop, a running browser takes no resolver rule: refuse it
  if [[ $PROXY == socks4* ]]; then
    echo "{\"success\":false,\"error\":\"socks4 resolves hostnames locally (DNS leak): use socks5://\"}" >&2
    exit 1
  fi

  # Same rule as the desktop session: the agent tab is reused only with the
  # proxy it was opened with (a tab opened without Tor never serves a Tor call)
  # and in the same window mode (recorded for the restart rule above)
  local fprint="proxy=${PROXY}|launch=${LAUNCH_MODE}"
  local context=""

  # One agent tab per session: reuse the tab recorded by a previous call
  local own_tab=false
  if state_load && [[ $ST_MODE == "android" && $ST_PORT == "$DEBUG_PORT" ]]; then
    # Keep the browser a previous call launched (still that instance), unless
    # this call launched one
    [[ -z $browser_pid && $own_browser == true ]] && browser_pid="$ST_PID"
    if [[ $ST_FPRINT == "$fprint" ]]; then
      WS_URL=$(target_ws "$ST_TARGET")
      if [[ -n $WS_URL ]]; then
        own_tab=true
        context="$ST_PROFILE"
        echo "[CDP] Reusing the agent tab." >&2
      fi
    else
      # Opened with another proxy: close it, a new one is opened below (the
      # browser stays up: stop_session would stop the one this session launched)
      close_agent_tab
    fi
  fi

  if [[ $own_tab == false && -n $PROXY ]]; then
    # CDP has no Network.setProxy (-32601 on Chrome 159, Cromite 147 and
    # desktop Chromium 158) and the running browser takes no launch flag. The
    # only CDP proxy setting is a browser context created with proxyServer:
    # the agent tab lives in it, the user's tabs never do. No context, no tab:
    # never fall back to a tab that would browse in clear (Cromite 147 refuses
    # browser contexts).
    local params target_id
    params=$(printf '%s' "$PROXY" | jq -Rs -c '{proxyServer: .}')
    context=$(cdp_browser "Target.createBrowserContext" "$params" 2 | jq -rc '.result.browserContextId // empty' 2>/dev/null)
    if [[ -z $context ]]; then
      echo "{\"success\":false,\"error\":\"This browser cannot open a tab behind the proxy (Target.createBrowserContext refused); not browsing in clear\"}" >&2
      exit 1
    fi

    # The answer can miss the short WebSocket window (seen on Android): the
    # tab is looked up in its context instead.
    cdp_browser "Target.createTarget" "{\"url\":\"about:blank\",\"browserContextId\":\"${context}\"}" 2 &>/dev/null
    target_id=$(cdp_browser "Target.getTargets" "{}" 1 \
      | jq -rc --arg ctx "$context" '.result.targetInfos[]? | select(.type=="page" and .browserContextId==$ctx) | .targetId' 2>/dev/null \
      | head -n 1)
    WS_URL=$(target_ws "$target_id")
    if [[ -z $WS_URL ]]; then
      cdp_browser "Target.disposeBrowserContext" "{\"browserContextId\":\"${context}\"}" &>/dev/null
      echo "{\"success\":false,\"error\":\"Could not open the agent tab behind the proxy\"}" >&2
      exit 1
    fi
    own_tab=true
    echo "[CDP] Agent tab opened behind $PROXY" >&2
  fi

  if [[ $own_tab == false ]]; then
    # Pick a page target websocket (first available).
    WS_URL=$(curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json" \
      | jq -rc '.[] | select(.type == "page") | .webSocketDebuggerUrl' | head -n 1)
    if [[ -z $WS_URL ]]; then
      echo "{\"success\":false,\"error\":\"No active page targets returned by remote debugger\"}" >&2
      exit 1
    fi

    # A browser we just launched: its first page is ours
    [[ $launched == true ]] && own_tab=true

    # If we reused an existing browser, open a clean tab so we don't hijack the
    # user's currently active tab.
    if [[ $launched == false ]]; then
      echo "[CDP] Opening a dedicated tab to avoid hijacking the active one..." >&2
      local new_ws ; new_ws=$(create_new_tab "$URL")
      if [[ -n $new_ws ]]; then
        WS_URL="$new_ws"
        own_tab=true
      else
        echo "[CDP] Warning: could not open a dedicated tab; using the active page target." >&2
      fi
    fi
  fi

  # Record the agent tab. The user's active tab (fallback above) is never
  # recorded: the pipeline closes the recorded tab on exit. On Android the
  # browser context plays the profile's part: it is stored in that field, and
  # pid is the browser's when this session launched it.
  if [[ $own_tab == true ]]; then
    state_save android "$DEBUG_PORT" "${WS_URL##*/}" "$browser_pid" "$context" "$fprint"
  else
    rm -f "$STATE_FILE"
  fi
}

# -----------------------------------------------------------------------------
# DESKTOP MODE (unchanged engine, extracted from the original main())
# -----------------------------------------------------------------------------

# --window-size sizes the WINDOW, frame and toolbars included, so the page was
# smaller than the requested viewport. Measure what the frame takes on this
# machine (it differs per OS, window manager and headless mode) and grow the
# window by that much. In headful, the screen size stays the limit. Best effort:
# a refusal keeps the launch going with the window as it is.
fit_viewport() {
  [[ $VIEWPORT_WIDTH =~ ^[0-9]+$ && $VIEWPORT_HEIGHT =~ ^[0-9]+$ ]] || return 0
  local frame dw dh win
  frame=$(cdp_eval "(outerWidth - innerWidth) + ' ' + (outerHeight - innerHeight)")
  dw="${frame% *}" ; dh="${frame#* }"
  [[ $dw =~ ^[0-9]+$ && $dh =~ ^[0-9]+$ ]] || return 0
  (( dw == 0 && dh == 0 )) && return 0
  win=$(cdp_send "Browser.getWindowForTarget" | jq -rc '.result.windowId // empty' 2>/dev/null)
  [[ -n $win ]] || return 0
  cdp_send "Browser.setWindowBounds" \
    "{\"windowId\":$win,\"bounds\":{\"width\":$((VIEWPORT_WIDTH + dw)),\"height\":$((VIEWPORT_HEIGHT + dh))}}" >/dev/null
  return 0
}

# Initialize the desktop (local Chromium) browser session.
init_desktop_browser() {
  # Setup Chrome process arguments
  local browser_bin ; browser_bin=$(detect_chrome_binary)

  # An invalid override comes back as the [ERROR] message of leave
  if [[ $browser_bin == "[ERROR]"* ]]; then
    echo "{\"success\":false,\"error\":$(json_quote "${browser_bin#\[ERROR\] }")}" >&2
    exit 1
  fi
  if [[ -z $browser_bin ]]; then
    echo "{\"success\":false,\"error\":\"Could not locate any valid Chrome/Chromium installation\"}" >&2
    exit 1
  fi

  # Proxy resolution comes first: it is part of the session fingerprint.
  # Apply SOCKS5 proxy (defaults to Tor on 127.0.0.1:9350 if enabled and empty proxy parameter is passed)
  [[ $NO_TOR == "false" && -z $PROXY ]] && PROXY="$TOR_PROXY_BROWSER"
  [[ $PROXY == "null" || $PROXY == "false" ]] && PROXY=""

  # Reuse the session browser only if it was started with the same settings:
  # switching headless/headful or Tor/no-Tor restarts a clean instance.
  local fprint="bin=${browser_bin}|headless=${HEADLESS}|proxy=${PROXY}|ua=${USER_AGENT}|viewport=${VIEWPORT_WIDTH}x${VIEWPORT_HEIGHT}"
  if state_load && [[ $ST_MODE == "desktop" ]]; then
    if session_browser_alive && [[ $ST_FPRINT == "$fprint" ]] \
       && curl -s -m 3 --noproxy "*" "http://localhost:${ST_PORT}/json/version" &>/dev/null; then
      DEBUG_PORT="$ST_PORT"
      WS_URL=$(target_ws "$ST_TARGET")
      # Agent tab closed by hand: take the first page left in the window
      [[ -z $WS_URL ]] && WS_URL=$(curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json" \
        | jq -rc '.[] | select(.type == "page") | .webSocketDebuggerUrl' | head -n 1)
      if [[ -n $WS_URL ]]; then
        state_save desktop "$DEBUG_PORT" "${WS_URL##*/}" "$ST_PID" "$ST_PROFILE" "$fprint"
        echo "[CDP] Reusing the session browser (pid ${ST_PID})." >&2
        return 0
      fi
    fi
    echo "[CDP] Session browser gone or settings changed: starting a new one..." >&2
    stop_session
  fi

  # Create ephemeral profile directory (TMPDIR: /tmp does not exist on Termux)
  USER_DATA_DIR=$(mktemp -d "${TMPDIR:-/tmp}/web-browse-XXXXXX")

  # Check and resolve port collision dynamically
  for ((port=9222; port<9300; port++)); do
    curl -s -m 3 --noproxy "*" "http://localhost:${port}/json/version" &>/dev/null
    if (( $? == 7 )); then   # Refused: nothing listens there. A silent port (timeout) is taken
      DEBUG_PORT=$port
      break
    fi
  done

  local -a args ; args=(
    "--user-data-dir=$USER_DATA_DIR"
    "--remote-debugging-port=$DEBUG_PORT"
    "--no-first-run"
    "--no-default-browser-check"
    "--password-store=basic"
    "--use-mock-keychain"
    "--disable-background-timer-throttling"
    "--disable-backgrounding-occluded-windows"
    "--disable-renderer-backgrounding"
    "--incognito"
  )

  is_termux && args+=("--no-sandbox" "--disable-setuid-sandbox" "--disable-gpu" "--disable-dev-shm-usage")
  [[ $HEADLESS == "true" ]] && args+=("--headless=new")

  # Set Tor proxy address
  if [[ -n $PROXY ]]; then
    args+=("--proxy-server=$PROXY")
    args+=("--proxy-bypass-list=<-loopback>")
  fi

  # Fix Tor proxy DNS leak warning
  [[ $PROXY == socks5* || $PROXY == socks4* ]] && args+=("--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1")

  # Set custom user-agent
  [[ -n $USER_AGENT ]] && args+=("--user-agent=$USER_AGENT")

  # Announce the common language, as Tor Browser does: the system one sets the
  # user apart from other Tor users, and sites answer in it. --accept-lang sets
  # the header and navigator.languages on every desktop; LANGUAGE at launch
  # (below) also moves the Intl locale on Linux, where --lang is ignored.
  args+=("--accept-lang=en-US,en")

  # Set window size
  args+=("--window-size=${VIEWPORT_WIDTH},${VIEWPORT_HEIGHT}")

  # Start with blank page
  args+=("about:blank")

  # Launch Chrome detached, in its OWN process group (same idiom as core.sh
  # start_tor_detached): it outlives this call and a Ctrl+C in the CLI.
  # BROWSER_PID / USER_DATA_DIR stay set until the session is recorded, so that
  # a failed start is still killed and removed by cleanup().
  BROWSER_PID=$( set -m ; LANGUAGE=en_US "$browser_bin" "${args[@]}" </dev/null &>/dev/null & printf '%s' "$!" )

  # Wait for remote debugging to be fully operational
  local ready=false
  for ((retry=0; retry<30; retry++)); do
    if curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json/version" &>/dev/null; then
      ready=true
      break
    fi
    sleep 0.2
  done

  if [[ $ready == "false" ]]; then
    echo "{\"success\":false,\"error\":\"Failed to initialize remote debugger connection on port $DEBUG_PORT\"}" >&2
    exit 1
  fi
  WS_URL=$(curl -s -m 3 --noproxy "*" "http://localhost:${DEBUG_PORT}/json" | jq -rc '.[] | select(.type == "page") | .webSocketDebuggerUrl' | head -n 1)
  if [[ -z $WS_URL ]]; then
    echo "{\"success\":false,\"error\":\"No active page targets returned by remote debugger\"}" >&2
    exit 1
  fi

  # The window keeps this size for the whole session: fit it once, at launch
  fit_viewport

  # Hand the browser over to the session: this call no longer owns it
  state_save desktop "$DEBUG_PORT" "${WS_URL##*/}" "$BROWSER_PID" "$USER_DATA_DIR" "$fprint"
  BROWSER_PID=""
  USER_DATA_DIR=""
  return 0
}

# Parse Options
NO_TOR=false
HEADLESS=true
URL=""
PROXY=""
USER_AGENT=""
SCREENSHOT_PATH_CONV=""
WAIT_UNTIL="complete"

# Value of an option that takes one: missing, "shift 2" would not move and the
# loop would never end; the next option instead (e.g. "-p --no-tor") would be
# taken as the value
need_value() {
  [[ $# -ge 2 && $2 != -* ]] || die "Missing value for $1"
}

# Parse given arguments
parse_args() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      -h|--help)
        echo "Usage: $SCRIPT_NAME [options]"
        echo "Options:"
        echo "  -h, --help                            Print this message and exit"
        echo "  -u, --url                             Set target URL"
        echo "  -p, --proxy <url>                     Set proxy URL"
        echo "  --screenshot <path>                   Save screenshot to given path"
        echo "  --viewport <WxH>                      Viewport Width x Height"
        echo "  --headless <true|false>               Headless mode"
        echo "  --browser <name|path|package>         Override browser detection (Android: package name)"
        echo "  --no-tor                              Disabled Tor proxy"
        echo "  --adb                                 Enable ADB mode"
        echo "  --cleanup-adb                         Cleanup ADB when exit"
        echo "  --local-chrome                        Use local chromium based browser"
        echo "  --launch-mode <fullscreen|freeform>   Set browser launch mode on mobile"
        echo "  --shutdown                            Stop the session browser / agent tab and exit"
        exit 0
      ;;
      -u|--url) need_value "$@" ; URL="$2" ; shift 2 ;;
      -p|--proxy) need_value "$@" ; PROXY="$2" ; shift 2 ;;
      --viewport)
        need_value "$@"
        VIEWPORT_WIDTH=$(cut -d "x" -f1 <<< "$2")
        VIEWPORT_HEIGHT=$(cut -d "x" -f2 <<< "$2")
        [[ -z $VIEWPORT_WIDTH ]] && VIEWPORT_WIDTH=1280
        [[ -z $VIEWPORT_HEIGHT ]] && VIEWPORT_HEIGHT=800
        shift 2
      ;;
      --screenshot) need_value "$@" ; SCREENSHOT_PATH_CONV="$2" ; shift 2 ;;
      --headless)
        # Optional value: alone, --headless means true
        if [[ ${2:-} == "true" || ${2:-} == "false" ]]; then
          HEADLESS="$2" ; shift 2
        else
          HEADLESS=true ; shift
        fi
      ;;
      --browser) need_value "$@" ; BROWSER_BIN="$2" ; shift 2 ;;
      --no-tor) NO_TOR=true ; shift ;;
      --adb) ADB_MODE=true ; shift ;;
      --local-chrome) LOCAL_CHROME=true ; shift ;;
      --cleanup-adb) ADB_CLEANUP=true ; shift ;;
      --shutdown) SHUTDOWN=true ; shift ;;
      --launch-mode) need_value "$@" ; LAUNCH_MODE="$2" ; shift 2 ;;
      *)
        # Parse standard inputs
        parse_input "$1" ; shift
      ;;
    esac
  done
}

# Parse JSON input string or read from stdin/file
parse_input() {
  local raw_input="$1"
  if [[ -z $raw_input || $raw_input == "-" ]]; then
    raw_input=$(cat)
  elif [[ $raw_input == file://* ]]; then
    local file_path="${raw_input#file://}"
    if [[ -f $file_path ]]; then
      raw_input=$(cat "$file_path")
    else
      echo "{\"success\":false,\"error\":\"File not found: $file_path\"}" >&2
      exit 1
    fi
  fi

  # Parse out values
  URL=$(jq -rc '.url // empty' <<<"$raw_input")
  HEADLESS=$(jq -rc 'if has("headless") then .headless else "true" end' <<<"$raw_input")
  BROWSER_BIN=$(jq -rc '.browser // empty' <<<"$raw_input")
  VIEWPORT_WIDTH=$(jq -rc '.viewport.width // 1280' <<<"$raw_input")
  VIEWPORT_HEIGHT=$(jq -rc '.viewport.height // 800' <<<"$raw_input")
  PROXY=$(jq -rc '.proxy // empty' <<<"$raw_input")
  USER_AGENT=$(jq -rc '.userAgent // empty' <<<"$raw_input")
  NO_TOR=$(jq -rc '.noTor // .no_tor // "false"' <<<"$raw_input")
  WAIT_UNTIL=$(jq -rc '.waitUntil // "complete"' <<<"$raw_input")
  SCREENSHOT_PATH_CONV=$(jq -rc '.screenshot_path // empty' <<<"$raw_input")

  # Mode overrides coming from the JSON payload (CLI flags take precedence).
  LOCAL_CHROME_JSON=$(jq -rc '.localChrome // false' <<<"$raw_input")
  ADB_MODE_JSON=$(jq -rc '.android // false' <<<"$raw_input")
  LAUNCH_MODE=$(jq -rc '.launch_mode // "fullscreen"' <<<"$raw_input")
  [[ $LOCAL_CHROME_JSON == "true" ]] && LOCAL_CHROME=true
  [[ $ADB_MODE_JSON == "true" ]] && ADB_MODE=true

  # Actions array count
  ACTIONS_COUNT=$(jq '.actions | length' 2>/dev/null <<<"$raw_input")
  [[ -z $ACTIONS_COUNT || $ACTIONS_COUNT == "null" ]] && ACTIONS_COUNT=0
  RAW_ACTIONS="$raw_input"
}

main() {
  local ret_code_navigate ret_code_wait ret_code_click ret_code_type ret_code_press
  local ret_code_screenshot ret_code_pdf ret_code_evaluate ret_code_scroll

  # Parse given arguments
  parse_args "$@"

  # Pipeline exit: stop what the session started, nothing else
  if [[ $SHUTDOWN == true ]]; then
    lock_acquire
    stop_session
    exit 0
  fi

  if [[ -z $URL ]]; then
    echo "{\"success\":false,\"error\":\"Missing target URL in payload\"}"
    exit 1
  fi

  # Init Tor (load_tor_config comes from lib/clients.sh): its config only gives
  # the default proxy, so it is read only when no proxy is given and Tor is not
  # disabled; missing then is an error, never a direct connection in its place
  if [[ $NO_TOR == "false" && -z $PROXY ]]; then
    load_tor_config || die "Missing Tor config file."
  fi

  # ============================================================================
  # INITIALIZATION & BROWSER SPAWNING (hybrid routing)
  # ============================================================================
  local android_mode=false
  if is_termux && [[ $LOCAL_CHROME != "true" ]]; then
    android_mode=true
  fi
  [[ $ADB_MODE == "true" ]] && android_mode=true

  if ! lock_acquire; then
    echo "{\"success\":false,\"error\":\"Browser session busy (lock: ${LOCK_DIR})\"}"
    exit 1
  fi

  if [[ $android_mode == true ]]; then
    init_android_browser
  else
    init_desktop_browser
  fi

  # Initialize connection domains
  cdp_send "Page.enable" >/dev/null
  cdp_send "Runtime.enable" >/dev/null

  # Execute initial navigation
  action_navigate "$URL" "$WAIT_UNTIL"
  ret_code_navigate=$?
  if [[ $ret_code_navigate -ne 0 ]]; then
    SUCCESS="false"
    ERROR_MSG="Initial navigation to $URL failed"
  else
    PAGE_TITLE=$(cdp_eval "document.title")
    PAGE_URL=$(cdp_eval "window.location.href")
  fi

  # Iterate and execute payload actions sequentially
  if [[ $SUCCESS == "true" ]]; then
    for ((i=0; i<ACTIONS_COUNT; i++)); do
      local type ; type=$(jq -rc ".actions[$i].type // empty" <<<"$RAW_ACTIONS")
      local selector ; selector=$(jq -rc ".actions[$i].selector // empty" <<<"$RAW_ACTIONS")
      local text ; text=$(jq -rc ".actions[$i].text // empty" <<<"$RAW_ACTIONS")
      local key ; key=$(jq -rc ".actions[$i].key // empty" <<<"$RAW_ACTIONS")
      local timeout ; timeout=$(jq -rc ".actions[$i].timeout // empty" <<<"$RAW_ACTIONS")
      local path ; path=$(jq -rc ".actions[$i].path // empty" <<<"$RAW_ACTIONS")
      local fullPage ; fullPage=$(jq -rc ".actions[$i].fullPage // false" <<<"$RAW_ACTIONS")
      local expression ; expression=$(jq -rc ".actions[$i].expression // empty" <<<"$RAW_ACTIONS")
      local direction ; direction=$(jq -rc ".actions[$i].direction // empty" <<<"$RAW_ACTIONS")

      case $type in
        navigate)
          action_navigate "$text" "$WAIT_UNTIL"
          ret_code_navigate=$?
          if [[ $ret_code_navigate -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action navigate to $text failed" ; break
          fi
          PAGE_URL=$(cdp_eval "window.location.href")
        ;;
        wait)
          action_wait "$timeout" "$selector"
          ret_code_wait=$?
          if [[ $ret_code_wait -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action wait failed: selector=$selector" ; break
          fi
        ;;
        click)
          action_click "$selector"
          ret_code_click=$?
          if [[ $ret_code_click -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action click failed on selector: $selector" ; break
          fi
        ;;
        type)
          action_type "$selector" "$text"
          ret_code_type=$?
          if [[ $ret_code_type -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action type failed on selector: $selector" ; break
          fi
        ;;
        press)
          action_press "$key"
          ret_code_press=$?
          if [[ $ret_code_press -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action press failed: $key" ; break
          fi
        ;;
        screenshot)
          action_screenshot "$path" "$fullPage"
          ret_code_screenshot=$?
          if [[ $ret_code_screenshot -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action screenshot failed: $path" ; break
          fi
          SCREENSHOT_PATHS+=("$path")
        ;;
        pdf)
          action_pdf "$path" "Letter"
          ret_code_pdf=$?
          if [[ $ret_code_pdf -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action pdf failed: $path" ; break
          fi
        ;;
        evaluate)
          local res ; res=$(action_evaluate "$expression") ; ret_code_evaluate=$?
          if [[ $ret_code_evaluate -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action evaluate failed: ${res:-$expression}" ; break
          fi
          EVAL_RESULTS+=("$res")
        ;;
        scroll)
          action_scroll "$direction" "$selector"
          ret_code_scroll=$?
          if [[ $ret_code_scroll -ne 0 ]]; then
            SUCCESS="false" ; ERROR_MSG="Action scroll failed: $direction" ; break
          fi
        ;;
        *)
          SUCCESS="false" ; ERROR_MSG="Unknown action type: $type" ; break
        ;;
      esac
    done
  fi

  # Execute screenshot_path convenience action if defined at the top-level
  if [[ $SUCCESS == "true" && -n "$SCREENSHOT_PATH_CONV" ]]; then
    action_screenshot "$SCREENSHOT_PATH_CONV" "true"
    ret_code_screenshot=$?
    if [[ $ret_code_screenshot -eq 0 ]]; then
      SCREENSHOT_PATHS+=("$SCREENSHOT_PATH_CONV")
    else
      SUCCESS="false" ; ERROR_MSG="Screenshot path convenience capture failed"
    fi
  fi

  # Retrieve captured logs
  local raw_logs ; raw_logs=$(cdp_send "Runtime.evaluate" '{"expression":"window.__captured_logs","returnByValue":true}')
  local console_logs ; console_logs=$(jq -rc '.result.result.value // []' <<<"$raw_logs" 2>/dev/null)
  [[ $console_logs == "null" || -z $console_logs ]] && console_logs="[]"

  # Update final metadata titles
  if [[ $SUCCESS == "true" ]]; then
    PAGE_TITLE=$(cdp_eval "document.title")
    PAGE_URL=$(cdp_eval "window.location.href")
  fi

  # Format screenshots telemetry array
  # (--arg path is fine here: a filesystem path is bounded by PATH_MAX = 4 096 bytes
  #  and can never reach MAX_ARG_STRLEN; only $idx and a path travel in argv.)
  local screenshot_json="[]"
  for idx in "${!SCREENSHOT_PATHS[@]}"; do
    local p="${SCREENSHOT_PATHS[$idx]}"
    screenshot_json=$(jq -c --arg path "$p" --argjson idx "$idx" '. + [{"index": $idx, "path": $path}]' <<<"$screenshot_json")
  done

  # Format evaluate results telemetry array
  # E2BIG-safe (2026-09-12): the running array AND the raw result reach jq by STDIN
  # ("-s" slurps both documents), so a > 128 KB evaluate result can never hit argv.
  local eval_json="[]"
  for idx in "${!EVAL_RESULTS[@]}"; do
    local r="${EVAL_RESULTS[$idx]}"
    eval_json=$(
      {
        printf '%s\n' "$eval_json"
        json_quote "$r"
      } | jq -cs --argjson idx "$idx" '.[0] + [{"index": $idx, "result": .[1]}]'
    )
  done

  # Guard: a malformed payload would make the WHOLE block fail (jq exits non-zero →
  # empty stdout = the very silent failure this fix removes). Never assemble blind.
  console_logs=$(json_ok "$console_logs" "[]")
  eval_json=$(json_ok "$eval_json" "[]")
  screenshot_json=$(json_ok "$screenshot_json" "[]")

  # Output unified standard JSON telemetry block
  # E2BIG-safe (2026-09-12): every content-bearing value goes through json_block(),
  # which hands them to jq by STDIN. Only scalars are left in argv. Output is kept
  # compact (-c): the previous pretty-printed form was strictly larger for the same
  # data, and this block is consumed by jq downstream.
  local final_json jq_rc
  final_json=$(json_block "$SUCCESS" "$console_logs" "$eval_json" "$screenshot_json" \
                          "$PAGE_TITLE" "$PAGE_URL" "$ERROR_MSG") ; jq_rc=$?

  if [[ $jq_rc -ne 0 || -z $final_json ]]; then
    # Never return silently: report the failure instead of pretending success.
    SUCCESS="false"
    ERROR_MSG="Failed to assemble the result block (jq rc=$jq_rc)"
    final_json=$(json_block "false" "[]" "[]" "[]" "" "" "$ERROR_MSG")
  fi

  printf '%s\n' "$final_json"

  [[ $SUCCESS == "false" ]] && exit 1
  exit 0
}

# Logging
[[ -d $LOG_DIR ]] || mkdir -p "$LOG_DIR"
echo -e "\n---\n\nDate: $(date '+%Y-%m-%d %H:%M:%S')\nArguments: $*" >> "$LOG_FILE"

# Main
main "$@"
