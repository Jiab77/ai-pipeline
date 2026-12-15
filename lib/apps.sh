#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# lib/apps.sh — Shared apps functions
# ==============================================================================
# Provides source-only shared functions
#
# Author: Jiab77
# Collaborator: Jarvis
# Version: 0.1.0
#
# Contract: LIB_DEPS
#
# Dependencies: core.sh
# Loading: source only; no output or caller shell-option changes on success.
# ==============================================================================

# Idempotent re-sourcing guard
[[ -n "${APPS_SH_LOADED:-}" ]] && return 0

# Execution guard: this file is sourced, never executed
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    printf 'apps.sh: library must be SOURCED, not executed (source %s)\n' "${BASH_SOURCE[0]}" >&2
    exit 1
fi

APPS_SH_LOADED=1

# -----------------------------------------------------------------------------
# Experimental app launcher (only handle API Keys for the moment)
# -----------------------------------------------------------------------------

# Runs a supported coding app with the active provider, model and key, then
# returns to the chat. The app runs as a child in a subshell: its environment
# (keys included) never reaches this session, and the session cleanup (temp
# files, Tor) still runs at exit, which 'exec' used to skip.
launch_ext_app() {
  local ext_app="$1"
  local ext_path="${2:-$PWD}"
  local base_url claude_effort claude_url rc

  if [[ -z $ext_app ]]; then
    log_error "Missing external app argument."
    return 1
  fi

  # Known apps only: each one needs its own environment below
  case $ext_app in
    aider|claude|copilot|crush|cyberneurova|neurova|hf|openai) ;;
    *) log_error "Unsupported app given: $ext_app" ; return 1 ;;
  esac

  # A missing app must not end the session (a failed 'exec' did)
  if ! command -v "$ext_app" >/dev/null 2>&1; then
    log_error "'${ext_app}' is not installed or not in the PATH."
    return 1
  fi

  # Avoid running on non-existent folder
  if [[ ! -d $ext_path ]]; then
    log_error "Folder not found: $ext_path"
    return 1
  fi

  # API base URL: the provider endpoint without its protocol path
  base_url="${PROVIDER_API_URL%/chat/completions}"
  base_url="${base_url%/responses}"
  base_url="${base_url%/v1/messages}"

  # Claude Code accepts low, medium, high, xhigh or max ('auto' = API default)
  claude_effort=$(nearest_effort "$REASONING_EFFORT" low medium high xhigh max)
  # Claude Code speaks the Anthropic Messages API: the provider must document a
  # compatible endpoint ('claude_url' in the providers config, without /v1/messages)
  if [[ $ext_app == "claude" ]]; then
    claude_url=$(jq -r --arg p "$PROVIDER" '.[$p].claude_url // empty' "$PROVIDERS_CONFIG" 2>/dev/null)
    if [[ -z $claude_url ]]; then
      log_error "'${PROVIDER}' documents no Anthropic-compatible endpoint, Claude Code cannot use it. Providers that do: $(jq -r '[to_entries[] | select(.value.claude_url) | .key] | join(", ")' "$PROVIDERS_CONFIG" 2>/dev/null)"
      return 1
    fi
  fi

  # Tor: Claude Code does not support SOCKS proxies and the other apps document no proxy setting
  if [[ $USE_TOR == true && $PROVIDER_API_TOR == true ]]; then
    log_warn "'${ext_app}' connects to '${PROVIDER}' directly, NOT through Tor."
  fi

  log_info "Launching ${CLR_B_YELLOW}${ext_app}${ANSI_RESET} in ${CLR_B_YELLOW}${ext_path}${ANSI_RESET} — the chat resumes when it exits."
  (
    umask 077

    # Set required env vars
    case $ext_app in
      aider)
        export AIDER_OPENAI_API_BASE="$base_url"
        export AIDER_OPENAI_API_KEY="$PROVIDER_API_KEY"
        # OpenAI-compatible endpoints need the 'openai/' model prefix
        export AIDER_MODEL="openai/${CHAT_MODEL}"
      ;;
      claude)
        # A regular API key goes in x-api-key; third-party endpoints take their key as
        # a bearer token with ANTHROPIC_API_KEY blanked (OpenRouter and Vercel require
        # it, Kimi asks to remove any ANTHROPIC_API_KEY)
        if [[ $PROVIDER == "anthropic" ]]; then
          unset ANTHROPIC_AUTH_TOKEN
          export ANTHROPIC_API_KEY="$PROVIDER_API_KEY"
        else
          export ANTHROPIC_API_KEY=""
          export ANTHROPIC_AUTH_TOKEN="$PROVIDER_API_KEY"
        fi
        # Claude Code appends /v1/messages itself
        export ANTHROPIC_BASE_URL="$claude_url"
        export ANTHROPIC_MODEL="${CHAT_MODEL}[1m]"
        export ANTHROPIC_DEFAULT_FABLE_MODEL="${CHAT_MODEL}[1m]"
        export ANTHROPIC_DEFAULT_HAIKU_MODEL="${CHAT_MODEL}[1m]"
        export ANTHROPIC_DEFAULT_OPUS_MODEL="${CHAT_MODEL}[1m]"
        export ANTHROPIC_DEFAULT_SONNET_MODEL="${CHAT_MODEL}[1m]"
        export CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000
        export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
        export CLAUDE_CODE_EFFORT_LEVEL="${claude_effort:-auto}"
        export CLAUDE_CODE_SUBAGENT_MODEL="${CHAT_MODEL}[1m]"
      ;;
      copilot)
        # Provider type: 'openai' (OpenAI-compatible, default) or 'anthropic'
        if [[ $PROVIDER == "anthropic" ]]; then
          export COPILOT_PROVIDER_TYPE="anthropic"
        else
          export COPILOT_PROVIDER_TYPE="openai"
        fi
        export COPILOT_PROVIDER_BASE_URL="$base_url"
        export COPILOT_PROVIDER_API_KEY="$PROVIDER_API_KEY"
        export COPILOT_MODEL="$CHAT_MODEL"
        # export COPILOT_OFFLINE=true
      ;;
      crush)
        local crush_config=~/.config/crush/crush.json
        local provider_name ; provider_name=$(jq -rc ".${PROVIDER}.name // \"$PROVIDER\"" "$PROVIDERS_CONFIG" 2>/dev/null)
        mkdir -p "${crush_config%/*}"
        [[ ! -e "${crush_config}.bak" && -e $crush_config ]] && cp -a "$crush_config" "${crush_config}.bak"
        # Protocol type: 'completions', 'messages' (base URL keeps /v1) or 'responses'
        local crush_type="completions" crush_url="$base_url"
        case $PROVIDER_API_URL in
          */v1/messages) crush_type="messages" ; crush_url="${PROVIDER_API_URL%/messages}" ;;
          */responses) crush_type="responses" ;;
        esac
        # The key stays in this subshell's environment: the file only names the variable
        export AIDE_CRUSH_API_KEY="$PROVIDER_API_KEY"
        jq -rc -n \
           --arg provider "$PROVIDER" \
           --arg name "$provider_name" \
           --arg type "$crush_type" \
           --arg url "$crush_url" \
           --arg model "$CHAT_MODEL" \
           '{
             providers: {
               ($provider): {
                 id: $provider,
                 name: $name,
                 type: $type,
                 base_url: $url,
                 api_key: "$AIDE_CRUSH_API_KEY",
                 models: [{id: $model, name: $model}]
               }
             }
           }' > "$crush_config" 2>/dev/null
        chmod 600 "$crush_config"
        [[ $DEBUG == true ]] && jq . "$crush_config"
      ;;
      cyberneurova|neurova)
        export CYBERNEUROVA_API_KEY="$PROVIDER_API_KEY"
      ;;
      hf)
        # HF_INFERENCE_ENDPOINT (inference API base) is left alone: a chat completions URL broke it
        export HF_TOKEN="$PROVIDER_API_KEY"
        export HF_HUB_DISABLE_TELEMETRY=1
      ;;
      openai)
        export OPENAI_BASE_URL="$base_url"    # openai-python v1+
        export OPENAI_API_BASE="$base_url"    # older clients
        export OPENAI_API_KEY="$PROVIDER_API_KEY"
      ;;
      *) log_error "Unsupported app given: $ext_app" ;;
    esac

    # Run requested app
    cd "$ext_path" || exit 1
    "$ext_app"
  )
  rc=$?

  log ; log_info "'${ext_app}' exited (code ${rc}). Back to the chat."
  return "$rc"
}
