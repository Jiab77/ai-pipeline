#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# plugins/desktop/desktop.sh — Desktop control plugin facade
# ==============================================================================
# Manages dependency checks, session lifecycle and JSON requests to the GJS
# worker. Uses Bash 3.2-compatible syntax; the backend currently requires Linux.
#
# Author: Jiab77
# Collaborator: Jarvis
# Version: 0.1.0
#
# No installation, sudo, TCP listener, autostart or stored permission tokens.
# ==============================================================================

# Options
set -u
umask 077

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
         '  start: one combined portal consent, background session bounded to 30 minutes' \
         '  send:  one JSON object on stdin; response means execution completed, not visual success' \
         '  status: never starts/reopens a session' \
         '  stop: releases inputs and closes the portal session; no automatic restart' \
         '  logs: structured lifecycle events, no typed content or screenshots' \
         '  No desktop activity occurs with doctor/selftest.'
}

# Checks
[[ $# == 1 ]] || { usage; exit 2; }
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
    printf '%s\n' "${RUN##*/}" > "$RUNTIME/current.new" || exit 1
    mv -- "$RUNTIME/current.new" "$CURRENT" || exit 1
    # Caller explicitly requests this bounded process. No system service is created.
    nohup gjs "$WORKER" --daemon "$RUN" </dev/null > "$RUN/events.jsonl" 2>&1 &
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
