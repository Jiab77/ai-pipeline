#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034
# ==============================================================================
# lib/clients.sh — Tor proxy endpoints for each client
# ==============================================================================
# Provides the only load_tor_config of the pipeline. Every client must let Tor
# resolve the hostnames, but each one spells it differently, and the same
# scheme name does not mean the same thing to all of them: one variable per
# client, so that no caller has to remember which spelling it needs.
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.1.0
#
# Contract:
#   load_tor_config — Read the SOCKS port from $TOR_CONFIG and set TOR_HOST,
#                     TOR_PORT, TOR_PROXY, TOR_PROXY_BROWSER.
#                     Returns 1 when $TOR_CONFIG cannot be read: the caller
#                     decides what follows (exit, error, or no Tor).
#
# Dependencies: grep, cut
# Loading: source only; no output or caller shell-option changes on success.
# ==============================================================================

# Idempotent re-sourcing guard (project's composition-root pattern)
[[ -n "${CLIENTS_SH_LOADED:-}" ]] && return 0

# Execution guard: this file is sourced, never executed
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    printf 'clients.sh: library must be SOURCED, not executed (source %s)\n' "${BASH_SOURCE[0]}" >&2
    exit 1
fi

CLIENTS_SH_LOADED=1

# One proxy URL per client, all meaning "Tor resolves the hostnames":
#   TOR_PROXY          curl      socks5h   curl's socks5 resolves the hostname
#                                          locally: a DNS leak outside Tor,
#                                          without any error (man curl)
#   TOR_PROXY_BROWSER  Chromium  socks5    it refuses socks5h; its socks5 sends
#                                          the hostname to the proxy
load_tor_config() {
  [[ -r ${TOR_CONFIG:-} ]] || return 1

  # Parse and set Tor config
  TOR_HOST="127.0.0.1"
  TOR_PORT=$(grep -v "#" "$TOR_CONFIG" | grep -m1 "SOCKSPort" | cut -d' ' -f2)
  TOR_PROXY="socks5h://${TOR_HOST}:${TOR_PORT}"
  TOR_PROXY_BROWSER="socks5://${TOR_HOST}:${TOR_PORT}"
}

# Same contract as Tor: the session browser (desktop) or agent tab (mobile) started
# by tools/web-browse.sh is stopped by the pipeline. The tool owns the logic.
stop_web_browse() {
  local wb="${AIDE_ROOT}/tools/web-browse.sh"
  [[ -x $wb && -r "${TMPDIR:-/tmp}/web-browse.state" ]] || return 0
  "$wb" --shutdown &>/dev/null
  return 0
}

# Same contract as Tor: the pipeline does not leave behind the uid 2000 channel that
# tools/web-browse.sh opens on localhost (wireless debugging). Only localhost:* devices
# are dropped (a USB device is left alone), and an adb server that is not running is
# not started just to be queried. The next mobile session reconnects on its own.
disconnect_local_adb() {
  command -v adb &>/dev/null || return 0
  # Anchored on the adb binary (bare or full path): a loose pattern matches any shell
  # whose command line merely contains the pattern text
  pgrep -f "(^|/)adb .*fork-server" &>/dev/null || return 0
  local dev _state
  while read -r dev _state; do
    [[ $dev == localhost:* ]] && adb disconnect "$dev" &>/dev/null
  done < <(adb devices 2>/dev/null)
  return 0
}
