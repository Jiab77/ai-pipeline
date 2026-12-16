#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2034  # literal patterns; globals read by the extracted loop
# ==============================================================================
# tests/cli/chat-routing.sh — offline check of the chat loop input routing
# ==============================================================================
# Extracts the REAL input loop of run_chat (cli.sh) into a function and drives
# it with scripted inputs. Nothing else of cli.sh or core.sh is sourced: no
# model, no key, no network, no file outside the temp dir.
#
# `read` is replaced by a function that returns the next scripted input, as
# readline does with bracketed paste: a pasted block arrives as ONE value that
# contains newlines.
#
# What it proves
#   1. the multi-line paste pattern is the FIRST pattern of the case
#   2. the catch-all `*)` is the LAST pattern of the case
#   3. a plain message goes to send_message
#   4. a pasted block that starts with /run is sent, never executed locally
#   5. a pasted block that starts with /quit is sent, the loop goes on
#   6. a single-line /run is still executed locally (human command)
#   7. empty input is skipped
#   8. /quit ends the loop
#
# Usage: bash tests/cli/chat-routing.sh
# Exit: 0 = all assertions passed, 1 = at least one failed, 2 = setup error.
# ==============================================================================

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLI="${ROOT}/cli.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/chat-routing.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT INT TERM

PASS=0
FAIL=0
check() {
  # check <actual> <expected> <label>
  if [[ $1 == "$2" ]]; then
    PASS=$((PASS + 1)); printf '  PASS %s\n' "$3"
  else
    FAIL=$((FAIL + 1)); printf '  FAIL %s\n       expected: %q\n       actual:   %q\n' "$3" "$2" "$1"
  fi
}

[[ -r $CLI ]] || { printf 'FATAL: cannot read %s\n' "$CLI" >&2; exit 2; }

# ------------------------------------------------------------------------------
# Extract the loop: from 'while true; do' after the "Magic loop" marker of
# run_chat to its closing 'done' (same 2-space indentation)
# ------------------------------------------------------------------------------
LOOP="${WORK}/loop.sh"
{
  printf 'chat_loop() {\n'
  sed -n '/^run_chat() {/,/^}/p' "$CLI" | sed -n '/^  # Magic loop/,/^  done$/p'
  printf '}\n'
} > "$LOOP"
if ! grep -q '^  while true; do$' "$LOOP" || ! grep -q '^  done$' "$LOOP"; then
  printf 'FATAL: cannot find the chat loop in run_chat\n' >&2; exit 2
fi
bash -n "$LOOP" || { printf 'FATAL: extracted loop does not parse\n' >&2; exit 2; }

# ------------------------------------------------------------------------------
# 1-2. Static order of the case patterns (first and last)
# ------------------------------------------------------------------------------
printf '\n== case pattern order\n'
patterns=$(sed -n '/^    case \$USER_MSG in$/,/^    esac$/p' "$LOOP" | grep -E '^      [^ #].*\)$')
check "$(head -n 1 <<<"$patterns")" "      *\$'\\n'*)" "1. the multi-line paste pattern comes first"
check "$(tail -n 1 <<<"$patterns")" "      *)" "2. the catch-all pattern comes last"

# ------------------------------------------------------------------------------
# 3-8. Dynamic routing with stubs
# ------------------------------------------------------------------------------
# shellcheck source=/dev/null
source "$LOOP"

INPUTS=()
INPUT_POS=0
read() {
  # Mimics `read -e -p PROMPT -r USER_MSG`: one scripted value per call, EOF at the end
  (( INPUT_POS < ${#INPUTS[@]} )) || return 1
  USER_MSG="${INPUTS[INPUT_POS]}"
  INPUT_POS=$((INPUT_POS + 1))
  return 0
}
SENT=()
send_message() { SENT+=("$1"); }
history() { :; }
log_step() { :; }
log_warn() { :; }
log_info() { :; }
draw_line() { :; }
get_term_width() { echo 80; }
custom_prompt=""

run_inputs() {
  # run_inputs <input>... : resets the state, runs the loop, records the outcome
  INPUTS=("$@") INPUT_POS=0 SENT=() LOCAL_RUN=""
  chat_loop >/dev/null 2>&1
  CONSUMED=$INPUT_POS
}

printf '\n== routing\n'
paste_run=$'/run touch '"${WORK}"$'/pwned\nplease explain this command'
paste_quit=$'/quit\nwhy does this command end the session?'
run_inputs "Yo" "" "$paste_run" "$paste_quit" "/run LOCAL_RUN=yes" "/quit" "never read"

check "${#SENT[@]}" "3" "3-5. exactly three messages were sent to the model"
check "${SENT[0]:-}" "Yo" "3. a plain message is sent"
check "${SENT[1]:-}" "$paste_run" "4. a pasted block starting with /run is sent as a message"
check "$([[ -e ${WORK}/pwned ]] && echo executed || echo not-executed)" "not-executed" \
  "4. ... and is never executed locally"
check "${SENT[2]:-}" "$paste_quit" "5. a pasted block starting with /quit is sent, the loop goes on"
check "${LOCAL_RUN:-}" "yes" "6. a single-line /run is executed locally"
check "$CONSUMED" "6" "7-8. empty input skipped, /quit ends the loop before the next input"

printf '\n-- %s passed, %s failed --\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
