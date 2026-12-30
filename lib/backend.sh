#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034,SC2089
# ==============================================================================
# lib/backend.sh — Shared backend functions
# ==============================================================================
# Provides source-only shared functions
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.1.3
#
# Contract: LIB_DEPS
#
# Dependencies: core.sh
# Loading: source only; no output or caller shell-option changes on success.
# ==============================================================================

# Idempotent re-sourcing guard
[[ -n "${BACKEND_SH_LOADED:-}" ]] && return 0

# Execution guard: this file is sourced, never executed
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    printf 'backend.sh: library must be SOURCED, not executed (source %s)\n' "${BASH_SOURCE[0]}" >&2
    exit 1
fi

BACKEND_SH_LOADED=1

# -----------------------------------------------------------------------------
# Reasoning Handling Layer
# -----------------------------------------------------------------------------

is_valid_effort() {
  local level
  for level in "${REASONING_EFFORT_LEVELS[@]}"; do
    [[ $1 == "$level" ]] && return 0
  done
  return 1
}

# Nearest level among the supported ones (a tie goes to the higher level)
# Usage: nearest_effort <level> <supported level>... (supported levels lowest first)
nearest_effort() {
  local wanted="$1" ; shift
  local i level want_idx=-1 idx dist best="" best_dist=99
  for i in "${!REASONING_EFFORT_LEVELS[@]}"; do
    [[ ${REASONING_EFFORT_LEVELS[$i]} == "$wanted" ]] && want_idx=$i
  done
  [[ $want_idx -lt 0 ]] && return 1
  for level in "$@"; do
    idx=-1
    for i in "${!REASONING_EFFORT_LEVELS[@]}"; do
      [[ ${REASONING_EFFORT_LEVELS[$i]} == "$level" ]] && idx=$i
    done
    [[ $idx -lt 0 ]] && continue
    dist=$(( idx > want_idx ? idx - want_idx : want_idx - idx ))
    if [[ $dist -le $best_dist ]]; then
      best="$level"
      best_dist=$dist
    fi
  done
  [[ -z $best ]] && return 1
  printf '%s' "$best"
}

# Effort value the active provider receives for REASONING_EFFORT, from each
# provider's API documentation (checked 2026-12-06). Prints nothing and returns 1
# when the provider or model exposes no documented effort control.
# Usage: get_wire_effort [model]
get_wire_effort() {
  local model="${1:-$CHAT_MODEL}"

  is_valid_effort "$REASONING_EFFORT" || return 1

  # Local backends: Ollama reads per-model values from /api/show and llama.cpp
  # only takes a server flag; models.json does not declare reasoning support yet
  [[ $BACKEND != "external" ]] && return 1

  case $PROVIDER in
    # reasoning.effort or reasoning_effort, all seven levels documented
    # (DeepSeek maps minimal, medium and xhigh itself)
    openai|openrouter|openrouter_free|vercel|vercel_free|venice|deepseek)
      printf '%s' "$REASONING_EFFORT"
    ;;
    # output_config.effort: low, medium, high, xhigh, max
    anthropic) nearest_effort "$REASONING_EFFORT" low medium high xhigh max ;;
    # reasoning.effort: 'none' on grok-4.3 only (400 elsewhere), 'high' from
    # grok-4.5, 'xhigh' from grok-4.6 (grok-4.5 treats it as high)
    xai)
      case $model in
        grok-4.3*) nearest_effort "$REASONING_EFFORT" none low medium ;;
        grok-4.5*) nearest_effort "$REASONING_EFFORT" low medium high ;;
        *) nearest_effort "$REASONING_EFFORT" low medium high xhigh ;;
      esac
    ;;
    # reasoning_effort per model; values outside a model's set are rejected with a 400
    groq)
      case $model in
        openai/gpt-oss-20b|openai/gpt-oss-120b) nearest_effort "$REASONING_EFFORT" low medium high ;;
        qwen/qwen3.8-27b) nearest_effort "$REASONING_EFFORT" none low medium high ;;
        meta-models/muse-spark-open) nearest_effort "$REASONING_EFFORT" low medium high xhigh ;;
        # Other qwen3 models: 'none' or their default only
        qwen/qwen3*)
          [[ $REASONING_EFFORT != "none" ]] && return 1
          printf '%s' "none"
        ;;
        *) return 1 ;;
      esac
    ;;
    # reasoning_effort: none, minimal, low, medium, high, xhigh (provider and model dependent)
    huggingface) nearest_effort "$REASONING_EFFORT" none minimal low medium high xhigh ;;
    # reasoning_effort on the K3 family only: low, high, max
    kimi)
      case $model in
        kimi-k3*) nearest_effort "$REASONING_EFFORT" low high max ;;
        *) return 1 ;;
      esac
    ;;
    # reasoning_effort: GLM-5.3 and 5.4 take low, high, max; GLM-5.2 all levels
    zai|zai_plan)
      case $model in
        [gG][lL][mM]-5.[34]*) nearest_effort "$REASONING_EFFORT" low high max ;;
        [gG][lL][mM]-5.2*) printf '%s' "$REASONING_EFFORT" ;;
        *) return 1 ;;
      esac
    ;;
    # reasoning_effort per model (docs read 2026-12-17): Large 4 takes low, medium,
    # high (default high, cannot be disabled); Small 4 and Medium 3.5 take none or
    # high; GLM-5.3 served by Mistral takes low, high, max. Other models: no field
    mistral)
      case $model in
        mistral-large-4*|mistral-large-latest) nearest_effort "$REASONING_EFFORT" low medium high ;;
        mistral-small-2603|mistral-small-latest|mistral-medium-3-5|mistral-medium-latest)
          nearest_effort "$REASONING_EFFORT" none high
        ;;
        zai-glm-5-3*) nearest_effort "$REASONING_EFFORT" low high max ;;
        *) return 1 ;;
      esac
    ;;
    # No documented effort field (cyberneurova, mammouth, liquid: docs read 2026-12-06)
    *) return 1 ;;
  esac
}

# Human-readable effort status: the level, and what the active provider receives
describe_effort() {
  local wire target="$PROVIDER"
  [[ $BACKEND != "external" ]] && target="$BACKEND"
  if [[ $REASONING_EFFORT == "none" ]]; then
    printf '%s' "${CLR_B_RED}OFF${ANSI_RESET}"
  else
    printf '%s' "${CLR_B_YELLOW}$(to_upper "$REASONING_EFFORT")${ANSI_RESET}"
  fi
  if ! wire=$(get_wire_effort); then
    printf '%s' " ${CLR_B_BLACK}(not applied: no documented effort control for ${target}${CHAT_MODEL:+ / $CHAT_MODEL}, the model uses its default)${ANSI_RESET}"
  elif [[ $wire != "$REASONING_EFFORT" ]]; then
    printf '%s' " ${CLR_B_BLACK}(sent as '${wire}', nearest level supported by ${PROVIDER} / ${CHAT_MODEL})${ANSI_RESET}"
  fi
}

# Translates the canonical 'reasoning: {enabled}' of a Chat Completions payload
# into the active provider's own reasoning fields (effort included)
apply_reasoning_effort() {
  local payload="$1"
  local fields enabled model effort thinking=""

  # Local backends keep the payload as built (see get_wire_effort)
  [[ $BACKEND != "external" ]] && { printf '%s' "$payload" ; return 0 ; }

  IFS=$'\t' read -r enabled model <<< "$(jq -r '"\(.reasoning.enabled // false)\t\(.model)"' <<< "$payload" 2>/dev/null)"
  effort=$(get_wire_effort "$model")

  case $PROVIDER in
    # 'thinking' toggle, plus reasoning_effort where documented
    deepseek|kimi|zai|zai_plan)
      if [[ $enabled == true ]]; then
        thinking="enabled"
        # Effort 'none' turns thinking off where no effort field carries it
        # (GLM-5.3/5.4 cannot disable thinking: they get their lowest effort instead)
        [[ $REASONING_EFFORT == "none" && -z $effort ]] && thinking="disabled"
        # Kimi K3: thinking is always on and the 'thinking' parameter must not be sent
        [[ $PROVIDER == "kimi" && $model == kimi-k3* ]] && thinking=""
        # DeepSeek: effort 'none' already disables thinking
        [[ $PROVIDER == "deepseek" && $REASONING_EFFORT == "none" ]] && thinking=""
      else
        effort=""
      fi
      # shellcheck disable=SC2016  # jq variables, not shell ones
      fields='del(.reasoning)
        | if $thinking != "" then .thinking = {type: $thinking} else . end
        | if $effort != "" then .reasoning_effort = $effort else . end'
    ;;
    # Groq, Hugging Face: top-level reasoning_effort only (neither documents a
    # 'reasoning' object on chat completions, their own cases drop it)
    groq|huggingface)
      [[ $enabled == true && -n $effort ]] || { printf '%s' "$payload" ; return 0 ; }
      # shellcheck disable=SC2016  # jq variables, not shell ones
      fields='del(.reasoning) | .reasoning_effort = $effort'
    ;;
    # Mistral: strict validation rejects unknown fields ("Extra inputs are not
    # permitted"), so 'reasoning' never reaches the wire; reasoning_effort only
    mistral)
      [[ $enabled == true && -n $effort ]] || effort=""
      # shellcheck disable=SC2016  # jq variables, not shell ones
      fields='del(.reasoning) | if $effort != "" then .reasoning_effort = $effort else . end'
    ;;
    # Venice: 'reasoning.enabled: false' is the documented way to turn reasoning
    # off ('effort: none' is left to the upstream model)
    venice)
      [[ $enabled == true && -n $effort ]] || { printf '%s' "$payload" ; return 0 ; }
      # shellcheck disable=SC2016  # jq variables, not shell ones
      fields='if $effort == "none" then .reasoning = {enabled: false} else .reasoning = {effort: $effort} end'
    ;;
    # OpenRouter, Vercel AI Gateway: reasoning.effort (enables reasoning by itself)
    *)
      [[ $enabled == true && -n $effort ]] || { printf '%s' "$payload" ; return 0 ; }
      # shellcheck disable=SC2016  # jq variables, not shell ones
      fields='.reasoning = {effort: $effort}'
    ;;
  esac

  jq -rc --arg effort "$effort" --arg thinking "$thinking" "$fields" <<< "$payload" 2>/dev/null
}

# -----------------------------------------------------------------------------
# Prompt Cache Layer
# -----------------------------------------------------------------------------

# Random, one per launch: brings the requests of a session back to the server
# that holds their cache. Says nothing about the user or the machine.
PROMPT_CACHE_KEY="${RANDOM}${RANDOM}${RANDOM}${RANDOM}"

# Asks the active provider to cache the start of the conversation, the way its API
# documentation says (checked 2026-12-30). Most providers cache by themselves: they
# only get the session key, when they take one. Claude, GPT-5.6 and later, and some
# Qwen models read their cache back from markers. The marked places never change
# from one turn to the next, unlike the last human message, which goes out with the
# time and the action ledger but is kept bare in the history:
#   system: the end of the system prompt
#   user:   the human message before the current one. Claude searches 20 blocks back
#           at most: without it, a turn with many tools hides the older entries
#   reply:  the last answer before the current human message
apply_prompt_cache() {
  local payload="$1"
  local model count marks="" fields="."

  # Local backends manage their own cache
  [[ $BACKEND != "external" ]] && { printf '%s' "$payload" ; return 0 ; }

  # A single message (read_image, read_video) never comes back: nothing to cache
  IFS=$'\t' read -r count model <<< "$(jq -r '"\(.messages | length)\t\(.model)"' <<< "$payload" 2>/dev/null)"
  (( count > 1 )) || { printf '%s' "$payload" ; return 0 ; }

  # shellcheck disable=SC2016  # jq variables, not shell ones
  case $PROVIDER in
    # Nothing is cached without 'cache_control'. At the top level, it follows the
    # last message; api_call_type_messages also puts it on the system prompt
    anthropic)
      marks="user reply"
      fields='.cache_control = {type: "ephemeral"}'
    ;;
    # GPT-5.6 and later: markers, sent as 'prompt_cache_breakpoint' by
    # api_call_type_responses. Older models refuse them and take a key
    openai)
      case $model in
        gpt-[34]*|gpt-5|gpt-5-*|gpt-5.[0-5]|gpt-5.[0-5]-*|o[0-9]*) fields='.prompt_cache_key = $key' ;;
        *) marks="system user" ;;
      esac
    ;;
    # 'cache_control' is translated for OpenAI models. Gemini is left to its free
    # automatic cache: marked, it would bill the writes
    openrouter|openrouter_free)
      fields='.session_id = $key'
      case $model in
        anthropic/*|"~anthropic/"*)
          marks="system user reply"
          fields+=' | .cache_control = {type: "ephemeral"}'
        ;;
        openai/*|qwen/*) marks="system user" ;;
      esac
    ;;
    # The gateway places the markers of each model itself
    vercel|vercel_free) fields='.session_id = $key | .providerOptions.gateway.caching = "auto"' ;;
    # Venice marks the system prompt and the last reply (or the newest tool result)
    venice)
      fields='.prompt_cache_key = $key'
      [[ $model == claude-* ]] && marks="user"
    ;;
    kimi|mistral|xai) fields='.prompt_cache_key = $key' ;;
    # Automatic, nothing to send: deepseek, groq, zai, zai_plan.
    # No cache option in their docs: cyberneurova, huggingface, liquid, mammouth.
    # Not checked, disabled: infomaniak, proton
    *) printf '%s' "$payload" ; return 0 ;;
  esac

  jq -rc --arg key "$PROMPT_CACHE_KEY" --arg marks "$marks" '
    def mark:
      (if type == "string" then [{type: "text", text: .}] else . end)
      | ([to_entries[] | select(.value.type == "text" and (.value.text // "") != "") | .key] | last) as $i
      | if $i == null then . else .[$i].cache_control = {type: "ephemeral"} end;
    [.messages | to_entries[] | select((.value.content // "" | length) > 0) | {key, role: .value.role}] as $all
    | ([$all[] | select(.role == "user") | .key]) as $users
    | {
        system: ([$all[] | select(.role == "system") | .key] | last),
        user: $users[-2:-1][0],
        reply: ([$all[] | select(.role == "assistant" and .key < $users[-1]) | .key] | last)
      } as $places
    | reduce ($marks | split(" ")[] | $places[.] | values) as $i (.; .messages[$i].content |= mark)
    | '"$fields" <<< "$payload" 2>/dev/null
}

# -----------------------------------------------------------------------------
# API Transport Layer
# -----------------------------------------------------------------------------

api_call_type_completions() {
  local payload="$1"
  local url="$2"
  local -a curl_opts ; curl_opts=("-sSL")
  local current_model

  # Route through Tor: master switch AND the active provider's own field
  [[ $USE_TOR == true && $PROVIDER_API_TOR == true ]] && curl_opts+=("-x" "$TOR_PROXY")

  # Override URL when necessary
  [[ -z $url ]] && url="$PROVIDER_API_URL"

  # Get current model
  current_model=$(jq -rc .model <<< "$payload" 2>/dev/null)

  # Remove 'reasoning_content' from history messages in payload (causes issues)
  if [[ $PROVIDER == "groq" || $current_model == *grok* || $current_model == *openai* ]]; then
    payload=$(jq -rc '
      .messages |= map(
        if .role == "assistant"
        then del(.reasoning_content)
        else .
        end
      )
    ' <<< "$payload" 2>/dev/null)
    [[ $DEBUG == true ]] && log_brain "${CLR_B_CYAN}[REASONING]${ANSI_RESET} Reasoning content removed explicitly for this model."
  fi

  # Translate 'reasoning' into the provider's own fields, effort included
  payload=$(apply_reasoning_effort "$payload")
  [[ $DEBUG == true ]] && log_brain "${CLR_B_CYAN}[REASONING]${ANSI_RESET} Wire reasoning fields: $(jq -rc '{reasoning, reasoning_effort, thinking} | with_entries(select(.value != null))' <<< "$payload" 2>/dev/null)"

  # Provider selector
  case $PROVIDER in
    # Vercel
    vercel)
      # Apply ZDR policy when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        [[ $DEBUG == true ]] && log_debug "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention payload injection enforced for Vercel AI Gateway."
        payload=$(jq -rc '.providerOptions.gateway.zeroDataRetention = true' <<< "$payload" 2>/dev/null)
      fi

      # Disallow prompt training by default
      payload=$(jq -rc '.providerOptions.gateway.disallowPromptTraining = true' <<< "$payload" 2>/dev/null)

      # Send custom payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -H "http-referer: ${ATTRIBUTION_REFERER}" \
            -H "x-title: ${ATTRIBUTION_TITLE}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # Vercel Free (free-tier -- rate-limited unfortunately)
    vercel_free)
      # Apply ZDR policy when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        [[ $DEBUG == true ]] && log_debug "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention payload injection enforced for Vercel AI Gateway."
        payload=$(jq -rc '.providerOptions.gateway.zeroDataRetention = true' <<< "$payload" 2>/dev/null)
      fi

      # Disallow prompt training by default
      payload=$(jq -rc '.providerOptions.gateway.disallowPromptTraining = true' <<< "$payload" 2>/dev/null)

      # Vercel rate-limiter handling code
      local response attempt=1 max_attempts=5 max_wait=120
      while (( attempt <= max_attempts )); do
        # Send custom payload and capture the output
        response=$(curl_wrapper "${curl_opts[@]}" "${url}" \
          -H "Content-Type: application/json" \
          -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
          -d @- <<< "$payload" 2>/dev/null)

        # Parse potential errors from the response
        local error_type error_msg wait_time
        error_type=$(jq -r '.error.type // empty' <<<"$response" 2>/dev/null)
        error_msg=$(jq -r '.error.message // empty' <<<"$response" 2>/dev/null)
        wait_time=""

        # Check if we triggered a rate limit (TPM/RPM/TPD exceeded) and
        # extract seconds (s) from the wait message
        if [[ $error_type == "rate_limit_exceeded" && \
              $error_msg =~ Retry[[:space:]]after[[:space:]]([0-9]+([.][0-9]+)?)s ]]; then

          # Convert duration to total seconds and add 1s security padding
          wait_time=$(( ${BASH_REMATCH[1]%.*} + 1 ))

          # Waiting time too long: Leaving the loop
          if (( wait_time > max_wait )); then
            jq -rc . <<<"$response"
            return 0
          fi

          echo -n " - " >&2 ; log_warn "${CLR_B_YELLOW}[RATE LIMIT]${ANSI_RESET} Vercel (free): ${wait_time}s (attempt ${attempt}/${max_attempts})"
          sleep "$wait_time"
          ((attempt++))
          continue
        fi

        # Success or non-rate-limit error, return output and exit loop
        jq -rc . <<<"$response"
        return 0
      done

      # If all retries failed, return last response
      jq -rc . <<<"$response"
    ;;

    # Infomaniak
    infomaniak)
      # Show ZDR policy warning when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not implemented for Infomaniak." ; log
      fi

      # Get user product id
      if [[ -z $IFM_PID_CACHE ]]; then
        local prod_id ; prod_id=$(get_infomaniak_product_id)

        # Store gathered product id in memory
        IFM_PID_CACHE="$prod_id"
      fi

      # Check product id
      [[ -z $IFM_PID_CACHE || $IFM_PID_CACHE == "null" ]] && error "Returned Infomaniak product ID is invalid or empty."

      # Rewrite URL with gathered product id
      url="${url//product_id/$IFM_PID_CACHE}"

      # Send generic payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -d @- <<< "$payload" | jq -rc .
    ;;

    # Mistral AI
    mistral)
      # Show ZDR policy warning when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not applied: https://docs.mistral.ai/admin/monitor-comply/zero-data-retention" ; log
      fi

      # Send custom payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -d @- <<< "$payload" | jq -rc .
    ;;

    # Proton Lumo
    # FIXME: Improve automatic Tor exit IP address rotation when possible
    proton)
      # Show ZDR policy warning when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not necessary for Proton." ; log
      fi

      # Disable reasoning / reasoning_effort (not supported)
      payload=$(jq -rc 'del(.reasoning, .reasoning_effort)' <<< "$payload" 2>/dev/null)
      [[ $DEBUG == true ]] && log_brain "${CLR_B_CYAN}[REASONING]${ANSI_RESET} Reasoning parameter removed explicitely for Proton Lumo."

      # Add client type to the payload
      payload=$(jq -rc '.lumo.client_type = "frontend"' <<< "$payload" 2>/dev/null)

      # Enable their external tools
      #
      # FIXME: Might be probably better to recreate the same tools on our own...
      #
      # Available tools: weather, stock, cryptocurrency, proton_info,
      #                  web_extract, web_search
      #
      # Available tools (streaming): generate_image, describe_image, edit_image
      #
      # Enabled tools: see 'config/tools-lumo.json'
      local proton_tools   ; proton_tools=$(<"$LUMO_TOOLS")
      local pipeline_tools ; pipeline_tools=$(<"$BASE_TOOLS")
      local combined_tools ; combined_tools=$(jq -rc -n \
        --argjson proton "$proton_tools" \
        --argjson pipeline "$pipeline_tools" \
        '[$proton, $pipeline] | flatten' 2>/dev/null)

      # Combine all the tools in the received payload
      payload=$(jq -rc --argjson tools "$combined_tools" '.tools = $tools' <<< "$payload" 2>/dev/null)

      # Enable automatic tools selection
      payload=$(jq -rc '.tool_choice = "auto"' <<< "$payload" 2>/dev/null)

      # Lumo transport-failure handling (ENHANCE_YOUR_CALM) -- same bounded retry
      # pattern as the Groq rate-limiter loop. Unlike Groq the block is seen at
      # TRANSPORT level (curl rc 92 HTTP/2 reset, rc 52 empty reply, HTTP 000):
      # no JSON body, no server-provided wait time -> local exponential backoff.
      local response curl_rc attempt=1 max_attempts=10 wait_time=5
      while (( attempt <= max_attempts )); do
        # Send payload (stderr discarded: curl prints the reset there)
        response=$(curl_wrapper "${curl_opts[@]}" "${url}" \
          -H "Content-Type: application/json" \
          -H "Accept: application/json" \
          -H "x-pm-appversion: web-lumo@5.0.0" \
          -d @- <<< "$payload" 2>/dev/null)
        curl_rc=$?

        # Transport-level failure: HTTP/2 stream reset (92) or empty reply (52)
        if (( curl_rc == 92 || curl_rc == 52 )); then
          if (( attempt == ( max_attempts / 2 ) )); then
            echo -n " - " >&2 ; log_warn "${CLR_B_YELLOW}[TRANSPORT]${ANSI_RESET} Lumo: ENHANCE_YOUR_CALM, (attempt ${attempt}/${max_attempts}) -- Changing Tor exit IP address..."
            get_new_exit_ip
            sleep "$wait_time"
            wait_time=$(( wait_time / 2 ))
            ((attempt++))
            continue
          fi
          if (( attempt < max_attempts )); then
            echo -n " - " >&2 ; log_warn "${CLR_B_YELLOW}[TRANSPORT]${ANSI_RESET} Lumo: ENHANCE_YOUR_CALM, retry in ${wait_time}s (attempt ${attempt}/${max_attempts})"
            sleep "$wait_time"
            wait_time=$(( wait_time * 2 ))
            ((attempt++))
            continue
          fi
          # Last attempt failed: return an OpenAI-shaped error object, never empty
          jq -nc --arg msg "Lumo: ENHANCE_YOUR_CALM after ${max_attempts} attempts (HTTP/2 reset, likely Tor exit reputation)" \
            '{error:{message:$msg,type:"transport_error",code:"enhance_your_calm"}}'
          return 0
        fi

        # Empty response (other curl failure, e.g. timeout) -- same contract
        if [[ -z $response ]]; then
          jq -nc --arg msg "Lumo: transport failure (curl rc ${curl_rc})" \
            '{error:{message:$msg,type:"transport_error",code:"transport_failed"}}'
          return 0
        fi

        # Success or non-transport error: pass body through and exit loop
        jq -rc . <<<"$response"
        return 0
      done
    ;;

    # Hugging Face
    huggingface)
      # Show ZDR policy warning when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not supported for Hugging Face." ; log
      fi

      # Disable reasoning for OpenAI (causes issues)
      payload=$(jq -rc 'del(.reasoning)' <<< "$payload" 2>/dev/null)
      [[ $DEBUG == true ]] && log_brain "${CLR_B_CYAN}[REASONING]${ANSI_RESET} Reasoning parameter removed explicitly for Hugging Face."

      # Apply fastest provider selector on the current model
      payload=$(jq -rc '.model = "'"$current_model"':fastest"' <<< "$payload" 2>/dev/null)

      # Send custom payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # Venice AI
    venice)
      # Show ZDR policy warning when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not applied, you need to go in your settings -> General -> 'Disable Telemetry Collection' -> On." ; log
      fi

      # Remove Venice AI System Prompt by default
      payload=$(jq -rc '.venice_parameters.include_venice_system_prompt = false' <<< "$payload" 2>/dev/null)

      # Force E2EE calls by default (not enabled yet -- need to be sure it won't block everything)
      # payload=$(jq -rc '.venice_parameters.enable_e2ee = true' <<< "$payload" 2>/dev/null)

      # Force parallel tool calls by default
      payload=$(jq -rc '.parallel_tool_calls = true' <<< "$payload" 2>/dev/null)

      # Send custom payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # CyberNeurova (same as generic but rate-limited)
    cyberneurova)
      # Show ZDR policy warning when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not supported on this provider." ; log
      fi

      # Add minor delay to avoid triggering the rate limiter
      # sleep 1

      # Send generic payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # Liquid AI (same as generic but plain curl, never curl_wrapper: any custom
    # user-agent, curl-impersonate's included, is rejected by the API)
    liquid)
      # Fix invalid 'uniqueItems' property from tools schema
      payload=$(jq -rc 'if has("tools") then .tools |= walk(if type == "object" then del(.uniqueItems) else . end) else . end' <<< "$payload" 2>/dev/null)

      # Send custom payload
      curl "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # Groq (free-tier / paid -- rate-limited unfortunately)
    groq)
      # Warn that ZDR policy is not implemented yet for Groq
      if [[ $ZDR_ENFORCED == true ]]; then
        log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not implemented yet for Groq."
      fi

      # Disable reasoning for Groq (causes issues)
      payload=$(jq -rc 'del(.reasoning)' <<< "$payload")
      [[ $DEBUG == true ]] && log_brain "${CLR_B_CYAN}[REASONING]${ANSI_RESET} Reasoning parameter removed explicitly for Groq."

      # Groq rate-limiter handling code
      local response attempt=1 max_attempts=3 max_wait=120
      while (( attempt <= max_attempts )); do
        # Send custom payload and capture the output
        response=$(curl_wrapper "${curl_opts[@]}" "${url}" \
          -H "Content-Type: application/json" \
          -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
          -d @- <<< "$payload" 2>/dev/null)

        # Parse potential errors from the response
        local error_code error_msg wait_time
        error_code=$(jq -r '.error.code // empty' <<<"$response" 2>/dev/null)
        error_msg=$(jq -r '.error.message // empty' <<<"$response" 2>/dev/null)
        wait_time=""

        # Check if we triggered a rate limit (TPM/RPM/TPD exceeded) and
        # extract seconds (s) from the wait message
        if [[ $error_code == "rate_limit_exceeded" && \
              $error_msg =~ try[[:space:]]again[[:space:]]in[[:space:]]([0-9]+([.][0-9]+)?)s ]]; then

          # Convert duration to total seconds and add 1s security padding
          wait_time=$(( ${BASH_REMATCH[1]%.*} + 1 ))

          # Waiting time too long: Leaving the loop
          if (( wait_time > max_wait )); then
            jq -rc . <<<"$response"
            return 0
          fi

          echo -n " - " >&2 ; log_warn "${CLR_B_YELLOW}[RATE LIMIT]${ANSI_RESET} Groq: ${wait_time}s (attempt ${attempt}/${max_attempts})"
          sleep "$wait_time"
          ((attempt++))
          continue
        fi

        # Success or non-rate-limit error, return output and exit loop
        jq -rc . <<<"$response"
        return 0
      done

      # If all retries failed, return last response
      jq -rc . <<<"$response"
    ;;

    # DeepSeek AI / Moonshot AI (Kimi) / Z.AI
    deepseek|kimi|zai*)
      # Warn that ZDR policy does not exist on DeepSeek
      if [[ $ZDR_ENFORCED == true ]]; then
        log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not supported on this provider."
      fi

      # 'reasoning' already converted to 'thinking' / 'reasoning_effort' by apply_reasoning_effort

      # Send custom payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # OpenRouter
    openrouter)
      # Apply ZDR policy when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        [[ $DEBUG == true ]] && log_debug "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention payload injection enforced for OpenRouter."
        payload=$(jq -rc '.provider.zdr = true' <<< "$payload" 2>/dev/null)
      fi

      # Force OpenRouter to route the request to the right provider / model for given parameters
      payload=$(jq -rc '.provider.require_parameters = true' <<< "$payload" 2>/dev/null)

      # Disallow prompt training by default
      payload=$(jq -rc '.provider.data_collection = "deny"' <<< "$payload" 2>/dev/null)

      # Send custom payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -H "HTTP-Referer: ${ATTRIBUTION_REFERER}" \
            -H "X-OpenRouter-Title: ${ATTRIBUTION_TITLE}" \
            -H "X-OpenRouter-Categories: ${ATTRIBUTION_CATEGORIES}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # OpenRouter Free
    openrouter_free)
      # Apply ZDR policy when enabled
      if [[ $ZDR_ENFORCED == true ]]; then
        [[ $DEBUG == true ]] && log_debug "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention payload injection enforced for OpenRouter."
        payload=$(jq -rc '.provider.zdr = true' <<< "$payload" 2>/dev/null)
      fi

      # Force OpenRouter to route the request to the right provider / model for given parameters
      payload=$(jq -rc '.provider.require_parameters = true' <<< "$payload" 2>/dev/null)

      # Disallow prompt training by default (except for analyzing images in free mode)
      # Required because there is no providers on OpenRouter that accepts to process image
      # without keeping data for training purposes for free.
      # Let's see if an acceptable trade-off for the 'openrouter_free' provider...
      # Note: check the messages only — tool schemas may mention "image_url"
      # without any actual image being sent
      if ! jq -e '[.messages[]? | .content[]? | objects | select(.type? == "image_url")] | length > 0' <<< "$payload" >/dev/null 2>&1; then
        payload=$(jq -rc '.provider.data_collection = "deny"' <<< "$payload" 2>/dev/null)
      else
        log_warn "🔒 ${CLR_B_CYAN}[DPT]${ANSI_RESET} Disallow Prompt Training policy disabled temporary during image processing." ; log
      fi

      # Send custom payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -H "HTTP-Referer: ${ATTRIBUTION_REFERER}" \
            -H "X-OpenRouter-Title: ${ATTRIBUTION_TITLE}" \
            -H "X-OpenRouter-Categories: ${ATTRIBUTION_CATEGORIES}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # Any other supported providers
    *)
      # Send generic payload
      curl_wrapper "${curl_opts[@]}" "${url}" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
            -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;
  esac
}

api_call_type_responses() {
  local payload="$1"
  local url="$2"
  local -a curl_opts ; curl_opts=("-sSL")

  # Route through Tor: master switch AND the active provider's own field
  [[ $USE_TOR == true && $PROVIDER_API_TOR == true ]] && curl_opts+=("-x" "$TOR_PROXY")

  # Override URL when necessary (providers.json already points to /v1/responses for openai)
  [[ -z $url ]] && url="$PROVIDER_API_URL"

  # Reshape Chat Completions payload into Responses shape
  # 1. messages -> input, converting content blocks to Responses types
  #    (text -> input_text, or output_text in an assistant turn; image_url -> input_image;
  #    video_url, unsupported by /v1/responses -> a text note)
  payload=$(jq -rc '
    def to_responses_content($role):
      if type == "string" then .
      else map(
        if .type == "image_url" then { type: "input_image", image_url: .image_url.url }
        elif .type == "video_url" then { type: "input_text", text: "[video omitted: not supported by this provider]" }
        elif .type == "text" then
          { type: (if $role == "assistant" then "output_text" else "input_text" end), text: .text }
          + (if .cache_control then { prompt_cache_breakpoint: { mode: "explicit" } } else {} end)
        else . end
      ) end;
    def chat_to_responses_items:
      del(.reasoning_content)
      | if .role == "tool" then
          [{ type: "function_call_output", call_id: .tool_call_id, output: (.content | tostring) }]
        elif .role == "assistant" and ((.tool_calls // []) | length) > 0 then
          ([ if (.content != null and .content != "") then { role: "assistant", content: (.content | to_responses_content("assistant")) } else empty end ]
           + [ .tool_calls[] | { type: "function_call", call_id: .id, name: .function.name, arguments: .function.arguments } ])
        else
          [ if has("content") then ((.role // "user") as $r | .content = (.content | to_responses_content($r))) else . end ]
        end;
    { input: ([ .messages[]? | chat_to_responses_items ] | add // []) } + del(.messages)
  ' <<< "$payload" 2>/dev/null)

  # 2. tools: external tag -> internal tag
  if [[ $(jq -rc '(.tools // [] | length)' <<< "$payload" 2>/dev/null) -gt 0 ]]; then
    payload=$(jq -rc '.tools = [.tools[] | {type: "function", name: .function.name, description: .function.description, parameters: .function.parameters}]' <<< "$payload" 2>/dev/null)
  else
    payload=$(jq -rc 'del(.tools)' <<< "$payload" 2>/dev/null)
  fi

  # 3. reasoning.enabled -> reasoning.effort
  local reasoning_enabled ; reasoning_enabled=$(jq -rc '.reasoning.enabled // false' <<< "$payload" 2>/dev/null)
  # (xAI: per-model levels, see get_wire_effort; 'summary' is accepted for compatibility)
  local wire_effort ; wire_effort=$(get_wire_effort "$(jq -rc .model <<< "$payload" 2>/dev/null)")
  if [[ $reasoning_enabled == true && -n $wire_effort ]]; then
    payload=$(jq -rc --arg effort "$wire_effort" '.reasoning = {effort: $effort, summary: "auto"}' <<< "$payload" 2>/dev/null)
  else
    payload=$(jq -rc 'del(.reasoning)' <<< "$payload" 2>/dev/null)
  fi

  # 4. ZDR / stateless replay
  # ⚠️ DECISION (2026-09-11, incident "2 erreurs d'un coup") : the previous_response_id
  # chaining is ABANDONED. The context sent in 'input' is self-sufficient from now on
  # (the assistant turn is replayed as 'function_call' items by chat_to_responses_items,
  # the tool results as 'function_call_output'), which:
  #   (a) kills the orphan error "No tool call found for function call output with
  #       call_id ..." — prev_response_id was reset at every turn while the history,
  #       itself, survives on disk (repro: data/jq-orphan-check.sh);
  #   (b) kills the duplicate-history risk (server state + disk state both injected);
  #   (c) makes ZDR (store:false) a non-issue instead of a dead end.
  # if [[ $ZDR_ENFORCED == true ]]; then
  #   [[ $DEBUG == true ]] && log_debug "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention enforced for OpenAI Responses (store: false)."
  #   payload=$(jq -rc '.store = false' <<< "$payload" 2>/dev/null)
  # fi

  # Enforcing ZDR by default (just for testing)
  [[ $DEBUG == true ]] && log_debug "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention enforced for OpenAI Responses (store: false)."
  payload=$(jq -rc '.store = false' <<< "$payload" 2>/dev/null)

  # Send custom payload
  curl_wrapper "${curl_opts[@]}" "${url}" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${PROVIDER_API_KEY}" \
        -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
}

api_call_type_messages() {
  local payload="$1"
  local url="$2"
  local -a curl_opts ; curl_opts=("-sSL")
  local version

  # Route through Tor: master switch AND the active provider's own field
  [[ $USE_TOR == true && $PROVIDER_API_TOR == true ]] && curl_opts+=("-x" "$TOR_PROXY")

  # Override URL when necessary
  [[ -z $url ]] && url="$PROVIDER_API_URL"

  # Get defined version from config
  version=$(jq -rc ".${PROVIDER}.version // empty" "$PROVIDERS_CONFIG" 2>/dev/null)

  # Hardcode version if not found in config
  [[ -z $version ]] && version="2023-06-01"

  # Extract system prompt from system-role messages
  local system_prompt ; system_prompt=$(jq -rc '[.messages[]? | select(.role=="system") | .content] | join("\n")' <<< "$payload" 2>/dev/null)

  # Resolve max_tokens: read from config (provider-specific), fallback to global default
  local max_tokens ; max_tokens=$(jq -rc ".${PROVIDER}.default.max_tokens // empty" "$PROVIDERS_CONFIG" 2>/dev/null)
  [[ -z $max_tokens || $max_tokens == "null" ]] && max_tokens="$MAX_OUTPUT_TOKENS"

  # Reasoning effort: output_config.effort, only when the caller asked for reasoning
  local effort=""
  if [[ $(jq -rc '.reasoning.enabled // false' <<< "$payload" 2>/dev/null) == true ]]; then
    effort=$(get_wire_effort "$(jq -rc .model <<< "$payload" 2>/dev/null)")
  fi

  # Reshape payload (jq defs are local to this program)
  # E2BIG (2026-09-12): the system prompt (memory index + skills + rules) travels by
  # FILE + --rawfile — a heavy bootstrap can approach the 128 KB argv ceiling.
  printf '%s' "$system_prompt" > "$TEMP_PAYLOAD_SYSTEM"
  payload=$(jq -rc \
    --rawfile system "$TEMP_PAYLOAD_SYSTEM" \
    --argjson max_tokens "$max_tokens" \
    --arg effort "$effort" \
    'def to_anthropic_content:
       if type == "string" then .
       else map(
         if .type == "image_url" then
           ( .image_url.url as $u
           | if ($u | startswith("data:")) then
               { type: "image",
                 source: { type: "base64",
                           media_type: ($u | split(",")[0] | sub("data:"; "") | sub(";base64"; "")),
                           data: ($u | split(",")[1]) } }
             else
               { type: "image", source: { type: "url", url: $u } }
             end )
         elif .type == "video_url" then
           { type: "text", text: "[video omitted: not supported by this provider]" }
         else . end
       ) end;
     # Tool ids must match ^[a-zA-Z0-9_-]+$ (other providers emit e.g. "functions.x:0")
     def anth_id: tostring | gsub("[^a-zA-Z0-9_-]"; "_");
     def as_blocks:
       if type == "string" then (if . == "" then [] else [{type: "text", text: .}] end)
       elif type == "array" then . else [] end;
     # Canonical (chat/completions) history -> Messages shape; wire-native turns pass through
     def to_anthropic_msg:
       if .role == "tool" then
         { role: "user", content: [{ type: "tool_result", tool_use_id: (.tool_call_id | anth_id),
             content: (.content // "" | if type == "string" then . else tostring end) }] }
       elif .role == "assistant" and ((.tool_calls // []) | length) > 0 then
         { role: "assistant", content: ((.content | as_blocks)
             + [ .tool_calls[] | { type: "tool_use", id: (.id | anth_id), name: .function.name,
                   input: (.function.arguments // {} | if type == "string" then (try fromjson catch {}) else . end
                           | if type == "object" then . else {} end) } ]) }
       else { role: .role, content: (.content | to_anthropic_content | as_blocks) } end;
     def merge_roles:
       reduce .[] as $m ([];
         if length > 0 and .[-1].role == $m.role
         then .[:-1] + [.[-1] + {content: (.[-1].content + $m.content)}]
         else . + [$m] end);
     # Wire messages: canonical history converted, same roles merged, tool pairs checked
     def anthropic_messages:
       [ .messages[]? | select(.role != "system") | to_anthropic_msg ]
       | merge_roles
       # Pairing: keep only tool_use answered by a tool_result and vice versa (interrupted turns)
       | ([.[].content[] | select(.type == "tool_result") | .tool_use_id]) as $answered
       | ([.[].content[] | select(.type == "tool_use") | .id]) as $asked
       | map(.content |= map(select(
             (.type != "tool_use" or (.id as $i | $answered | index($i) != null)) and
             (.type != "tool_result" or (.tool_use_id as $i | $asked | index($i) != null)))))
       | map(select(.content | length > 0))
       | merge_roles;
     {
       model: .model,
       max_tokens: $max_tokens
     }
     + (if .cache_control then {cache_control} else {} end)
     + (if ($system | length) == 0 then {}
        elif .cache_control then {system: [{type: "text", text: $system, cache_control}]}
        else {system: $system} end)
     + (if $effort != "" then {output_config: {effort: $effort}} else {} end)
     + { messages: anthropic_messages }
     + (if (.tools // [] | length) > 0 then
          { tools: [.tools[] | {name: .function.name, description: .function.description, input_schema: .function.parameters}] }
        else {} end)
    ' <<< "$payload" 2>/dev/null)

  # Show ZDR policy warning when enabled
  if [[ $ZDR_ENFORCED == true ]]; then
    log ; log_warn "🔒 ${CLR_B_CYAN}[ZDR]${ANSI_RESET} Zero Data Retention policy not implemented for this provider." ; log
  fi

  # Send request with Anthropic-specific auth headers
  curl_wrapper "${curl_opts[@]}" "${url}" \
        -H "Content-Type: application/json" \
        -H "x-api-key: ${PROVIDER_API_KEY}" \
        -H "anthropic-version: ${version}" \
        -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
}

api_call() {
  local payload="$1"
  local url="$2"
  local -a curl_opts ; curl_opts=("-sSL")
  local local_url=""

  # Local backends: their own URL (the endpoint override below applies to it)
  case $BACKEND in
    ollama) local_url="$OLLAMA_API_URL" ;;
    llamacpp) local_url="$LLAMA_CPP_API_URL" ;;
  esac

  # Apply defined local model settings
  if [[ ! $BACKEND == "external" ]]; then
    # Extract active model from 'payload'
    local active_model ; active_model=$(jq -rc '.model' <<<"$payload" 2>/dev/null)

    # Define right model settings
    set_model_settings "$active_model"

    # Per-model endpoint (models.json "url", e.g. "v1/systemone") -- required for decision models
    # (was tested on MODEL_URL, never set, and applied to $url, never used by local backends)
    if [[ -n $MODEL_ENDPOINT && $MODEL_ENDPOINT != "null" ]]; then
      local_url="${local_url%/v1/chat/completions}/${MODEL_ENDPOINT#/}"
    fi

    # Apply model settings on-the-fly — ONE jq pass, and tolerant to undefined values.
    # PREVIOUS BEHAVIOUR (bug, fixed 2026-09-11): the four assignments were chained
    # separately, so an empty value produced an invalid jq program (`.min_p = `)
    # whose error was swallowed by 2>/dev/null → stdout empty → **the whole payload
    # was WIPED**. `MODEL_MIN_P` has no `.default` fallback, so it was empty for every
    # local model except LiquidAI/LFM2.5-VL-1.6B-GGUF.
    #
    # TODO: Add missing 'audio_*' and 'card' proper support.
    payload=$(jq -rc \
      --argjson t "${MODEL_TEMP:-null}" \
      --argjson tk "${MODEL_TOP_K:-null}" \
      --argjson tp "${MODEL_TOP_P:-null}" \
      --argjson mp "${MODEL_MIN_P:-null}" \
      --argjson r "${MODEL_REP_PENALTY:-null}" \
      'if $t != null then .temperature         = $t else . end
     | if $tk != null then .top_k              = $tk else . end
     | if $tp != null then .top_p              = $tp else . end
     | if $mp != null then .min_p              = $mp else . end
     | if $r != null then .repetition_penalty  = $r else . end' <<<"$payload" 2>/dev/null)
  fi

  # Force non-streaming calls for all models / providers
  # Note: Can be made conditional in the future if necessary
  payload=$(jq -rc '.stream = false' <<<"$payload" 2>/dev/null)

  # Backend Selector
  case $BACKEND in
    # Local Backend: Ollama
    ollama)
      curl_wrapper "${curl_opts[@]}" "${local_url}" \
           -H "Content-Type: application/json" \
           -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # Local Backend: llama.cpp
    llamacpp)
      curl_wrapper "${curl_opts[@]}" "${local_url}" \
           -H "Content-Type: application/json" \
           -H "Authorization: Bearer no-key" \
           -d @- <<< "$payload" | jq -rc . || error "JSON Parsing error."
    ;;

    # External Backend: OpenRouter, Vercel, Mammouth AI
    external)
        payload=$(apply_prompt_cache "$payload")

        # Call handler selector
        case $PROVIDER in
          openai|xai) api_call_type_responses "$payload" "$url" ;;
          anthropic) api_call_type_messages "$payload" "$url" ;;
          *) api_call_type_completions "$payload" "$url" ;;
        esac
    ;;
    *) error "Unsupported backend given: $BACKEND" ;;
  esac
}

handle_errors() {
  local raw_res="$1"

  if jq -e '.error' <<<"$raw_res" &>/dev/null; then
    err_msg=$(jq -rc '.error // .error.message // .error.message.message' <<<"$raw_res" 2>/dev/null)
    err_meta=$(jq -rc '.error.metadata // empty' <<<"$raw_res" 2>/dev/null)
    err_code=$(jq -rc '.error.code // .error.param.statusCode' <<<"$raw_res" 2>/dev/null)
    if [[ -n $err_meta && ! $err_meta == "null" ]]; then
      err_string_meta="\n\nDetails:\n\n$(jq -rc '.raw // "N/A"' <<<"$err_meta" 2>/dev/null)"
    fi
    if [[ -n $err_code && ! $err_code == "null" ]]; then
      err_string_code=" (Code: ${err_code})"
    fi
    log_error "Unexpected API error${err_string_code}.\n\n${err_msg}${err_string_meta}\n"
    ((loop_errors++))
    return $loop_errors
  fi
}

handle_response() {
  local raw_res="$1"

  # Reset per-iteration globals (avoid residue across provider changes mid-session)
  refusal=""
  assistant_msg=""
  history_assistant_msg=""    # canonical (chat/completions) form persisted to disk

  case $PROVIDER in
    # /v1/responses — the assistant turn is REPLAYED as items by the reshape
    # (chat_to_responses_items: assistant + tool_calls -> 'function_call' items), so it is
    # persisted in canonical form as well. NO server-side chaining (see api_call_type_responses).
    openai|xai)
      reasoning=$(jq -rc '[.output[] | select(.type=="reasoning") | .summary[]?.text] | join("")' <<<"$raw_res" 2>/dev/null)
      content=$(jq -rc '[.output[] | select(.type=="message") | .content[]? | select(.type=="output_text") | .text] | join("")' <<<"$raw_res" 2>/dev/null)
      tools=$(jq -rc '([.output[]? | select(.type=="function_call")] | if length > 0 then map({id: .call_id, name: .name, args: .arguments}) else empty end)' <<<"$raw_res" 2>/dev/null)
      # Canonical assistant turn (chat/completions shape), kept so that the tool cycle
      # stays PAIRABLE turn after turn, whatever the active provider is. Without this,
      # only the 'function_call_output' was persisted -> orphan on the next turn.
      assistant_msg=$(jq -rc '
        ([.output[]? | select(.type=="function_call")]) as $fc
        | if ($fc | length) > 0 then
            { role: "assistant",
              content: ([.output[]? | select(.type=="message") | .content[]? | select(.type=="output_text") | .text]
                        | join("") | if . == "" then null else . end),
              tool_calls: [ $fc[] | { id: .call_id, type: "function",
                                      function: { name: .name, arguments: (if (.arguments | type) == "string" then .arguments else ((.arguments // {}) | tostring) end) } } ] }
          else empty end' <<<"$raw_res" 2>/dev/null)
    ;;

    # /v1/messages — re-inject the full assistant turn (text + tool_use blocks) before tool results
    anthropic)
      # WIRE shape: the full assistant turn (text + tool_use blocks) must be replayed as-is
      assistant_msg=$(jq -rc '{role:"assistant", content: .content}' <<<"$raw_res" 2>/dev/null)
      # CANONICAL shape (chat/completions) for the persisted history — same rationale as
      # openai: protocol-specific blocks (tool_use) must never reach messages.json.
      history_assistant_msg=$(jq -rc '
        ([.content[]? | select(.type=="tool_use")]) as $tu
        | if ($tu | length) > 0 then
            { role: "assistant",
              content: ([.content[]? | select(.type=="text") | .text] | join("") | if . == "" then null else . end),
              tool_calls: [ $tu[] | { id: .id, type: "function",
                                      function: { name: .name, arguments: (if (.input | type) == "string" then .input else ((.input // {}) | tostring) end) } } ] }
          else empty end' <<<"$raw_res" 2>/dev/null)
      reasoning=$(jq -rc '.content[] | select(.type=="thinking") | .thinking' <<<"$raw_res" 2>/dev/null)
      content=$(jq -rc '[.content[] | select(.type=="text") | .text] | join("")' <<<"$raw_res" 2>/dev/null)
      tools=$(jq -rc '([.content[]? | select(.type=="tool_use")] | if length > 0 then map({id: .id, name: .name, args: (.input | tostring)}) else empty end)' <<<"$raw_res" 2>/dev/null)
      # A declined request is HTTP 200 with stop_reason "refusal" and no text: say so
      refusal=$(jq -rc 'if .stop_reason == "refusal" then "Request declined by the provider"
        + (if .stop_details.category then " (" + .stop_details.category + ")" else "" end)
        + (if .stop_details.explanation then ": " + .stop_details.explanation else "" end)
        else empty end' <<<"$raw_res" 2>/dev/null)
    ;;

    # Mistral /v1/chat/completions — same shape as below, except that with reasoning
    # on, content is a LIST of chunks: {type:"thinking", thinking:[{type:"text",text}]}
    # then {type:"text",text}. Display and history (messages.json) get the text; the
    # wire keeps the chunks for the rest of the turn (Mistral asks to replay them).
    # Mistral sends no reasoning_content and no refusal field.
    mistral)
      # shellcheck disable=SC2016  # $m, $tc and $text are jq variables, not shell ones
      local mistral_jq='
        def text_of: if type == "array" then [ .[] | select(.type == "text") | .text // "" ] | join("") else . end;
        def think_of: if type == "array"
          then [ .[] | select(.type == "thinking")
                 | (.thinking | map(.text // "") | join("")) ] | join("")
          else "" end;
        def canonical:
          (.choices[0].message // {}) as $m
          | ((($m.tool_calls // []) | length) > 0) as $tc
          | { role: "assistant",
              content: (($m.content // null | text_of) as $text
                        | if $tc and (($text // "") | length) == 0 then null else $text end) }
          + (if $tc then
               { tool_calls: [ $m.tool_calls[] | { id: .id, type: "function",
                   function: { name: .function.name,
                     arguments: (if ((.function.arguments // null) | type) == "string"
                                 then .function.arguments
                                 else ((.function.arguments // {}) | tostring) end) } } ] }
             else {} end);'
      history_assistant_msg=$(jq -rc "${mistral_jq} canonical" <<<"$raw_res" 2>/dev/null)
      assistant_msg=$(jq -rc "${mistral_jq}"'
        (.choices[0].message.content // null) as $chunks
        | canonical
        + (if ($chunks | type) == "array" then { content: $chunks } else {} end)' <<<"$raw_res" 2>/dev/null)
      reasoning=$(jq -rc "${mistral_jq}"'.choices[0].message.content // null | think_of | if . == "" then null else . end' <<<"$raw_res" 2>/dev/null)
      content=$(jq -rc "${mistral_jq}"'.choices[0].message.content // null | text_of' <<<"$raw_res" 2>/dev/null)
      refusal=""
      tools=$(jq -rc '([.choices[0].message.tool_calls[]?] | if length > 0 then map({id: .id, name: .function.name, args: .function.arguments}) else empty end)' <<<"$raw_res" 2>/dev/null)
    ;;

    # /v1/chat/completions — default for other providers
    *)
      # Canonical form only (2026-11-21): persisting .choices[0].message VERBATIM
      # leaked provider-specific keys into messages.json (reasoning_content,
      # annotations, audio, refusal, name:null) -> poisoned on the NEXT provider
      # switch (Infomaniak 400 / 56 pydantic errors on messages[25]).
      # TWO shapes, like the anthropic branch (2026-12-15): the canonical form
      # alone was used for BOTH destinations, so the wire lost reasoning_content
      # between tool steps of the SAME turn (DeepSeek thinking mode requires it
      # back when tools are sent, and the model lost its plan between steps).
      #   - history_assistant_msg = canonical form -> messages.json (clean across switches)
      #   - assistant_msg = canonical form + reasoning_content -> wire, this turn only
      #     (still removed for groq/grok/openai by api_call_type_completions)
      #   Both are computed from $raw_res (stdin): no --argjson, a tool call carrying
      #   a whole file would exceed the 128 KB argument limit (E2BIG).
      # shellcheck disable=SC2016  # $m and $tc are jq variables, not shell ones
      local canonical_jq='
        def canonical:
          (.choices[0].message // {}) as $m
          | ((($m.tool_calls // []) | length) > 0) as $tc
          | { role: "assistant",
              content: (if $tc and (($m.content // "") | length) == 0 then null
                           else ($m.content // null) end) }
          + (if $tc then
               { tool_calls: [ $m.tool_calls[] | { id: .id, type: "function",
                   function: { name: .function.name,
                     arguments: (if ((.function.arguments // null) | type) == "string"
                                 then .function.arguments
                                 else ((.function.arguments // {}) | tostring) end) } } ] }
             else {} end);'
      history_assistant_msg=$(jq -rc "${canonical_jq} canonical" <<<"$raw_res" 2>/dev/null)
      assistant_msg=$(jq -rc "${canonical_jq}"'
        (.choices[0].message.reasoning_content // null) as $rc
        | canonical
        + (if ($rc | type) == "string" and ($rc | length) > 0
           then { reasoning_content: $rc } else {} end)' <<<"$raw_res" 2>/dev/null)
      reasoning=$(jq -rc '.choices[0].message.reasoning // .choices[0].message.reasoning_content' <<<"$raw_res" 2>/dev/null)
      content=$(jq -rc '.choices[0].message.content' <<<"$raw_res" 2>/dev/null)
      refusal=$(jq -rc '.choices[0].message.refusal' <<<"$raw_res" 2>/dev/null)
      tools=$(jq -rc '([.choices[0].message.tool_calls[]?] | if length > 0 then map({id: .id, name: .function.name, args: .function.arguments}) else empty end)' <<<"$raw_res" 2>/dev/null)
    ;;
  esac
}

build_tool_result() {
  local id="$1"
  local name="$2"
  local content_file="$3"

  # Build the tool result message in TWO shapes, each written to a temp file and read
  # back with --rawfile. The tool output can be huge; --arg would blow past the OS
  # argv limit. Nothing here uses --arg for content anymore (2026-09-12: the degraded
  # fallback path was the last one and now sanitises into a FILE instead).
  #
  #   $TEMP_TOOLS_OUTPUT  -> WIRE shape, protocol-specific (what the API expects)
  #   $TEMP_TOOLS_HISTORY -> CANONICAL shape, chat/completions (what lands on disk)
  #
  case $PROVIDER in
    # /v1/responses
    openai|xai)
      jq -rc -n \
         --arg id "$id" \
         --rawfile content "$content_file" \
         '{type:"function_call_output", call_id: $id, output: $content}' > "$TEMP_TOOLS_OUTPUT" 2>/dev/null
    ;;
    # /v1/messages — tool_result lives INSIDE a user message content array
    anthropic)
      jq -rc -n \
         --arg id "$id" \
         --rawfile content "$content_file" \
         '{role:"user", content:[{type:"tool_result", tool_use_id: $id, content: $content}]}' > "$TEMP_TOOLS_OUTPUT" 2>/dev/null
    ;;
    # /v1/chat/completions
    *)
      jq -rc -n \
         --arg id "$id" \
         --arg name "$name" \
         --rawfile content "$content_file" \
         '{role:"tool", tool_call_id: $id, name: $name, content: $content}' > "$TEMP_TOOLS_OUTPUT" 2>/dev/null
    ;;
  esac

  # Fallback: the primary --rawfile pass produced nothing (unreadable/invalid content
  # file). E2BIG (2026-09-12): this rescue path used --arg, capped at 128 KB — so it was
  # itself broken for EXACTLY the case it exists for (a huge tool output = the bigger the
  # output, the more certain the rescue, the more certain it died EMPTY). The content now
  # goes through a sanitised FILE + --rawfile: no --arg carries content anymore, anywhere.
  if [[ ! -s $TEMP_TOOLS_OUTPUT ]]; then
    log_warn "Unable to parse tool output with rawfile, retrying after sanitisation"
    local safe_content="${TOOLS_OUTPUT}.safe"
    iconv -f UTF-8 -t UTF-8 -c "$content_file" > "$safe_content" 2>/dev/null || cp "$content_file" "$safe_content" 2>/dev/null
    [[ -s $safe_content ]] || printf '%s' "(Error reading tool output)" > "$safe_content"
    case $PROVIDER in
      # /v1/responses
      openai|xai)
        jq -rc -n \
           --arg id "$id" \
           --rawfile content "$safe_content" \
           '{type:"function_call_output", call_id: $id, output: $content}' > "$TEMP_TOOLS_OUTPUT" 2>/dev/null
      ;;
      # /v1/messages
      anthropic)
        jq -rc -n \
           --arg id "$id" \
           --rawfile content "$safe_content" \
           '{role:"user", content:[{type:"tool_result", tool_use_id: $id, content: $content}]}' > "$TEMP_TOOLS_OUTPUT" 2>/dev/null
      ;;
      # /v1/chat/completions
      *)
        jq -rc -n \
           --arg id "$id" \
           --arg name "$name" \
           --rawfile content "$safe_content" \
           '{role:"tool", tool_call_id: $id, name: $name, content: $content}' > "$TEMP_TOOLS_OUTPUT" 2>/dev/null
      ;;
    esac
    rm -f "$safe_content"
  fi

  # Canonical history shape — protocol-neutral, this is what gets persisted in
  # messages.json and replayed to every provider. Kept separate from the wire shape so
  # that a provider switch can never inject protocol-tagged items into the history
  # (2026-09-11 incident: "messages[25]: missing field `role`" on deepseek).
  jq -rc -n \
     --arg id "$id" \
     --arg name "$name" \
     --rawfile content "$content_file" \
     '{role:"tool", tool_call_id: $id, name: $name, content: $content}' > "$TEMP_TOOLS_HISTORY" 2>/dev/null

  if [[ ! -s $TEMP_TOOLS_HISTORY ]]; then
    # E2BIG (2026-09-12): same rescue, same rule — sanitise to a FILE, keep --rawfile.
    local safe_history="${TOOLS_OUTPUT}.safe"
    iconv -f UTF-8 -t UTF-8 -c "$content_file" > "$safe_history" 2>/dev/null || cp "$content_file" "$safe_history" 2>/dev/null
    [[ -s $safe_history ]] || printf '%s' "(Error reading tool output)" > "$safe_history"
    jq -rc -n \
       --arg id "$id" \
       --arg name "$name" \
       --rawfile content "$safe_history" \
       '{role:"tool", tool_call_id: $id, name: $name, content: $content}' > "$TEMP_TOOLS_HISTORY" 2>/dev/null
    rm -f "$safe_history"
  fi
}
