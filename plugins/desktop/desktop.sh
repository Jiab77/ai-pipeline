#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# plugins/desktop/desktop.sh — Desktop control plugin facade
# ==============================================================================
# Manages dependency checks, session lifecycle and JSON requests to the GJS
# worker. Uses Bash 3.2-compatible syntax; the backend currently requires Linux.
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.2.0
#
# No installation, sudo, TCP listener, autostart or stored permission tokens.
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x
set -u
umask 077

# Config
# Session lifetime in minutes; 0 = no lifetime limit (the idle limit still applies).
# Precedence: start --lifetime MIN > DESKTOP_LIFETIME > 30
LIFETIME=${DESKTOP_LIFETIME:-30}

# Internals
case ${BASH_SOURCE[0]} in
  */*) BASE=${BASH_SOURCE[0]%/*}; [[ -n $BASE ]] || BASE=/ ;;
  *) BASE=. ;;
esac
BASE=$(CDPATH='' cd -- "$BASE" && pwd -P) || exit 1
WORKER=$BASE/worker.js
RUNTIME=$BASE/../../data/desktop
CURRENT=$RUNTIME/current
LOCK=$RUNTIME/start.lock

# Functions
fail() { printf '%s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "Missing dependency: $1 (no installation attempted)"; }
private_dir() {
  [[ ! -L $1 ]] || fail "Refusing symlink directory: $1"
  if [[ ! -e $1 ]]; then
    mkdir -p -- "$1" || exit 1
    chmod -cR 700 -- "$1" || exit 1
  fi
  [[ -d $1 && -O $1 ]] || fail "Directory not owned by current user: $1"
  local mode
  mode=$(stat -c '%a' -- "$1") || exit 1
  [[ $mode == 700 ]] || fail "Expected private mode 700: $1 (found $mode)"
}
load_run() {
  [[ -f $CURRENT && ! -L $CURRENT && -O $CURRENT ]] || fail 'Not started (or unsafe current file)'
  local name
  IFS= read -r name < "$CURRENT" || fail 'Unreadable current run'
  [[ $name =~ ^run\.[A-Za-z0-9]+$ ]] || fail 'Invalid runtime name'
  RUN=$RUNTIME/$name
  [[ -d $RUN && ! -L $RUN && -O $RUN ]] || fail 'Unsafe runtime directory'
}
client() { gjs "$WORKER" --client "$RUN"; }
usage() {
  printf '%s\n' \
         'Usage: bash desktop.sh doctor|selftest|start|status|stop|logs|send' \
         '  start [--lifetime MIN]: one combined portal consent, background session bounded' \
         '         to 30 minutes by default (DESKTOP_LIFETIME env; 0 = no lifetime limit,' \
         '         the 10-minute idle limit still applies)' \
         '  send:  one JSON object on stdin; response means execution completed, not visual success' \
         '  status: never starts/reopens a session' \
         '  stop: releases inputs and closes the portal session; no automatic restart' \
         '  logs: structured lifecycle events, no typed content or screenshots' \
         '  Keyboard layout for text (keycodes): DESKTOP_XKB_LAYOUT/VARIANT/OPTIONS/MODEL,' \
         '         else GNOME or KDE settings; needs xkbcli, otherwise keysyms are used' \
         '  No desktop activity occurs with doctor/selftest.'
}

# Keyboard layout of the desktop, for text typed as keycodes. The portal's
# keysym injection lets the compositor pick the key: it may pick a hidden
# duplicate (ch+fr: '<' on the y key at level 4, typed without its modifiers)
# and cannot type dead-key characters. Here every character is resolved once,
# at start, to the lowest-level key of the real layout. No layout is assumed.
# Precedence: DESKTOP_XKB_* > GNOME input sources > KDE kxkbrc > none (keysyms).
keymap_detect() {
  KB_LAYOUT='' KB_VARIANT='' KB_OPTIONS='' KB_MODEL='' KB_SOURCE=''
  local value line section='' conf
  local gnome_re="\\('xkb', '([^']+)'\\)"
  if [[ -n ${DESKTOP_XKB_LAYOUT:-} ]]; then
    KB_LAYOUT=$DESKTOP_XKB_LAYOUT KB_VARIANT=${DESKTOP_XKB_VARIANT:-}
    KB_OPTIONS=${DESKTOP_XKB_OPTIONS:-} KB_MODEL=${DESKTOP_XKB_MODEL:-} KB_SOURCE=env
    return 0
  fi
  case ${XDG_CURRENT_DESKTOP:-} in
    *GNOME*)
      command -v gsettings >/dev/null 2>&1 || return 0
      # [('xkb', 'ch+fr'), ('xkb', 'us')]: the first xkb source
      value=$(gsettings get org.gnome.desktop.input-sources sources 2>/dev/null) || return 0
      [[ $value =~ $gnome_re ]] || return 0
      value=${BASH_REMATCH[1]}
      KB_LAYOUT=${value%%+*}
      [[ $value == *+* ]] && KB_VARIANT=${value#*+}
      # ['caps:none', 'lv3:ralt_switch'] -> caps:none,lv3:ralt_switch
      value=$(gsettings get org.gnome.desktop.input-sources xkb-options 2>/dev/null) || value=''
      value=${value//[\[\]\' ]/}
      KB_OPTIONS=${value#@as}
      KB_SOURCE=gnome
    ;;
    *KDE*)
      conf=${XDG_CONFIG_HOME:-$HOME/.config}/kxkbrc
      [[ -f $conf && ! -L $conf ]] || return 0
      while IFS= read -r line || [[ -n $line ]]; do
        case $line in
          \[*\]) section=$line ;;
          LayoutList=*) [[ $section == '[Layout]' ]] && KB_LAYOUT=${line#*=} ;;
          VariantList=*) [[ $section == '[Layout]' ]] && KB_VARIANT=${line#*=} ;;
          Options=*) [[ $section == '[Layout]' ]] && KB_OPTIONS=${line#*=} ;;
          Model=*) [[ $section == '[Layout]' ]] && KB_MODEL=${line#*=} ;;
        esac
      done < "$conf"
      # Lists: the first layout and its variant
      KB_LAYOUT=${KB_LAYOUT%%,*} KB_VARIANT=${KB_VARIANT%%,*}
      [[ -n $KB_LAYOUT ]] && KB_SOURCE=kde
    ;;
  esac
  return 0
}

# keymap_find TARGET [--keysym] [PREFERRED_KEY]: best direct-access key for a code
# point (or keysym name). Sets KF_CODE (evdev keycode) and KF_MASK (1 = Shift,
# 2 = level 3); returns 1 when no usable key exists.
keymap_find() {
  # Rows are direct access by default: xkbcli 1.7 prints no section headings,
  # newer releases add '=== Direct access ===' then a Compose section to skip
  local target=$1 flag=${2:-} prefer=${3:-} line in_direct=1 rank best=99999
  local code name level mods tok mask bad
  local row='^([0-9]+)[[:space:]]+([A-Za-z0-9+_-]+)[[:space:]]+1[[:space:]].*[[:space:]]([0-9]+)[[:space:]]+\[(.*)\]$'
  KF_CODE='' KF_MASK=''
  while IFS= read -r line; do
    case $line in
      '=== Direct access'*) in_direct=1; continue ;;
      '==='*) in_direct=0; continue ;;
    esac
    [[ $in_direct == 1 && $line =~ $row ]] || continue
    code=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]} level=${BASH_REMATCH[3]} mods=${BASH_REMATCH[4]}
    mask=0 bad=0
    for tok in $mods; do
      case $tok in
        Shift) mask=$((mask | 1)) ;;
        Mod5|LevelThree) mask=$((mask | 2)) ;;
        *) bad=1 ;;
      esac
    done
    # A modifier the layout cannot press (no level-3 key) makes the row unusable
    [[ $bad == 0 ]] || continue
    if (( mask & 1 )) && [[ -z $KB_SHIFT ]]; then continue; fi
    if (( mask & 2 )) && [[ -z $KB_LEVEL3 ]]; then continue; fi
    (( code > 8 && code < 776 )) || continue
    # Lowest level, fewest modifiers. Model-dependent keys only as a last
    # resort: LSGT exists on 105-key models only, I<nnn> are extended evdev
    # keys (KEY_DOLLAR, KEY_EURO...) absent from many keymaps.
    rank=$(( level * 10 + (mask & 1) + (mask >> 1) ))
    [[ $name == LSGT || $name =~ ^I[0-9]+$ ]] && rank=$((rank + 1000))
    [[ -n $prefer && $name == "$prefer" ]] && rank=$((rank - 500))
    if (( rank < best )); then
      best=$rank KF_CODE=$((code - 8)) KF_MASK=$mask
    fi
  done < <(xkbcli how-to-type ${KB_ARGS[@]+"${KB_ARGS[@]}"} ${flag:+"$flag"} "$target" 2>/dev/null)
  [[ -n $KF_CODE ]]
}

# keymap_build FILE: writes the character table for the worker; never fails the
# start (no table = keysyms, as before), the reason goes to the table instead.
keymap_build() {
  local file=$1 cp dead strokes count=0 space reason='' cps
  local valid='^[A-Za-z0-9_,:()+.-]{0,128}$'
  KB_SHIFT='' KB_LEVEL3='' KB_ARGS=()
  keymap_detect
  if ! command -v xkbcli >/dev/null 2>&1; then
    reason='xkbcli not found (libxkbcommon tools)'
  elif [[ -z $KB_LAYOUT ]]; then
    reason='layout unknown (set DESKTOP_XKB_LAYOUT)'
  elif ! [[ $KB_LAYOUT =~ $valid && $KB_VARIANT =~ $valid && $KB_OPTIONS =~ $valid && $KB_MODEL =~ $valid ]]; then
    reason='unexpected characters in layout settings'
  fi
  if [[ -n $reason ]]; then
    printf '{"mode":"keysym","reason":"%s"}\n' "$reason" > "$file"
    return 0
  fi
  KB_ARGS=(--layout "$KB_LAYOUT")
  [[ -n $KB_VARIANT ]] && KB_ARGS+=(--variant "$KB_VARIANT")
  [[ -n $KB_OPTIONS ]] && KB_ARGS+=(--options "$KB_OPTIONS")
  [[ -n $KB_MODEL ]] && KB_ARGS+=(--model "$KB_MODEL")
  # Modifier keys first: rows needing an absent modifier are skipped
  keymap_find Shift_L --keysym LFSH && [[ $KF_MASK == 0 ]] && KB_SHIFT=$KF_CODE
  keymap_find ISO_Level3_Shift --keysym RALT && [[ $KF_MASK == 0 ]] && KB_LEVEL3=$KF_CODE
  space=''
  keymap_find 32 && [[ $KF_MASK == 0 ]] && space=$KF_CODE
  # Printable ASCII, printable Latin-1 and the euro sign; others stay keysyms
  cps=()
  for ((cp = 32; cp < 127; cp++)); do cps+=("$cp"); done
  for ((cp = 160; cp < 256; cp++)); do cps+=("$cp"); done
  cps+=(8364)
  strokes=''
  for cp in "${cps[@]}"; do
    if keymap_find "$cp"; then
      strokes+="${strokes:+,}\"$cp\":[[$KF_CODE,$KF_MASK]]"
      count=$((count + 1))
      continue
    fi
    # Dead-key characters: the dead key, then Space (standard compose result)
    case $cp in
      94) dead=dead_circumflex ;; 96) dead=dead_grave ;; 126) dead=dead_tilde ;;
      39|180) dead=dead_acute ;; 34|168) dead=dead_diaeresis ;; 184) dead=dead_cedilla ;;
      *) continue ;;
    esac
    if [[ -z $space ]] || ! keymap_find "$dead" --keysym; then
      continue
    fi
    strokes+="${strokes:+,}\"$cp\":[[$KF_CODE,$KF_MASK],[$space,0]]"
    count=$((count + 1))
  done
  if [[ $count == 0 ]]; then
    printf '{"mode":"keysym","reason":"no character resolved for layout %s"}\n' "$KB_LAYOUT" > "$file"
    return 0
  fi
  printf '{"mode":"keycode","source":"%s","layout":"%s","variant":"%s","options":"%s","model":"%s","shift":%s,"level3":%s,"count":%s,"chars":{%s}}\n' \
    "$KB_SOURCE" "$KB_LAYOUT" "$KB_VARIANT" "$KB_OPTIONS" "$KB_MODEL" \
    "${KB_SHIFT:-null}" "${KB_LEVEL3:-null}" "$count" "$strokes" > "$file"
}

# Checks
case $# in
  1) ;;
  3)
    if [[ $1 != start || $2 != --lifetime ]]; then
      usage
      exit 2
    fi
    LIFETIME=$3
  ;;
  *) usage; exit 2 ;;
esac
need gjs

# Args
case $1 in
  doctor) exec gjs "$WORKER" --doctor ;;
  selftest) exec gjs "$WORKER" --selftest ;;
  start|status|stop|logs|send) ;;
  help|--help|-h) usage; exit 0 ;;
  *) usage; exit 2 ;;
esac

# Main
need stat
private_dir "$RUNTIME"
case $1 in
  start)
    need nohup
    need mktemp
    need jq
    [[ $LIFETIME =~ ^[0-9]{1,5}$ ]] || fail "Invalid lifetime: '$LIFETIME' (minutes, 0 = no lifetime limit)"
    LIFETIME=$((10#$LIFETIME))
    mkdir -m 700 -- "$LOCK" 2>/dev/null || fail 'Start locked; another start may be in progress. No automatic lock removal.'
    trap 'rmdir -- "$LOCK" 2>/dev/null || :' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if [[ -e $CURRENT || -L $CURRENT ]]; then
      load_run
      if [[ -S $RUN/control.sock ]]; then
        result=$(printf '%s\n' '{"op":"status"}' | client) || fail 'Existing socket does not respond; refusing to launch a second session'
        printf '%s\n' "$result"
        exit 0
      fi
      [[ -f $RUN/pid && ! -L $RUN/pid ]] || fail 'Missing/unsafe previous pid file'
      IFS= read -r oldpid < "$RUN/pid" || fail 'Unreadable previous pid'
      [[ $oldpid =~ ^[0-9]+$ ]] || fail 'Invalid previous pid'
      if kill -0 "$oldpid" 2>/dev/null; then
        fail 'Previous PID still exists but socket is absent; refusing another start (no PID-based kill)'
      fi
    fi
    gjs "$WORKER" --doctor || exit 1
    RUN=$(mktemp -d "$RUNTIME/run.XXXXXXXX") || exit 1
    mkdir -p -- "$RUN/captures" || exit 1
    chmod -cR 700 -- "$RUN/captures" || exit 1
    keymap_build "$RUN/keymap.json"
    printf '%s\n' "${RUN##*/}" > "$RUNTIME/current.new" || exit 1
    mv -- "$RUNTIME/current.new" "$CURRENT" || exit 1
    # Caller explicitly requests this bounded process. No system service is created.
    nohup gjs "$WORKER" --daemon "$RUN" "$LIFETIME" </dev/null > "$RUN/events.jsonl" 2>&1 &
    pid=$!
    printf '%s\n' "$pid" > "$RUN/pid"
    count=0
    while [[ $count -lt 40 ]]; do
      if [[ -S $RUN/control.sock ]]; then
        printf '%s\n' '{"op":"status"}' | client
        exit $?
      fi
      kill -0 "$pid" 2>/dev/null || { cat -- "$RUN/events.jsonl" >&2; fail 'Worker exited before listening'; }
      sleep 0.1
      count=$((count+1))
    done
    fail 'No control socket after 4 seconds. Startup NOT validated; inspect logs. Worker has a 90 second startup deadline.'
  ;;
  status) load_run; printf '%s\n' '{"op":"status"}' | client ;;
  stop) load_run; printf '%s\n' '{"op":"stop"}' | client ;;
  send) load_run; client ;;
  logs) load_run; [[ -f $RUN/events.jsonl && ! -L $RUN/events.jsonl ]] || fail 'Missing/unsafe log'; cat -- "$RUN/events.jsonl" ;;
esac
