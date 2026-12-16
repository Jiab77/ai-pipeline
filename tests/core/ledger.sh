#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2034,SC2153,SC2329  # jq programs in single quotes; globals and stubs shared with the sourced core.sh
# ==============================================================================
# tests/core/ledger.sh — offline check of the action ledger
# ==============================================================================
# Sources core.sh in a private root (the real data/ and keys/ are never seen),
# then checks:
#   1. recording and rendering (lib/history.sh): real status, no output, huge and
#      non-JSON arguments, window size, "previous reply" line, off switch, and
#      no model or provider name anywhere
#   2. send_message: the ledger is a block at the top of the human message
#      (no extra message, text or media), on the wire only, never persisted
#   3. run_inference_loop: every executed tool is recorded with its REAL exit
#      code (fake provider, fake tool handler)
# No network, no key, no provider call.
#
# Usage: bash tests/core/ledger.sh
# Exit: 0 = all assertions passed, 1 = at least one failed, 2 = setup error.
# ==============================================================================

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/ledger.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT INT TERM

mkdir -p "${WORK}/root/data" || exit 2
export AIDE_ROOT="${WORK}/root" AIDE_DATA_DIR="${WORK}/root/data" AIDE_KEYS_DIR="${WORK}/root/keys" AIDE_CONF_DIR="${ROOT}/config"

# shellcheck source=/dev/null
source "${ROOT}/core.sh" >/dev/null 2>&1 || { printf 'FATAL: cannot source core.sh\n' >&2; exit 2; }
set +x

[[ $LEDGER_FILE == "${WORK}/root/data/ledger.jsonl" ]] || { printf 'FATAL: unexpected LEDGER_FILE %s\n' "$LEDGER_FILE" >&2; exit 2; }
PROVIDER="secretprovider" CHAT_MODEL="secret-model-9b"

PASS=0
FAIL=0
check() {
  # check <label> <actual> <expected>
  if [[ $2 == "$3" ]]; then
    printf 'PASS  %s\n' "$1" ; PASS=$((PASS + 1))
  else
    printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$3" "$2" ; FAIL=$((FAIL + 1))
  fi
}
has() { [[ $1 == *"$2"* ]] && echo yes || echo no; }

# ------------------------------------------------------------------------------
printf -- '-- 1. recording and rendering --\n'
check "no ledger yet: nothing rendered" "$(ledger_render)" ""

ledger_record_turn
r=$(ledger_render)
check "first message: no action yet" "$(has "$r" "(no action recorded yet)")" "yes"
check "first message: previous reply executed no tool" "$(has "$r" "Your previous reply executed no tool.")" "yes"

printf '{"path":"notes/a.md"}' | ledger_record_action read_file 0 false
printf '{"cmd":"make test\\nmake install"}' | ledger_record_action exec_command 2 false
printf '{}' | ledger_record_action get_datetime 0 true
head -c 300000 /dev/zero | tr '\0' 'x' | jq -Rsc '{path:"big.txt", content:.}' | ledger_record_action write_file 0 false
printf 'not json at all' | ledger_record_action web_search 0 false
r=$(ledger_render)
check "ok action" "$(has "$r" "| read_file | notes/a.md | ok")" "yes"
check "failed action shows the real exit code" "$(has "$r" "| exec_command | make test make install | FAILED (exit 2)")" "yes"
check "empty output is said" "$(has "$r" "| get_datetime | {} | ok, no output")" "yes"
check "300 KB arguments: recorded through stdin, target is the path" "$(has "$r" "| write_file | big.txt | ok")" "yes"
check "non-JSON arguments: recorded as text" "$(has "$r" "| web_search | not json at all | ok")" "yes"
check "previous reply: 5 tool calls counted" "$(has "$r" "Your previous reply executed 5 tool call(s)")" "yes"
check "every record is one valid JSON line" "$(jq -s 'length' "$LEDGER_FILE" 2>/dev/null)" "6"

ledger_record_turn
r=$(ledger_render)
check "a reply without tool is said so" "$(has "$r" "Your previous reply executed no tool.")" "yes"
check "older actions stay listed" "$(has "$r" "| read_file | notes/a.md | ok")" "yes"

LEDGER_SIZE=2
r=$(ledger_render)
check "window: only the last 2 actions" "$(grep -c ' | ' <<<"$r")" "2"
check "window: the oldest ones are left out" "$(has "$r" "read_file")" "no"
LEDGER_SIZE=0
check "LEDGER_SIZE=0 turns it off" "$(ledger_render)" ""
LEDGER_SIZE=20

check "no model or provider name in the ledger file" "$(grep -c -e secret "$LEDGER_FILE")" "0"

# ------------------------------------------------------------------------------
printf -- '\n-- 2. send_message: inside the human message, wire only --\n'
AUTH_TAG="TESTTAG"
get_system_prompt() { printf 'SYSTEM PROMPT'; }
run_inference_loop() { printf '%s' "$2" > "${WORK}/wire.json"; printf '%s' "$8" > "${WORK}/history.json"; }
restore_temp_state() { :; }
check_and_trigger_heartbeat() { :; }
log() { :; }
turns_before=$(grep -c '"type":"turn"' "$LEDGER_FILE")
send_message "Hello Jarvis" >/dev/null 2>&1
check "wire: one system message, then ONE user message (no extra message)" "$(jq -c '[.[].role]' "${WORK}/wire.json")" '["system","user"]'
check "wire: the user message starts with the ledger" "$(jq -r '.[-1].content | startswith("[PIPELINE ACTION LEDGER]")' "${WORK}/wire.json")" "true"
check "wire: the human text follows, [AUTH] line intact" "$(jq -r '.[-1].content | split("\n\n---\n\n") | .[-1] | startswith("[AUTH:TESTTAG] Hello Jarvis")' "${WORK}/wire.json")" "true"
check "history: no ledger passed to the loop" "$(jq -r 'map(.content | tostring | contains("PIPELINE ACTION LEDGER")) | any' "${WORK}/history.json")" "false"
check "history: no ledger persisted" "$(jq -r 'map(.content | tostring | contains("PIPELINE ACTION LEDGER")) | any' "$MESSAGES_FILE")" "false"
check "the new turn is recorded after rendering" "$(grep -c '"type":"turn"' "$LEDGER_FILE")" "$((turns_before + 1))"
check "wire: no model or provider name" "$(jq -r '.[-1].content' "${WORK}/wire.json" | grep -c secret)" "0"

# Media turn: the user content is an array of parts, the ledger is one more text part
: > "${WORK}/img.png"
EXTERNAL_FILE_LOADED="${WORK}/img.png"
is_image_file() { return 0; }
get_mime_type() { printf 'image/png'; }
media_to_b64() { printf 'QUJD' > "$TEMP_BASE64_OUTPUT"; }
handle_vision_request() { return 0; }
log_brain() { :; }
send_message "What is this?" >/dev/null 2>&1
check "media: no extra message (system prompt + history only)" "$(jq length "${WORK}/wire.json")" "$(($(jq length "${WORK}/history.json") + 1))"
check "media: parts are ledger text, [AUTH] text, image" \
  "$(jq -c '.[-1].content | map(.type)' "${WORK}/wire.json")" '["text","text","image_url"]'
check "media: the first part is the ledger" "$(jq -r '.[-1].content[0].text | startswith("[PIPELINE ACTION LEDGER]")' "${WORK}/wire.json")" "true"
check "media: the [AUTH] part is unchanged" "$(jq -r '.[-1].content[1].text | startswith("[AUTH:TESTTAG] What is this?")' "${WORK}/wire.json")" "true"

# ------------------------------------------------------------------------------
printf -- '\n-- 3. run_inference_loop: real exit codes recorded --\n'
unset -f run_inference_loop
# shellcheck source=/dev/null
source <(sed -n '/^run_inference_loop() {/,/^}/p' "${ROOT}/core.sh")

cat > "${WORK}/handler.sh" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
case $1 in
  read_file) echo "file content" ;;
  exec_command) echo "[ERROR] boom" >&2 ; exit 3 ;;
esac
EOF
chmod +x "${WORK}/handler.sh"
TOOLS_HANDLER="${WORK}/handler.sh"
RES_TOOLS='{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"plan.md\"}"}},{"id":"c2","type":"function","function":{"name":"exec_command","arguments":"{\"cmd\":\"rm -rf build\"}"}}]}}]}'
RES_TEXT='{"choices":[{"message":{"role":"assistant","content":"Done."}}]}'
: > "${WORK}/step"
api_call() {   # runs in $(...): the step count lives in a file
  printf x >> "${WORK}/step"
  case $(<"${WORK}/step") in
    x) printf "%s" "$RES_TOOLS" ;;
    xx) printf "%s" "$RES_TEXT" ;;
    *) ;;   # safety: an empty reply ends the loop, the test can never spin
  esac
}
get_credit_balance() { :; }
USE_ANIMATE=false
lines_before=$(wc -l < "$LEDGER_FILE")
run_inference_loop "m" '[{"role":"user","content":"go"}]' "all" "false" "silent" "false" "" "[]" "" >/dev/null 2>&1
new=$(tail -n +"$((lines_before + 1))" "$LEDGER_FILE")
check "two actions recorded" "$(jq -s 'map(select(.type == "action")) | length' <<<"$new")" "2"
check "read_file: exit 0, with output" "$(jq -sc 'map(select(.tool == "read_file"))[0] | [.target, .rc, .empty]' <<<"$new")" '["plan.md",0,false]'
check "exec_command: the real exit code 3" "$(jq -sc 'map(select(.tool == "exec_command"))[0] | [.target, .rc]' <<<"$new")" '["rm -rf build",3]'
r=$(ledger_render)
check "next message: the previous reply made 2 tool calls" "$(has "$r" "Your previous reply executed 2 tool call(s)")" "yes"

printf '\n-- %s passed, %s failed --\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
