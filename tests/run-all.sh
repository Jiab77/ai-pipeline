#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tests/run-all.sh — run every offline test suite and summarize
# ==============================================================================
# No network, no key, no paid call: each suite works in its own temp dir or
# sandbox copy. tests/archives/ is NOT run (frozen v2-era harnesses).
#
# Usage: bash tests/run-all.sh [--verbose]
#   --verbose  print each suite's full output (default: failures only)
# Exit: 0 = every suite passed, 1 = at least one suite failed.
# ==============================================================================

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERBOSE=false
if [[ ${1:-} == --verbose ]]; then VERBOSE=true; fi

SUITES=(
  "lib/run-all.sh"
  "core/keyring-cache.sh"
  "core/ledger.sh"
  "cli/chat-routing.sh"
  "tools/guards.sh"
  "web/memory-api.sh"
  "protocols/anthropic-messages.sh"
  "protocols/openai-chat.sh"
  "protocols/openai-responses.sh"
  "protocols/effort.sh"
  "protocols/prompt-cache.sh"
  "providers/vercel_free.sh"
  "install/installer.sh"
  "engines-v3/run-all.sh"
  "jarnet-selftest.sh"
)

failed=0
for suite in "${SUITES[@]}"; do
  start=$SECONDS
  out=$(bash "${HERE}/${suite}" </dev/null 2>&1)
  rc=$?
  if [[ $rc -eq 0 ]]; then status="ok  "; else status="FAIL"; failed=$((failed + 1)); fi
  printf '%s  %-34s %3ss  %s\n' "$status" "$suite" "$((SECONDS - start))" \
    "$(printf '%s\n' "$out" | grep -E 'passed|failure|PASS ·|PASS=' | tail -1 | sed 's/\x1b\[[0-9;]*m//g')"
  if [[ $VERBOSE == true ]]; then
    printf '%s\n\n' "$out"
  elif [[ $rc -ne 0 ]]; then
    printf '%s\n' "$out" | grep -E '^(FAIL|FATAL)|FAIL ' | sed 's/^/      /'
  fi
done

printf '\n%s suite(s) failed out of %s\n' "$failed" "${#SUITES[@]}"
(( failed == 0 ))
