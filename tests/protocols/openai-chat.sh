#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2154  # jq programs in single quotes; globals shared with the sourced core.sh
# ==============================================================================
# tests/protocols/openai-chat.sh — offline check of the /v1/chat/completions path
# ==============================================================================
# The protocol used by most providers. Sources core.sh in a private root (the
# real data/ and keys/ are never touched), replaces curl AND curl_wrapper with a
# stub that captures the request body, and checks:
#   1. handle_response(): the WIRE shape keeps reasoning_content for the current
#      turn, the PERSISTED shape (messages.json) stays canonical
#   2. api_call_type_completions(): reasoning_content reaches the provider,
#      except for the ones that reject it (groq, *grok*, *openai* models)
#   3. both chained, as the inference loop does between two tool steps
# Nothing leaves the machine.
#
# Usage: bash tests/protocols/openai-chat.sh     (exit 0 = all OK)
# ==============================================================================

[[ -e $HOME/.debug ]] && set -x

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/oai-chat.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

# Private root: the sourced core must never see the real data/ or keys/
mkdir -p "${OUT}/root"
export AIDE_ROOT="${OUT}/root" AIDE_DATA_DIR="${OUT}/root/data" AIDE_KEYS_DIR="${OUT}/root/keys" AIDE_CONF_DIR="${ROOT}/config"

# shellcheck source=/dev/null
source "${ROOT}/core.sh" >/dev/null 2>&1 || { printf 'FATAL: cannot source core.sh\n' >&2; exit 2; }
set +x

curl() { cat > "${OUT}/body.json"; printf '{}'; }
curl_wrapper() { curl "$@"; }   # curl_wrapper uses curl-impersonate when installed: stub it too
PROVIDER_API_KEY=dummy
USE_TOR=false

PASS=0
FAIL=0
check() {
  if [[ $2 == "$3" ]]; then
    printf 'PASS  %s\n' "$1" ; PASS=$((PASS + 1))
  else
    printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$3" "$2" ; FAIL=$((FAIL + 1))
  fi
}

# Provider responses (shape of a DeepSeek thinking-mode reply)
RES_TOOLS='{"choices":[{"message":{"role":"assistant","content":"","reasoning_content":"Read the file, then check the time.","tool_calls":[{"id":"call_00","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"a.md\"}"}},{"id":"call_01","type":"function","function":{"name":"get_datetime","arguments":"{}"}}],"annotations":[],"refusal":null,"audio":null}}]}'
RES_TEXT='{"choices":[{"message":{"role":"assistant","content":"Salut Jo","reasoning_content":"A greeting."}}]}'
RES_EMPTY_RC='{"choices":[{"message":{"role":"assistant","content":"x","reasoning_content":""}}]}'
RES_OBJ_ARGS='{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"c2","type":"function","function":{"name":"edit_file","arguments":{"path":"b"}}}]}}]}'

printf -- '-- 1. handle_response: wire vs persisted shape --\n'
PROVIDER=deepseek
handle_response "$RES_TOOLS"
check "tools turn: wire keeps reasoning_content" "$(jq -r '.reasoning_content' <<<"$assistant_msg")" "Read the file, then check the time."
check "tools turn: persisted shape is canonical" "$(jq -c 'keys' <<<"$history_assistant_msg")" '["content","role","tool_calls"]'
check "tools turn: no provider-specific key on the wire" "$(jq -c 'keys' <<<"$assistant_msg")" '["content","reasoning_content","role","tool_calls"]'
check "tools turn: call ids and order kept" "$(jq -c '[.tool_calls[].id]' <<<"$assistant_msg")" '["call_00","call_01"]'
check "tools turn: empty content becomes null" "$(jq -c '.content' <<<"$history_assistant_msg")" 'null'

handle_response "$RES_TEXT"
check "text turn: wire keeps reasoning_content" "$(jq -r '.reasoning_content' <<<"$assistant_msg")" "A greeting."
check "text turn: persisted shape has no reasoning" "$(jq -c 'keys' <<<"$history_assistant_msg")" '["content","role"]'

handle_response "$RES_EMPTY_RC"
check "empty reasoning: no empty field on the wire" "$(jq -c 'has("reasoning_content")' <<<"$assistant_msg")" 'false'

handle_response "$RES_OBJ_ARGS"
check "object arguments: coerced to a string (wire)" "$(jq -r '.tool_calls[0].function.arguments | type' <<<"$assistant_msg")" 'string'
check "object arguments: coerced to a string (persisted)" "$(jq -r '.tool_calls[0].function.arguments | type' <<<"$history_assistant_msg")" 'string'

# A whole file in a tool call must not hit the 128 KB argument limit (E2BIG)
jq -nc --rawfile c <(head -c 300000 /dev/zero | tr '\0' 'x') \
  '{choices:[{message:{role:"assistant",content:null,reasoning_content:"write it",tool_calls:[{id:"c3",type:"function",function:{name:"write_file",arguments:({path:"big.txt",content:$c}|tostring)}}]}}]}' \
  > "${OUT}/big.json"
handle_response "$(<"${OUT}/big.json")"
check "300 KB tool call: wire shape built" "$(jq -r '.tool_calls[0].function.arguments | length > 300000' <<<"$assistant_msg")" 'true'
check "300 KB tool call: persisted shape built" "$(jq -r '.tool_calls[0].function.name' <<<"$history_assistant_msg")" 'write_file'

printf -- '-- 2. api_call_type_completions: reasoning_content on the wire --\n'
# Request replaying an assistant tool turn that carries reasoning_content
REQ='{"model":"MODEL","messages":[{"role":"user","content":"read a"},{"role":"assistant","content":null,"reasoning_content":"plan","tool_calls":[{"id":"call_1","type":"function","function":{"name":"read_file","arguments":"{}"}}]},{"role":"tool","tool_call_id":"call_1","name":"read_file","content":"A"}],"tools":[{"type":"function","function":{"name":"read_file","parameters":{"type":"object","properties":{}}}}]}'
send() {
  PROVIDER=$1
  : > "${OUT}/body.json"
  api_call_type_completions "${REQ/MODEL/$2}" "http://127.0.0.1:9" >/dev/null 2>&1
  jq -r '.messages[1].reasoning_content // "removed"' "${OUT}/body.json" 2>/dev/null || printf 'no body'
}
check "deepseek: reasoning_content sent back"      "$(send deepseek deepseek-flash)" 'plan'
check "groq: reasoning_content removed"            "$(send groq qwen-qwq)" 'removed'
check "openai model: reasoning_content removed"    "$(send vercel openai/gpt-oss)" 'removed'
check "grok model: reasoning_content removed"      "$(send vercel x-ai/grok-4)" 'removed'

printf -- '-- 3. two tool steps of the same turn, as the inference loop chains them --\n'
PROVIDER=deepseek
handle_response "$RES_TOOLS"
step2=$(jq -nc --argjson a "$assistant_msg" '{model:"deepseek-flash",messages:[{role:"user",content:"hi"}, $a,
  {role:"tool",tool_call_id:"call_00",name:"read_file",content:"A"},
  {role:"tool",tool_call_id:"call_01",name:"get_datetime",content:"22:41"}]}')
: > "${OUT}/body.json"
api_call_type_completions "$step2" "http://127.0.0.1:9" >/dev/null 2>&1
check "step 2 request carries the step 1 reasoning" "$(jq -r '.messages[1].reasoning_content' "${OUT}/body.json")" "Read the file, then check the time."
check "step 2 request keeps tool results paired" "$(jq -c '[.messages[2:][].tool_call_id]' "${OUT}/body.json")" '["call_00","call_01"]'

printf -- '-- 4. mistral: strict fields, reasoning_effort, content chunks --\n'
BACKEND=external
mistral_send() {
  PROVIDER=mistral REASONING_EFFORT=$2
  : > "${OUT}/body.json"
  api_call_type_completions "$(jq -c --arg m "$1" --argjson e "$3" '.model = $m | .reasoning = {enabled: $e}' <<<"$REQ")" "http://127.0.0.1:9" >/dev/null 2>&1
  jq -c '{reasoning, reasoning_effort} | with_entries(select(.value != null))' "${OUT}/body.json" 2>/dev/null || printf 'no body'
}
check "large 4: reasoning dropped, effort sent"     "$(mistral_send mistral-large-4 medium true)" '{"reasoning_effort":"medium"}'
check "large 4: 'none' becomes its lowest level"    "$(mistral_send mistral-large-latest none true)" '{"reasoning_effort":"low"}'
check "small 4: 'none' sent as is"                  "$(mistral_send mistral-small-latest none true)" '{"reasoning_effort":"none"}'
check "medium 3.5: 'max' becomes high"              "$(mistral_send mistral-medium-3-5 max true)" '{"reasoning_effort":"high"}'
check "reasoning disabled: no reasoning field at all" "$(mistral_send mistral-large-4 high false)" '{}'
check "model without effort: no reasoning field"    "$(mistral_send codestral-latest high true)" '{}'

PROVIDER=mistral REASONING_EFFORT=high
RES_CHUNKS='{"choices":[{"message":{"role":"assistant","content":[{"type":"thinking","thinking":[{"type":"text","text":"Plan it."}]},{"type":"text","text":"Bonjour Jo"}]}}]}'
handle_response "$RES_CHUNKS"
check "chunks: displayed text"       "$content" 'Bonjour Jo'
check "chunks: displayed reasoning"  "$reasoning" 'Plan it.'
check "chunks: persisted as text"    "$(jq -c '.content' <<<"$history_assistant_msg")" '"Bonjour Jo"'
check "chunks: wire keeps the chunks" "$(jq -c '[.content[].type]' <<<"$assistant_msg")" '["thinking","text"]'
RES_CHUNKS_TOOLS='{"choices":[{"message":{"role":"assistant","content":[{"type":"thinking","thinking":[{"type":"text","text":"Need a."}]}],"tool_calls":[{"id":"D681PevKs","type":"function","function":{"name":"a","arguments":"{}"}}]}}]}'
handle_response "$RES_CHUNKS_TOOLS"
check "chunks + tools: persisted content is null" "$(jq -c '.content' <<<"$history_assistant_msg")" 'null'
check "chunks + tools: wire keeps the thinking"   "$(jq -c '[.content[].type]' <<<"$assistant_msg")" '["thinking"]'

printf -- '-- %s passed, %s failed --\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
