#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # jq programs in single quotes; globals are read by the sourced core.sh
# ==============================================================================
# tests/protocols/prompt-cache.sh — offline check of the prompt cache on the wire
# ==============================================================================
# Sources core.sh, replaces curl with a stub that captures the request body and
# checks which cache fields and markers each provider receives (from each
# provider's API documentation, 2026-12-30). Nothing leaves the machine; no real
# key is used.
#
# Usage: bash tests/protocols/prompt-cache.sh     (exit 0 = all OK)
# ==============================================================================

[[ -e $HOME/.debug ]] && set -x

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/prompt-cache.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

cd "$ROOT" || exit 1
# shellcheck source=/dev/null
source core.sh >/dev/null 2>&1
# A key is never needed here, but keep traces off while core is loaded
set +x

curl() { cat > "${OUT}/body.json"; printf '{}'; }
curl_wrapper() { curl "$@"; }   # curl_wrapper uses curl-impersonate when installed: stub it too
BACKEND=external
PROVIDER_API_KEY=dummy-key-123
PROMPT_CACHE_KEY=42
USE_TOR=false
ZDR_ENFORCED=false
DEBUG=false
TEMP_PAYLOAD_SYSTEM="${OUT}/system.txt"

pass=0 fail=0
check() {
  if [[ $2 == "$3" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$3" "$2"
  fi
}

# Second turn, after a first one with a tool call; the current message is u2
TURN='[{"role":"system","content":"sys"},{"role":"user","content":"u1"},
  {"role":"assistant","content":"","tool_calls":[{"id":"c1","type":"function","function":{"name":"t","arguments":"{}"}}]},
  {"role":"tool","tool_call_id":"c1","content":"out"},{"role":"assistant","content":"a1"},{"role":"user","content":"u2"}]'

send() {
  PROVIDER=$1
  rm -f "${OUT}/body.json"
  api_call "$(jq -nc --arg model "$2" --argjson messages "$3" '{model: $model, messages: $messages, reasoning: {enabled: false}}')" "http://127.0.0.1:9" >/dev/null 2>&1
}

# Cache fields and marked texts for: provider model [messages]
wire() {
  send "$1" "$2" "${3:-$TURN}"
  jq -r '
    [ (.cache_control | select(.) | "auto"),
      (.prompt_cache_key | select(.) | "key=\(.)"),
      (.session_id | select(.) | "session=\(.)"),
      (.providerOptions.gateway.caching | select(.) | "gateway=\(.)"),
      ((if (.system | type) == "array" then .system[] else empty end),
       ((.messages // .input)[].content | arrays[])
       | select(.cache_control or .prompt_cache_breakpoint) | .text) ] | join(" ")
  ' "${OUT}/body.json" 2>/dev/null
}

# ---- Claude: nothing without markers -----------------------------------------
check "anthropic"                "$(wire anthropic claude-opus-5-6)"                   'auto sys u1 a1'
check "venice claude"            "$(wire venice claude-opus-5-6)"                      'key=42 u1'
check "openrouter claude"        "$(wire openrouter anthropic/claude-opus-5.6)"        'auto session=42 sys u1 a1'
check "openrouter claude latest" "$(wire openrouter '~anthropic/claude-sonnet-latest')" 'auto session=42 sys u1 a1'
check "vercel claude"            "$(wire vercel anthropic/claude-opus-5.6)"            'session=42 gateway=auto'

# ---- OpenAI: markers from GPT-5.6, a key before --------------------------------
check "openai gpt-6"             "$(wire openai gpt-6-astra)"                          'sys u1'
check "openai gpt-5.6"           "$(wire openai gpt-5.6-sol)"                          'sys u1'
check "openai gpt-5.5"           "$(wire openai gpt-5.5)"                              'key=42'
check "openai gpt-5.4-mini"      "$(wire openai gpt-5.4-mini)"                         'key=42'
check "openai gpt-5-mini"        "$(wire openai gpt-5-mini)"                           'key=42'
check "openrouter openai"        "$(wire openrouter openai/gpt-6-astra)"               'session=42 sys u1'

# ---- the others ----------------------------------------------------------------
check "openrouter qwen"          "$(wire openrouter qwen/qwen3.6-plus)"                'session=42 sys u1'
check "openrouter glm"           "$(wire openrouter z-ai/glm-5.3-flash)"               'session=42'
check "openrouter gemini"        "$(wire openrouter google/gemini-3.8-flash)"          'session=42'
check "openrouter_free"          "$(wire openrouter_free openrouter/free)"             'session=42'
check "vercel_free"              "$(wire vercel_free alibaba/qwen4-35b-a3b)"           'session=42 gateway=auto'
check "venice glm"               "$(wire venice z-ai-glm-5-3-flash)"                   'key=42'
check "kimi"                     "$(wire kimi kimi-k3.1-pro)"                          'key=42'
check "mistral"                  "$(wire mistral mistral-large-4)"                     'key=42'
check "xai"                      "$(wire xai grok-4.7)"                                'key=42'
for provider in cyberneurova deepseek groq huggingface liquid mammouth zai zai_plan; do
  check "$provider: nothing"     "$(wire "$provider" m)"                               ''
done

# ---- where the markers go -----------------------------------------------------
FIRST='[{"role":"system","content":"sys"},{"role":"user","content":"u1"}]'
check "first turn: system only"  "$(wire anthropic claude-opus-5-6 "$FIRST")"          'auto sys'
ALONE='[{"role":"user","content":[{"type":"text","text":"look"},{"type":"image_url","image_url":{"url":"data:image/png;base64,AA"}}]}]'
check "single message: no cache" "$(wire anthropic claude-opus-5-6 "$ALONE")"          ''
check "single message: vercel"   "$(wire vercel anthropic/claude-opus-5.6 "$ALONE")"   ''
LOOP=$(jq -c '. + [{role: "assistant", content: "a2", tool_calls: [{id: "c2", type: "function", function: {name: "t", arguments: "{}"}}]}, {role: "tool", tool_call_id: "c2", content: "out2"}]' <<< "$TURN")
check "tool loop: same places"   "$(wire anthropic claude-opus-5-6 "$LOOP")"           'auto sys u1 a1'
MEDIA=$(jq -c '.[1].content = [{type: "text", text: "u1"}, {type: "image_url", image_url: {url: "data:image/png;base64,AA"}}]' <<< "$TURN")
check "image in the old message" "$(wire anthropic claude-opus-5-6 "$MEDIA")"          'auto sys u1 a1'

# ---- nothing else changes ------------------------------------------------------
# Without the cache fields, a lone text block being the same as plain text
bare='del(.session_id, .prompt_cache_key, .providerOptions.gateway.caching)
  | walk(if type == "object" then
      del(.cache_control, .prompt_cache_breakpoint)
      | with_entries(if (.value | type) == "array" and (.value | length) == 1 and (.value[0] | type) == "object" and (.value[0] | keys) == ["text", "type"]
                     then .value = .value[0].text else . end)
    else . end)'
for target in "anthropic claude-opus-5-6" "venice claude-opus-5-6" "openrouter anthropic/claude-opus-5.6" "openai gpt-6-astra" "vercel m" "kimi kimi-k3.1-pro"; do
  read -r provider model <<< "$target"
  send "$provider" "$model" "$LOOP"
  with=$(jq -cS "$bare" "${OUT}/body.json")
  # shellcheck disable=SC2329  # called by api_call
  (apply_prompt_cache() { printf '%s' "$1"; }; send "$provider" "$model" "$LOOP")
  without=$(jq -cS "$bare" "${OUT}/body.json")
  check "$provider: same request without the cache fields" "$with" "${without:-empty}"
done

# ---- local backends ------------------------------------------------------------
BACKEND=ollama PROVIDER=anthropic
check "local: untouched"         "$(apply_prompt_cache '{"model":"claude-x","messages":[1,2]}')" '{"model":"claude-x","messages":[1,2]}'

printf '\nPASS=%d FAIL=%d\n' "$pass" "$fail"
(( fail == 0 ))
