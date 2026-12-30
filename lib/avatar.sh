#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# lib/avatar.sh — Shared avatar functions
# ==============================================================================
# Provides source-only shared functions
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.1.0
#
# Contract: LIB_DEPS
#
# Dependencies: core.sh
# Loading: source only; no output or caller shell-option changes on success.
# ==============================================================================

# Idempotent re-sourcing guard
[[ -n "${AVATAR_SH_LOADED:-}" ]] && return 0

# Execution guard: this file is sourced, never executed
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    printf 'avatar.sh: library must be SOURCED, not executed (source %s)\n' "${BASH_SOURCE[0]}" >&2
    exit 1
fi

AVATAR_SH_LOADED=1

# -----------------------------------------------------------------------------
# Avatar Functions
# -----------------------------------------------------------------------------

# Brings the AI avatar to life on the desktop, when it is enabled
avatar_start() {
  [[ -x $AVATAR_HANDLER ]] || return
  # shellcheck disable=SC2034  # read by cleanup_the_mess, in core.sh
  "$AVATAR_HANDLER" start </dev/null >/dev/null && AVATAR_STARTED=true
}

# Shows a mood on the AI avatar, when it is on the desktop
avatar_react() {
  [[ -x $AVATAR_HANDLER ]] && "$AVATAR_HANDLER" play "$1" </dev/null &>/dev/null &
}
