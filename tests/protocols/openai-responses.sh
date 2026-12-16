#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # globals are read by the sourced core.sh
# ==============================================================================
# tests/protocols/openai-responses.sh — offline check of the /v1/responses wire
# ==============================================================================
# Sources core.sh, replaces curl with a stub that captures the request body,
# feeds api_call_type_responses() representative payloads and validates each
# body against the Responses API input rules. Nothing leaves the machine.
#
# Usage: bash tests/protocols/openai-responses.sh     (exit 0 = all OK)
# ==============================================================================

[[ -e $HOME/.debug ]] && set -x

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/oai-resp.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

cd "$ROOT" || exit 1
# shellcheck source=/dev/null
source core.sh >/dev/null 2>&1
set +x

curl() { cat > "${OUT}/body.${CASE}.json"; printf '{}'; }
curl_wrapper() { curl "$@"; }   # curl_wrapper uses curl-impersonate when installed: stub it too
PROVIDER=openai
PROVIDER_API_KEY=dummy
USE_TOR=false

run() { CASE=$1; api_call_type_responses "$2" "http://127.0.0.1:9" >/dev/null; }

T='[{"type":"function","function":{"name":"read_file","description":"Read","parameters":{"type":"object","properties":{"path":{"type":"string"}}}}}]'
run 1-simple '{"model":"m","messages":[{"role":"system","content":"SYS"},{"role":"user","content":"hi"}],"tools":'"$T"'}'
# Canonical history after a tool turn (what messages.json replays on every turn)
run 2-history '{"model":"m","messages":[{"role":"system","content":"SYS"},{"role":"user","content":"read a"},{"role":"assistant","content":"let me see","tool_calls":[{"id":"call_1","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"a\"}"}}]},{"role":"tool","tool_call_id":"call_1","name":"read_file","content":"A"},{"role":"assistant","content":"done"},{"role":"user","content":"next"}]}'
# Wire turn inside the loop: canonical assistant + raw function_call_output items
run 3-inturn '{"model":"m","messages":[{"role":"user","content":"read a b"},{"role":"assistant","content":null,"tool_calls":[{"id":"call_1","type":"function","function":{"name":"read_file","arguments":"{}"}},{"id":"call_2","type":"function","function":{"name":"read_file","arguments":"{}"}}]},{"type":"function_call_output","call_id":"call_1","output":"A"},{"type":"function_call_output","call_id":"call_2","output":"B"}]}'
run 4-image '{"model":"m","messages":[{"role":"user","content":[{"type":"text","text":"look"},{"type":"image_url","image_url":{"url":"data:image/png;base64,iVBORw0KGgo="}}]}]}'
run 5-video '{"model":"m","messages":[{"role":"user","content":[{"type":"text","text":"look"},{"type":"video_url","video_url":{"url":"data:video/mp4;base64,AAAA"}}]}]}'
# Assistant turn whose content is an array of text parts (other providers' shape)
run 6-asst-parts '{"model":"m","messages":[{"role":"user","content":"hi"},{"role":"assistant","content":[{"type":"text","text":"hello"}]},{"role":"user","content":"again"}]}'

fail=0
for f in "$OUT"/body.*.json; do
  c=${f#*body.} ; c=${c%.json}
  res=$(jq -r --arg c "$c" '
    .input as $in
    | [ (if has("messages") then "messages still present" else empty end),
        (if ($in | type) != "array" or ($in | length) == 0 then "no input" else empty end),
        ($in | to_entries[] | .key as $i | .value
          | if has("role") then
              (if (.role | IN("user", "assistant", "system", "developer")) | not then "input[\($i)] role \(.role)" else empty end),
              (if .content == null then "input[\($i)] content null" else empty end),
              (if (.content | type) == "array" then
                 (.role) as $r | .content[]
                 | select((if $r == "assistant" then (.type | IN("output_text", "refusal"))
                           else (.type | IN("input_text", "input_image", "input_file")) end) | not)
                 | "input[\($i)] \($r) part \(.type)"
               else empty end)
            elif .type == "function_call" then
              (if (.arguments | type) != "string" then "input[\($i)] arguments not a string" else empty end)
            elif .type == "function_call_output" then
              (.call_id as $id | if ([$in[:$i][] | select(.type == "function_call") | .call_id] | index($id)) == null
               then "input[\($i)] output \($id) without a prior function_call" else empty end)
            else "input[\($i)] unknown item" end),
        (.tools[]? | select(.type != "function" or .name == null) | "bad tool"),
        (if .store != false then "store is not false" else empty end)
      ] as $e
    | if ($e | length) == 0 then "OK    \($c)" else "FAIL  \($c): " + ($e | join("; ")) end' "$f" 2>&1)
  [[ -n $(tr -d '[:space:]' < "$f") ]] || res="FAIL  ${c}: empty request body"
  printf '%s\n' "$res"
  [[ $res == OK* ]] || fail=$((fail + 1))
done
printf -- '-- %s failure(s) --\n' "$fail"
(( fail == 0 ))
