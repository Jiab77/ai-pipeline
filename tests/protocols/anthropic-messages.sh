#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # globals are read by the sourced core.sh
# ==============================================================================
# tests/protocols/anthropic-messages.sh — offline check of the /v1/messages wire
# ==============================================================================
# Sources core.sh, replaces curl with a stub that captures the request body,
# feeds api_call_type_messages() representative payloads and validates each
# body against the Messages API rules. Nothing leaves the machine; no key used.
#
# Usage: bash tests/protocols/anthropic-messages.sh     (exit 0 = all OK)
# ==============================================================================

[[ -e $HOME/.debug ]] && set -x

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/anth-msg.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

cd "$ROOT" || exit 1
# shellcheck source=/dev/null
source core.sh >/dev/null 2>&1
# A key is never needed here, but keep traces off while core is loaded
set +x

curl() { cat > "${OUT}/body.${CASE}.json"; printf '{}'; }
curl_wrapper() { curl "$@"; }   # curl_wrapper uses curl-impersonate when installed: stub it too
PROVIDER=anthropic
PROVIDER_API_KEY=dummy
USE_TOR=false

run() { CASE=$1; api_call_type_messages "$2" "http://127.0.0.1:9" >/dev/null; }

T='[{"type":"function","function":{"name":"read_file","description":"Read","parameters":{"type":"object","properties":{"path":{"type":"string"}}}}}]'
run 1-simple '{"model":"m","messages":[{"role":"system","content":"SYS"},{"role":"user","content":"hi"}],"tools":'"$T"'}'
# Canonical history after a tool turn, ids from another provider, interrupted tool turn
run 2-history '{"model":"m","messages":[{"role":"system","content":"SYS"},{"role":"user","content":"read a"},{"role":"assistant","content":null,"tool_calls":[{"id":"functions.read_file:0","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"a\"}"}}]},{"role":"tool","tool_call_id":"functions.read_file:0","name":"read_file","content":"A"},{"role":"assistant","content":"done"},{"role":"user","content":"next"},{"role":"assistant","content":null,"tool_calls":[{"id":"toolu_9","type":"function","function":{"name":"read_file","arguments":"{}"}}]},{"role":"user","content":"again"}]}'
# Wire turn inside the loop: thinking + parallel tool_use, one result message per tool.
# The API would merge consecutive user turns; this check is stricter on purpose
# (one user message carrying every tool_result is the documented practice).
run 3-inturn '{"model":"m","messages":[{"role":"user","content":"read a b"},{"role":"assistant","content":[{"type":"thinking","thinking":"","signature":"sig"},{"type":"tool_use","id":"toolu_1","name":"read_file","input":{"path":"a"}},{"type":"tool_use","id":"toolu_2","name":"read_file","input":{"path":"b"}}]},{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"A"}]},{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_2","content":"B"}]}]}'
run 4-image '{"model":"m","messages":[{"role":"user","content":[{"type":"text","text":"look"},{"type":"image_url","image_url":{"url":"data:image/png;base64,iVBORw0KGgo="}}]}]}'
run 5-video '{"model":"m","messages":[{"role":"user","content":[{"type":"text","text":"look"},{"type":"video_url","video_url":{"url":"data:video/mp4;base64,AAAA"}}]}]}'

fail=0
for f in "$OUT"/body.*.json; do
  c=${f#*body.} ; c=${c%.json}
  res=$(jq -r --arg c "$c" '
    def blocks: if (.content | type) == "string" then [{type: "text", text: .content}] else (.content // []) end;
    .messages as $m
    | [ (if (.max_tokens | type) != "number" then "max_tokens missing" else empty end),
        (if has("system") and (.system | type) != "string" then "system not a string" else empty end),
        (if ($m | length) == 0 then "no messages" else empty end),
        ($m | to_entries[] | .key as $i | .value
          | (if (.role | IN("user", "assistant")) | not then "msg[\($i)] role \(.role)" else empty end),
            (if (blocks | length) == 0 then "msg[\($i)] empty content" else empty end),
            (if $i > 0 and $m[$i - 1].role == .role then "msg[\($i)] same role twice" else empty end),
            (blocks[] | select(.type | IN("text", "image", "tool_use", "tool_result", "thinking", "redacted_thinking", "document") | not)
              | "msg[\($i)] block \(.type)"),
            (blocks[] | select(.type == "text" and ((.text // "") == "")) | "msg[\($i)] empty text"),
            (blocks[] | select(.type == "tool_use" or .type == "tool_result") | (.id // .tool_use_id)
              | select(test("^[a-zA-Z0-9_-]+$") | not) | "msg[\($i)] bad tool id \(.)"),
            (if .role == "assistant" then
               ([blocks[] | select(.type == "tool_use") | .id] - [($m[$i + 1] // {content: []}) | blocks[] | select(.type == "tool_result") | .tool_use_id])[]
               | "msg[\($i)] tool_use \(.) unanswered in next message"
             else empty end)),
        (.tools[]? | select(.input_schema == null) | "tool \(.name) without input_schema")
      ] as $e
    | if ($e | length) == 0 then "OK    \($c)" else "FAIL  \($c): " + ($e | join("; ")) end' "$f" 2>&1)
  [[ -n $(tr -d '[:space:]' < "$f") ]] || res="FAIL  ${c}: empty request body"
  printf '%s\n' "$res"
  [[ $res == OK* ]] || fail=$((fail + 1))
done
printf -- '-- %s failure(s) --\n' "$fail"
(( fail == 0 ))
