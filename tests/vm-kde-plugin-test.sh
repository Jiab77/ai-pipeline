#!/usr/bin/env bash
# vm-kde-plugin-test.sh: automated desktop-plugin test on KDE (KWin virtual
# backend) inside the unkernel Debian VM. Run as the normal user.
# Usage: bash vm-kde-plugin-test.sh [layout] [variant]   e.g. "us" or "ch fr"
# NOPERM=1 disables KWin's restricted-protocol check (diagnostic only)
# GDB=1 runs the portal frontend under gdb, stopping at its first GLib-CRITICAL
# NOASLR=1 runs it without gdb but with address randomization off (setarch -R)
# CORE=1 runs it untraced; it aborts on its first GLib-CRITICAL and gdb reads
#        the core dump afterwards (no observer while the bug happens)
# Typed text lands in a file through `foot -e cat`, compared with what was sent.
# Results: ~/Downloads/kde-plugin-<layout>.log

[[ -e $HOME/.debug ]] && set -x
set -u

W="$HOME/Downloads"
if [[ ${1:-} == "inner" ]]; then
  LAYOUT="$2" ; VARIANT="${3:-}"
else
  LAYOUT="${1:-us}" ; VARIANT="${2:-}"
fi

if [[ ${1:-} != "inner" ]]; then
  LOG="$W/kde-plugin-${LAYOUT}.log"
  : > "$LOG"
  XDG_RUNTIME_DIR="/tmp/xdg-$(id -u)"
  export XDG_RUNTIME_DIR LOG
  mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
  export XDG_CURRENT_DESKTOP=KDE XDG_SESSION_TYPE=wayland QT_QPA_PLATFORM=wayland
  # KWin keymap when no kxkbrc exists
  export XKB_DEFAULT_LAYOUT="$LAYOUT" XKB_DEFAULT_VARIANT="$VARIANT"
  # KDE layout config: read by KWin AND by the plugin's KDE layout detection
  mkdir -p "$HOME/.config"
  printf '[Layout]\nLayoutList=%s\nVariantList=%s\nUse=true\n' "$LAYOUT" "$VARIANT" > "$HOME/.config/kxkbrc"
  unset DESKTOP_XKB_LAYOUT DESKTOP_XKB_VARIANT
  # Clean slate (disposable test VM): services, sockets and plugin runtime left
  # by previous runs. A crashed worker leaves a stale control.sock that
  # desktop.sh deliberately refuses to remove.
  pkill -x kwin_wayland ; pkill -x wireplumber ; pkill -x pipewire ; pkill -x foot
  pkill -f '^/usr/(lib/[^/]*/)?libexec/xdg-'
  sleep 1
  rm -f "$XDG_RUNTIME_DIR"/wayland-* "$XDG_RUNTIME_DIR"/kdetest* "$XDG_RUNTIME_DIR"/pipewire-0*
  rm -rf "$HOME/data/desktop"
  cd "$W" || exit 1
  [[ -d desktop ]] || tar xzf desktop-plugin.tgz || exit 1
  # dbus-daemon chatter (activated services) goes to the log, not the terminal
  exec dbus-run-session -- bash "$0" inner "$LAYOUT" "$VARIANT" 2>> "$LOG"
fi

say() { printf '[kde-plugin] %s\n' "$*" | tee -a "$LOG"; }
svc() {
  local name=$1 ; shift
  "$@" >> "$LOG" 2>&1 &
  say "$name started (pid $!)"
}
wait_for() {
  local i
  for ((i = 0; i < $2 * 2; i++)); do
    [[ -e $1 ]] && return 0
    sleep 0.5
  done
  return 1
}
plugin() { bash "$W/desktop/desktop.sh" "$@" 2>> "$LOG"; }
send() { printf '%s\n' "$1" | plugin send; }

TYPED="$W/typed-${LAYOUT}.txt"
rm -f "$TYPED"
say "layout=${LAYOUT}${VARIANT:+($VARIANT)} user=$(id -un)"

# PipeWire BEFORE KWin: KWin's screencast support may need it at startup
svc pipewire pipewire ; sleep 2
svc wireplumber wireplumber ; sleep 3

# KWin would parse the client's options (-e, -c) as its own: wrap the client
TYPER="$W/typer.sh"
printf '#!/bin/sh\nexec foot -- sh -c "cat > %s"\n' "$TYPED" > "$TYPER"
chmod +x "$TYPER"
if [[ ${NOPERM:-0} == 1 ]]; then
  export KWIN_WAYLAND_NO_PERMISSION_CHECKS=1
  say "DIAGNOSTIC: KWin restricted-protocol permission checks disabled"
fi
QT_LOGGING_RULES="kwin_screencast*=true;kwin_scene_opengl*=true;kwin_core.warning=true" \
  svc kwin kwin_wayland --socket kdetest --virtual --width 1280 --height 720 "$TYPER"
KWIN_PID=$!
if ! wait_for "$XDG_RUNTIME_DIR/kdetest" 90 || ! sleep 5 || ! kill -0 "$KWIN_PID" 2>/dev/null; then
  say "FAIL: KWin is not running" ; tail -n 15 "$LOG" ; exit 1
fi
export WAYLAND_DISPLAY=kdetest
# Activated services (portals) must see the compositor, or Qt falls back to xcb and aborts
dbus-update-activation-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE \
  QT_QPA_PLATFORM XDG_RUNTIME_DIR XKB_DEFAULT_LAYOUT XKB_DEFAULT_VARIANT >> "$LOG" 2>&1
say "KWin up, activation environment updated"
# What KWin itself reports: compositing type and screencast support
dbus-send --session --print-reply --dest=org.kde.KWin /KWin org.kde.KWin.supportInformation 2>&1 \
  | grep -iE 'compositing|opengl|qpainter|screencast|egl|platform' | sort -u | head -n 12 \
  | sed 's/^ */  kwin-info: /' | tee -a "$LOG"
# Loaded KWin plugins (screencast lives in kwin-common on Debian)
kplug=$(dbus-send --session --print-reply --dest=org.kde.KWin /Plugins \
  org.freedesktop.DBus.Properties.Get string:org.kde.KWin.Plugins string:LoadedPlugins 2>&1 \
  | grep -o '"[^"]*"' | tr -d '"' | tr '\n' ' ')
say "kwin plugins loaded: ${kplug:-none reported}"
grep -iE 'screencast|egl|opengl|qpainter' "$LOG" | grep -v kwin-info | sort -u | head -n 8 | sed 's/^/  kwin-log: /'


# KDE portal started by hand, with its OWN log: when activated by D-Bus its
# stderr is lost in the bus chatter and the reason of a crash stays unknown.
PORTAL_KDE=""
for p in /usr/libexec/xdg-desktop-portal-kde /usr/lib/*/libexec/xdg-desktop-portal-kde; do
  [[ -x $p ]] && PORTAL_KDE=$p && break
done
PKLOG="$W/portal-kde-${LAYOUT}.log"
QT_LOGGING_RULES="qt.qpa.*=true;xdp-kde*=true" "$PORTAL_KDE" > "$PKLOG" 2>&1 &
PK_PID=$!
sleep 8
if kill -0 "$PK_PID" 2>/dev/null; then
  say "portal-kde alive (pid $PK_PID)"
else
  wait "$PK_PID" ; rc=$?
  say "portal-kde DIED (exit $rc), last lines of $PKLOG:"
  grep -v '^$' "$PKLOG" | tail -n 12 | cut -c1-160 | tee -a "$LOG"
  exit 1
fi

# What the KDE backend really exports (impl interfaces)
impl=$(dbus-send --session --print-reply --dest=org.freedesktop.impl.portal.desktop.kde \
  /org/freedesktop/portal/desktop org.freedesktop.DBus.Introspectable.Introspect 2>&1 \
  | grep -o 'org.freedesktop.impl.portal.[A-Za-z]*' | sort -u | sed 's/.*portal\.//' | tr '\n' ' ')
say "portal-kde exports: ${impl:-nothing}"

# The frontend picks its interfaces when it starts: WirePlumber may have
# activated it before the KDE backend was up. Restart it now.
# Frontend debug in its own log: session close and app_id resolution
FELOG="$W/frontend-${LAYOUT}.log"
if [[ ${GDB:-0} == 1 ]]; then
  # Symbols from Debian's debuginfod; the backtrace lands in $FELOG
  DEBUGINFOD_URLS="https://debuginfod.debian.net" G_DEBUG=fatal-criticals \
    gdb -q -batch -ex "set debuginfod enabled on" -ex "set pagination off" \
      -ex run -ex "bt 30" -ex "info registers pc" \
      --args /usr/libexec/xdg-desktop-portal --replace > "$FELOG" 2>&1 &
elif [[ ${CORE:-0} == 1 ]]; then
  rm -f "$W/core"
  say "DIAGNOSTIC: frontend aborts on its first GLib-CRITICAL, core dump in $W/core"
  ( ulimit -c unlimited ; cd "$W" && G_DEBUG=fatal-criticals exec /usr/libexec/xdg-desktop-portal --replace ) \
    > "$FELOG" 2>&1 &
elif [[ ${NOASLR:-0} == 1 ]]; then
  say "DIAGNOSTIC: frontend started with ASLR disabled (setarch -R)"
  setarch -R "/usr/libexec/xdg-desktop-portal" --replace > "$FELOG" 2>&1 &
else
  G_MESSAGES_DEBUG=all "/usr/libexec/xdg-desktop-portal" --replace > "$FELOG" 2>&1 &
fi
say "xdg-desktop-portal restarted with --replace (pid $!)"
# Under emulation the frontend needs ~7 s to pick its backends: poll, do not guess
for ((i = 0; i < 90; i++)); do
  dbus-send --session --print-reply --dest=org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop \
    org.freedesktop.DBus.Properties.Get string:org.freedesktop.portal.RemoteDesktop string:version \
    > /dev/null 2>&1 && break
  sleep 2
done
say "frontend RemoteDesktop answered after ~$((i * 2)) s"

# Consent: the KDE dialog would be drawn on an invisible virtual output. The
# human granted consent for this disposable VM: pre-authorize remote-desktop.
# SetPermission(s table, b create, s id, s app, as permissions); app "" = host app
if dbus-send --session --print-reply --dest=org.freedesktop.impl.portal.PermissionStore \
     /org/freedesktop/impl/portal/PermissionStore \
     org.freedesktop.impl.portal.PermissionStore.SetPermission \
     string:kde-authorized boolean:true string:remote-desktop string:"" array:string:yes >> "$LOG" 2>&1; then
  say "remote-desktop pre-authorized"
else
  say "WARNING: pre-authorization failed"
fi

say "doctor: $(plugin doctor | tail -n 1)"
say "start: $(plugin start | tail -n 1)"
for ((i = 0; i < 90; i++)); do
  # No answer = the worker is gone (startup failed): stop polling
  st=$(plugin status | jq -r '.state // "gone"' 2>/dev/null)
  [[ $st == "ready" || $st == "closed" || $st == "gone" || -z $st ]] && break
  sleep 1
done
say "status after ${i}s: $(plugin status | jq -c '{state,logical_size,logical_source,frame_size,cursor_mode,cursor_visible,keyboard}')"
if [[ $st != "ready" ]]; then
  say "FAIL: session not ready; worker log:" ; plugin logs | tail -n 8 | tee -a "$LOG"
  exit 1
fi

say "capture: $(send '{"op":"capture"}' | jq -c '{ok,frame_size,error}')"
# Pointer before keyboard: tells a session-wide refusal from a keyboard-only one
say "move: $(send '{"op":"move","x":200,"y":150}' | jq -c '{ok,error}')"

# Every printable ASCII character, then Return so that `cat` flushes the line
EXPECTED=""
for ((c = 33; c < 127; c++)); do
  # shellcheck disable=SC2059  # octal escape built on purpose
  EXPECTED+=$(printf "\\$(printf '%03o' "$c")")
done
say "text: $(send "$(jq -cn --arg t "$EXPECTED" '{op:"text",text:$t}')" | jq -c '{ok,error}')"
say "enter: $(send '{"op":"chord","keys":[65293]}' | jq -c '{ok,error}')"
sleep 2

say "stop: $(plugin stop)"
GOT=$(head -n 1 "$TYPED" 2>/dev/null)
if [[ $GOT == "$EXPECTED" ]]; then
  say "RESULT: all 94 printable ASCII characters typed correctly"
else
  say "RESULT: mismatch"
  say "  sent: $EXPECTED"
  say "  got : $GOT"
  bad=""
  for ((c = 0; c < ${#EXPECTED}; c++)); do
    [[ ${EXPECTED:c:1} == "${GOT:c:1}" ]] || bad+="${EXPECTED:c:1}"
  done
  say "  first mismatches from position: ${bad:0:20} (positions shift after a lost char)"
fi
kill "$KWIN_PID" 2>/dev/null
pkill -x wireplumber ; pkill -x pipewire
pkill -f '^/usr/(lib/[^/]*/)?libexec/xdg-'
if [[ ${CORE:-0} == 1 ]]; then
  if [[ -s $W/core ]]; then
    say "core dump found, backtrace (also in $W/backtrace-${LAYOUT}.txt):"
    DEBUGINFOD_URLS="https://debuginfod.debian.net" gdb -q -batch -ex "set debuginfod enabled on" \
      -ex "bt 30" /usr/libexec/xdg-desktop-portal "$W/core" 2>&1 | grep -E '^#' | cut -c1-200 \
      | tee "$W/backtrace-${LAYOUT}.txt" | tee -a "$LOG"
  else
    say "no core dump: the frontend raised no GLib-CRITICAL this time"
  fi
fi
say "done (log: $LOG)"
