#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # jq programs in single quotes; globals are read by the sourced core.sh
# ==============================================================================
# tests/protocols/effort.sh — offline check of /effort on the wire and of /launch
# ==============================================================================
# Sources core.sh, replaces curl with a stub that captures the request body and
# checks which reasoning fields each provider receives for a given effort
# (field names and levels from each provider's API documentation, 2026-12-06).
# Then drives launch_ext_app with a fake app on PATH that records its
# environment. Nothing leaves the machine; no real key is used.
#
# Usage: bash tests/protocols/effort.sh     (exit 0 = all OK)
# ==============================================================================

[[ -e $HOME/.debug ]] && set -x

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/effort.XXXXXX")"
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
USE_TOR=false
ZDR_ENFORCED=false
DEBUG=false

pass=0 fail=0
check() {
  if [[ $2 == "$3" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$3" "$2"
  fi
}

# Wire reasoning fields for: provider model effort [reasoning enabled]
wire() {
  PROVIDER=$1 CHAT_MODEL=$2 REASONING_EFFORT=$3
  local enabled=${4:-true}
  local p='{"model":"'"$2"'","messages":[{"role":"system","content":"S"},{"role":"user","content":"hi"}],"reasoning":{"enabled":'"$enabled"'},"stream":false}'
  rm -f "${OUT}/body.json"
  case $PROVIDER in
    openai|xai) api_call_type_responses "$p" "http://127.0.0.1:9" >/dev/null 2>&1 ;;
    anthropic) api_call_type_messages "$p" "http://127.0.0.1:9" >/dev/null 2>&1 ;;
    *) api_call_type_completions "$p" "http://127.0.0.1:9" >/dev/null 2>&1 ;;
  esac
  jq -c '{reasoning, reasoning_effort, thinking, output_config} | with_entries(select(.value != null))' "${OUT}/body.json" 2>/dev/null
}

# ---- every provider, effort high ---------------------------------------------
check "anthropic high"        "$(wire anthropic claude-opus-5-5 high)"   '{"output_config":{"effort":"high"}}'
check "openai high"           "$(wire openai gpt-x high)"                '{"reasoning":{"effort":"high","summary":"auto"}}'
check "openrouter high"       "$(wire openrouter m high)"                '{"reasoning":{"effort":"high"}}'
check "openrouter_free high"  "$(wire openrouter_free m high)"           '{"reasoning":{"effort":"high"}}'
check "vercel high"           "$(wire vercel m high)"                    '{"reasoning":{"effort":"high"}}'
check "venice high"           "$(wire venice m high)"                    '{"reasoning":{"effort":"high"}}'
check "xai high"              "$(wire xai grok-4.7 high)"                '{"reasoning":{"effort":"high","summary":"auto"}}'
check "mistral large 4 high"  "$(wire mistral mistral-large-4 high)"     '{"reasoning_effort":"high"}'
check "mistral small 4 low -> high" "$(wire mistral mistral-small-latest low)" '{"reasoning_effort":"high"}'
check "mistral codestral: nothing" "$(wire mistral codestral-latest high)" '{}'
check "deepseek high"         "$(wire deepseek deepseek-flash high)"     '{"reasoning_effort":"high","thinking":{"type":"enabled"}}'
check "kimi k3 high"          "$(wire kimi kimi-k3.1-pro high)"          '{"reasoning_effort":"high"}'
check "kimi k2 high"          "$(wire kimi kimi-k2.6 high)"              '{"thinking":{"type":"enabled"}}'
check "zai glm-5.4 high"      "$(wire zai glm-5.4 high)"                 '{"reasoning_effort":"high","thinking":{"type":"enabled"}}'
check "zai_plan glm-5.2 high" "$(wire zai_plan glm-5.2 high)"            '{"reasoning_effort":"high","thinking":{"type":"enabled"}}'
check "zai glm-4.7 high"      "$(wire zai glm-4.7 high)"                 '{"thinking":{"type":"enabled"}}'
check "groq gpt-oss high"     "$(wire groq openai/gpt-oss-120b high)"   '{"reasoning_effort":"high"}'
check "groq qwen3.8 none"     "$(wire groq qwen/qwen3.8-27b none)"      '{"reasoning_effort":"none"}'
check "groq muse max -> xhigh" "$(wire groq meta-models/muse-spark-open max)" '{"reasoning_effort":"xhigh"}'
check "groq other qwen3 high (default kept)" "$(wire groq qwen/qwen3-32b high)" '{}'
check "groq other qwen3 none" "$(wire groq qwen/qwen3-32b none)"        '{"reasoning_effort":"none"}'
check "groq minimax (no effort field)" "$(wire groq minimaxai/minimax-m2.7 high)" '{}'
check "huggingface high"      "$(wire huggingface moonshotai/Kimi-K3 high)" '{"reasoning_effort":"high"}'
check "huggingface max -> xhigh" "$(wire huggingface m max)"            '{"reasoning_effort":"xhigh"}'
check "venice none -> reasoning off" "$(wire venice m none)"            '{"reasoning":{"enabled":false}}'
# No documented effort field
check "mammouth high"         "$(wire mammouth m high)"                  '{"reasoning":{"enabled":true}}'
check "cyberneurova high"     "$(wire cyberneurova m high)"              '{"reasoning":{"enabled":true}}'
check "liquid high"           "$(wire liquid m high)"                    '{"reasoning":{"enabled":true}}'

# ---- nearest supported level ---------------------------------------------------
check "anthropic none -> low"     "$(wire anthropic claude-opus-5-5 none)"    '{"output_config":{"effort":"low"}}'
check "anthropic minimal -> low"  "$(wire anthropic claude-opus-5-5 minimal)" '{"output_config":{"effort":"low"}}'
check "kimi k3 medium -> high"    "$(wire kimi kimi-k3 medium)"               '{"reasoning_effort":"high"}'
check "kimi k3 xhigh -> max"      "$(wire kimi kimi-k3 xhigh)"                '{"reasoning_effort":"max"}'
check "xai max -> xhigh"          "$(wire xai grok-4.7 max)"         '{"reasoning":{"effort":"xhigh","summary":"auto"}}'
check "xai minimal -> low"        "$(wire xai grok-4.7 minimal)"     '{"reasoning":{"effort":"low","summary":"auto"}}'
check "xai grok-4.3 none"         "$(wire xai grok-4.3 none)"        '{"reasoning":{"effort":"none","summary":"auto"}}'
check "xai grok-4.7 none -> low (400 otherwise)" "$(wire xai grok-4.7 none)" '{"reasoning":{"effort":"low","summary":"auto"}}'
check "xai grok-4.5 xhigh -> high" "$(wire xai grok-4.5 xhigh)"     '{"reasoning":{"effort":"high","summary":"auto"}}'

# ---- effort none --------------------------------------------------------------
check "openrouter none"           "$(wire openrouter m none)"         '{"reasoning":{"effort":"none"}}'
check "deepseek none (no thinking override)" "$(wire deepseek deepseek-flash none)" '{"reasoning_effort":"none"}'
check "kimi k2 none -> thinking off"         "$(wire kimi kimi-k2.6 none)"          '{"thinking":{"type":"disabled"}}'
check "zai glm-5.4 none -> lowest (forced thinking)" "$(wire zai glm-5.4 none)"     '{"reasoning_effort":"low","thinking":{"type":"enabled"}}'
check "zai glm-5.2 none"          "$(wire zai glm-5.2 none)"          '{"reasoning_effort":"none","thinking":{"type":"enabled"}}'
check "zai glm-4.7 none -> thinking off"     "$(wire zai glm-4.7 none)"             '{"thinking":{"type":"disabled"}}'

# ---- reasoning not requested by the caller: no effort sent ---------------------
check "deepseek reasoning off"    "$(wire deepseek deepseek-flash high false)" '{}'
check "openrouter reasoning off"  "$(wire openrouter m high false)"            '{"reasoning":{"enabled":false}}'
check "anthropic reasoning off"   "$(wire anthropic claude-opus-5-5 high false)" '{}'
check "mistral reasoning off"     "$(wire mistral mistral-large-4 high false)" '{}'

# ---- xai goes through the Responses protocol (request side) -------------------
PROVIDER=xai CHAT_MODEL=grok-4.7 REASONING_EFFORT=high
api_call '{"model":"grok-4.7","messages":[{"role":"user","content":"hi"}],"reasoning":{"enabled":true}}' "http://127.0.0.1:9" >/dev/null 2>&1
check "xai: Responses body (input, no messages)" "$(jq -c '[has("input"), has("messages"), .store]' "${OUT}/body.json")" '[true,false,false]'

# ---- validation and status ------------------------------------------------------
is_valid_effort banana ; check "invalid level refused" "$?" "1"
is_valid_effort xhigh ;  check "valid level accepted"  "$?" "0"
PROVIDER=groq CHAT_MODEL=m REASONING_EFFORT=high
check "status: not applied disclosed" "$(describe_effort | grep -c 'not applied')" "1"
PROVIDER=xai CHAT_MODEL=grok-4.7 REASONING_EFFORT=max
check "status: mapped level disclosed" "$(describe_effort | grep -c "sent as 'xhigh'")" "1"

# ---- /launch ------------------------------------------------------------------
BIN="${OUT}/bin" ; mkdir -p "$BIN" "${OUT}/home" "${OUT}/work"
for app in claude crush aider copilot openai; do
  printf '#!/usr/bin/env bash\nenv > "%s/env.%s"\npwd >> "%s/env.%s"\n' "$OUT" "$app" "$OUT" "$app" > "${BIN}/${app}"
  chmod +x "${BIN}/${app}"
done
OLD_PATH=$PATH OLD_HOME=$HOME
PATH="${BIN}:${PATH}" HOME="${OUT}/home"

PROVIDER=anthropic PROVIDER_API_URL="https://api.anthropic.com/v1/messages" CHAT_MODEL=claude-opus-5-5 REASONING_EFFORT=minimal
launch_ext_app claude "${OUT}/work" >/dev/null 2>&1
env_of() { grep -E "^$1=" "${OUT}/env.$2" | cut -d= -f2-; }
check "launch claude: base URL without /v1/messages" "$(env_of ANTHROPIC_BASE_URL claude)" "https://api.anthropic.com"
check "launch claude: API key in x-api-key"          "$(env_of ANTHROPIC_API_KEY claude)"  "dummy-key-123"
check "launch claude: no bearer token"               "$(env_of ANTHROPIC_AUTH_TOKEN claude)" ""
check "launch claude: effort follows /effort"        "$(env_of CLAUDE_CODE_EFFORT_LEVEL claude)" "low"
check "launch claude: runs in the given folder"      "$(tail -1 "${OUT}/env.claude")" "${OUT}/work"
check "launch: key does not leak into the session"   "${ANTHROPIC_API_KEY:-unset}" "unset"

PROVIDER=deepseek PROVIDER_API_URL="https://api.deepseek.com/chat/completions" CHAT_MODEL=deepseek-flash
launch_ext_app claude "${OUT}/work" >/dev/null 2>&1
check "launch claude deepseek: documented Anthropic endpoint" "$(env_of ANTHROPIC_BASE_URL claude)" "https://api.deepseek.com/anthropic"
check "launch claude deepseek: key as bearer token"  "$(env_of ANTHROPIC_AUTH_TOKEN claude)" "dummy-key-123"
check "launch claude deepseek: ANTHROPIC_API_KEY blanked" "$(grep -c "^ANTHROPIC_API_KEY=\$" "${OUT}/env.claude")" "1"
PROVIDER=venice PROVIDER_API_URL="https://api.venice.ai/api/v1/chat/completions"
launch_ext_app claude "${OUT}/work" >/dev/null 2>&1 ; check "launch claude: provider without Anthropic endpoint refused" "$?" "1"
CHAT_MODEL=claude-opus-5-5

PROVIDER=openrouter PROVIDER_API_URL="https://openrouter.ai/api/v1/chat/completions" REASONING_EFFORT=max
launch_ext_app aider "${OUT}/work" >/dev/null 2>&1
check "launch aider: OpenAI base URL"                "$(env_of AIDER_OPENAI_API_BASE aider)" "https://openrouter.ai/api/v1"
check "launch aider: openai/ model prefix"           "$(env_of AIDER_MODEL aider)" "openai/claude-opus-5-5"
launch_ext_app copilot "${OUT}/work" >/dev/null 2>&1
check "launch copilot: openai type for chat completions" "$(env_of COPILOT_PROVIDER_TYPE copilot)" "openai"
check "launch copilot: base URL"                     "$(env_of COPILOT_PROVIDER_BASE_URL copilot)" "https://openrouter.ai/api/v1"
launch_ext_app openai "${OUT}/work" >/dev/null 2>&1
check "launch openai: OPENAI_BASE_URL"               "$(env_of OPENAI_BASE_URL openai)" "https://openrouter.ai/api/v1"

# A config left world-readable by an earlier launch must be tightened too
mkdir -p "${OUT}/home/.config/crush" && printf '{}' > "${OUT}/home/.config/crush/crush.json"
chmod 644 "${OUT}/home/.config/crush/crush.json"
launch_ext_app crush "${OUT}/work" >/dev/null 2>&1
check "launch crush: config is owner-only"          "$(stat -c %a "${OUT}/home/.config/crush/crush.json" 2>/dev/null)" "600"
check "launch crush: base URL"                       "$(jq -r '.providers.openrouter.base_url' "${OUT}/home/.config/crush/crush.json")" "https://openrouter.ai/api/v1"
check "launch crush: completions type and model"     "$(jq -c '.providers.openrouter | [.type, .models[0].id]' "${OUT}/home/.config/crush/crush.json")" '["completions","claude-opus-5-5"]'
check "launch crush: key not written to disk"        "$(grep -c dummy-key-123 "${OUT}/home/.config/crush/crush.json")" "0"
check "launch crush: key passed by environment"      "$(env_of AIDE_CRUSH_API_KEY crush)" "dummy-key-123"
PROVIDER=anthropic PROVIDER_API_URL="https://api.anthropic.com/v1/messages"
launch_ext_app crush "${OUT}/work" >/dev/null 2>&1
check "launch crush: messages type keeps /v1"        "$(jq -c '.providers.anthropic | [.type, .base_url]' "${OUT}/home/.config/crush/crush.json")" '["messages","https://api.anthropic.com/v1"]'
PROVIDER=openrouter PROVIDER_API_URL="https://openrouter.ai/api/v1/chat/completions"
DEBUG=true
check "launch crush: debug output redacts the key"   "$(launch_ext_app crush "${OUT}/work" 2>/dev/null | grep -c dummy-key-123)" "0"
DEBUG=false

launch_ext_app nosuchapp "${OUT}/work" >/dev/null 2>&1 ; check "launch: unsupported app refused" "$?" "1"
rm -f "${BIN}/aider"
launch_ext_app aider "${OUT}/work" >/dev/null 2>&1 ;     check "launch: missing app returns, session alive" "$?" "1"
launch_ext_app claude "${OUT}/nope" >/dev/null 2>&1 ;    check "launch: missing folder refused" "$?" "1"
PATH=$OLD_PATH HOME=$OLD_HOME

printf '\nPASS=%d FAIL=%d\n' "$pass" "$fail"
(( fail == 0 ))
