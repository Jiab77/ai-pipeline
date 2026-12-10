#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034
# ==============================================================================
# engines/speech.v3.sh — Speech-to-text engine (config v3)
# ==============================================================================
# Transcribes audio with the protocol declared by the provider's voice.stt
# block in config/providers.v3.json. Sourced library or standalone CLI
# (Bash 3.2+). The engine knows protocols, never providers.
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.3.0
#
# Contract:
#   transcribe_audio    — audio file -> transcript on stdout (saved in data/audio/)
#   voice_toggle_record — record / stop & transcribe (controller shortcut)
#
# Protocols (voice.stt.protocol):
#   openai-transcription  multipart file, model, response_format=json, language?
#   json-input-audio      JSON {model, input_audio:{data, format}, language?}
#   vercel-transcription  JSON {audio, mediaType, language?}, model in ai-model-id
#   chat-input-audio      chat/completions: system prompt (block.prompt) + input_audio
#   hf-binary             raw audio bytes POSTed to <endpoint>/<model>
#   xai-stt               multipart language?, model?, file (file last)
#   async-transcription   multipart submit -> {batch_id}, poll block.results/<id>
#   local-stt             whisper-cli (whisper.cpp)
#
# Dependencies: core.sh (keyring), engines/common.v3.sh, jq, curl, file,
#               ffprobe, base64.
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Shared plumbing, loaded once.
if ! declare -F ev3_http >/dev/null; then
  # shellcheck source=/dev/null
  source "${BASH_SOURCE[0]%/*}/common.v3.sh" || return 1 2>/dev/null || exit 1
fi

# Config
SPEECH_V3_MAX_UPLOAD=26214400     # 25 MiB, when the block sets no limits.max_upload
SPEECH_V3_POLL_MAX=40             # async-transcription attempts
SPEECH_V3_POLL_INTERVAL=5         # seconds between attempts
SPEECH_V3_PROTOCOLS=(
  async-transcription
  chat-input-audio
  hf-binary
  json-input-audio
  local-stt
  openai-transcription
  vercel-transcription
  xai-stt
)

# ── Helpers ─────────────────────────────────────────────────────────────────

speech_v3_error() { printf 'STT: %s\n' "$*" >&2; }
speech_v3_warn() {
  if declare -F log_warn >/dev/null; then log_warn "$*"; else speech_v3_error "$*"; fi
}

speech_v3_help() {
  cat <<'EOF'
Usage: speech.v3.sh --audio FILE [options]
  --audio FILE       Audio file to transcribe (required)
  --provider NAME    STT provider, or 'local' for whisper.cpp
  --model ID         Model id, or the whisper.cpp model path locally
  --language CODE    ISO-639-1 hint (two letters, e.g. fr)
  --dry-run          Print the request that would be sent, send nothing
  --help             Show this help

Resolution: --provider > SPEECH_PROVIDER > VOICE_PROVIDER > state.json
.speech/.provider > PROVIDER. Language: --language > AUDIO_LANG > state.json
.lang > LANG. The transcript is printed and saved in data/audio/. An empty
transcript is an error. No paid retry, no substitution.
EOF
}

speech_v3_deps() {
  local dependency
  for dependency in jq curl file ffprobe base64; do
    command -v "$dependency" >/dev/null 2>&1 || { speech_v3_error "Missing dependency: $dependency."; return 1; }
  done
  return 0
}

# ── Resolution ──────────────────────────────────────────────────────────────

speech_v3_use_local() {
  SPEECH_V3_LOCAL=true
  SPEECH_V3_PROTOCOL=local-stt
  SPEECH_V3_PROVIDER=$(ev3_find_protocol voice.stt local-stt)
  EV3_BLOCK='{}'
  [[ -z $SPEECH_V3_PROVIDER ]] || ev3_load_block "$SPEECH_V3_PROVIDER" voice.stt || EV3_BLOCK='{}'
  return 0
}

speech_v3_resolve() {
  local provider="$SPEECH_V3_PROVIDER"

  if [[ -z $provider || $provider == local ]]; then
    speech_v3_use_local
    return 0
  fi
  ev3_provider_exists "$provider" || { speech_v3_error "Unknown provider '$provider'."; return 1; }
  if ! ev3_capable "$provider" speech || ! ev3_load_block "$provider" voice.stt; then
    speech_v3_warn "Provider '$provider' declares no STT; using the local engine."
    speech_v3_use_local
    return 0
  fi

  SPEECH_V3_PROTOCOL=$(ev3_field protocol)
  ev3_protocol_in "$SPEECH_V3_PROTOCOL" "${SPEECH_V3_PROTOCOLS[@]}" || {
    speech_v3_error "Unknown STT protocol '${SPEECH_V3_PROTOCOL:-none}' for '$provider'."
    return 1
  }
  if [[ $SPEECH_V3_PROTOCOL == local-stt ]]; then
    SPEECH_V3_LOCAL=true
    return 0
  fi
  SPEECH_V3_ENDPOINT=$(ev3_field endpoint)
  [[ $SPEECH_V3_ENDPOINT == https://* ]] || { speech_v3_error "No HTTPS endpoint for '$provider' voice.stt."; return 1; }
  ev3_zdr_ok "$provider" || { speech_v3_error "ZDR is enforced and '$provider' does not declare ZDR."; return 1; }

  ev3_resolve_model "$provider" "$SPEECH_V3_MODEL" || return 1
  SPEECH_V3_MODEL="$EV3_MODEL"
  if [[ $SPEECH_V3_PROTOCOL == hf-binary && $SPEECH_V3_MODEL != '<'* ]]; then
    [[ $SPEECH_V3_MODEL =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || {
      speech_v3_error "Invalid repository model id '$SPEECH_V3_MODEL'."
      return 1
    }
  fi
  ev3_key "$provider" || return 1
  SPEECH_V3_LOCAL=false
}

# ── Input ───────────────────────────────────────────────────────────────────

speech_v3_prepare_input() {
  local mime extension limit

  [[ -f $SPEECH_V3_AUDIO && -r $SPEECH_V3_AUDIO && ! -L $SPEECH_V3_AUDIO ]] || {
    speech_v3_error 'Audio input is not a readable file.'
    return 1
  }
  mime=$(file -b --mime-type "$SPEECH_V3_AUDIO") || return 1
  case "$mime" in
    audio/*|video/webm|video/mp4) ;;
    *) speech_v3_error 'Input is not an audio file.'; return 1 ;;
  esac
  ev3_audio_valid "$SPEECH_V3_AUDIO" || { speech_v3_error 'Input contains no readable audio stream.'; return 1; }

  if [[ $SPEECH_V3_LOCAL != true ]]; then
    limit=$(ev3_field limits.max_upload)
    limit="${limit:-$SPEECH_V3_MAX_UPLOAD}"
    [[ $(wc -c < "$SPEECH_V3_AUDIO" | tr -d ' ') -le $limit ]] || {
      speech_v3_error "Input exceeds the ${limit}-byte upload cap."
      return 1
    }
  fi

  extension="${SPEECH_V3_AUDIO##*.}"
  [[ $extension =~ ^[a-zA-Z0-9]{1,5}$ ]] || {
    case "$mime" in
      audio/mpeg) extension=mp3 ;;
      audio/flac|audio/x-flac) extension=flac ;;
      audio/x-wav|audio/wav|audio/wave) extension=wav ;;
      audio/ogg) extension=ogg ;;
      *) extension=bin ;;
    esac
  }
  SPEECH_V3_MIME="$mime"
  SPEECH_V3_FORMAT="${mime#audio/}"
  [[ $SPEECH_V3_FORMAT != x-wav ]] || SPEECH_V3_FORMAT=wav
  [[ $SPEECH_V3_FORMAT != mpeg ]] || SPEECH_V3_FORMAT=mp3
  SPEECH_V3_INPUT="$EV3_WORK/input.$extension"
  cp -- "$SPEECH_V3_AUDIO" "$SPEECH_V3_INPUT" || return 1
}

# ── Local engine ────────────────────────────────────────────────────────────

speech_v3_local_run() {
  local prefix="$EV3_WORK/transcript"

  command -v whisper-cli >/dev/null 2>&1 || {
    speech_v3_error 'Local STT requires whisper-cli (whisper.cpp). No installation is attempted.'
    return 1
  }
  [[ -n $SPEECH_V3_MODEL ]] || {
    speech_v3_error 'Local whisper.cpp needs a model path via --model or WHISPER_CPP_MODEL.'
    return 1
  }

  local -a arguments ; arguments=(-m "$SPEECH_V3_MODEL" -f "$SPEECH_V3_INPUT" -of "$prefix" -otxt)
  [[ -z $SPEECH_V3_LANGUAGE ]] || arguments+=(-l "$SPEECH_V3_LANGUAGE")

  whisper-cli "${arguments[@]}" >/dev/null 2>&1 || {
    speech_v3_error 'whisper-cli failed; no transcript produced.'
    return 1
  }
  [[ -s "${prefix}.txt" ]] || { speech_v3_error 'whisper-cli produced no transcript.'; return 1; }
  jq -n --rawfile text "${prefix}.txt" '{text: $text}' > "$EV3_WORK/response.json"
}

# ── Remote request ──────────────────────────────────────────────────────────

# speech_v3_post <url> <out> [curl args...] — sends with the block headers.
speech_v3_post() {
  local url="$1"
  local out="$2"
  local -a args ; args=()
  shift 2

  ev3_header_args args
  ev3_http "$SPEECH_V3_PROVIDER" "$url" "$out" true "${args[@]}" "$@"
}

speech_v3_encode() {
  b64e < "$SPEECH_V3_INPUT" | tr -d '\r\n' > "$EV3_WORK/audio.b64"
}

speech_v3_send() {
  local rc
  local response="$EV3_WORK/response.json"
  local request="$EV3_WORK/request.json"
  local prompt

  case "$SPEECH_V3_PROTOCOL" in
    openai-transcription)
      local -a form ; form=(
        -F "file=@$SPEECH_V3_INPUT;type=$SPEECH_V3_MIME"
        --form-string "model=$SPEECH_V3_MODEL"
        -F 'response_format=json'
      )
      [[ -z $SPEECH_V3_LANGUAGE ]] || form+=(--form-string "language=$SPEECH_V3_LANGUAGE")
      speech_v3_post "$SPEECH_V3_ENDPOINT" "$response" "${form[@]}"
    ;;
    xai-stt)
      # Documented order: every field before the file.
      local -a form ; form=()
      [[ -z $SPEECH_V3_LANGUAGE ]] || form+=(--form-string "language=$SPEECH_V3_LANGUAGE")
      [[ -z $SPEECH_V3_MODEL || $SPEECH_V3_MODEL == '<'* ]] || form+=(--form-string "model=$SPEECH_V3_MODEL")
      form+=(-F "file=@$SPEECH_V3_INPUT;type=$SPEECH_V3_MIME")
      speech_v3_post "$SPEECH_V3_ENDPOINT" "$response" "${form[@]}"
    ;;
    hf-binary)
      speech_v3_post "${SPEECH_V3_ENDPOINT%/}/$SPEECH_V3_MODEL" "$response" \
        -H "Content-Type: $SPEECH_V3_MIME" \
        --data-binary "@$SPEECH_V3_INPUT"
    ;;
    json-input-audio)
      speech_v3_encode || return 1
      jq -n \
        --arg model "$SPEECH_V3_MODEL" \
        --rawfile audio "$EV3_WORK/audio.b64" \
        --arg format "$SPEECH_V3_FORMAT" \
        --arg language "$SPEECH_V3_LANGUAGE" '
        {model: $model, input_audio: {data: $audio, format: $format}}
        + (if $language != "" then {language: $language} else {} end)
      ' > "$request" || return 1
      speech_v3_post "$SPEECH_V3_ENDPOINT" "$response" \
        -H 'Content-Type: application/json' --data-binary "@$request"
    ;;
    vercel-transcription)
      speech_v3_encode || return 1
      jq -n \
        --rawfile audio "$EV3_WORK/audio.b64" \
        --arg mime "$SPEECH_V3_MIME" \
        --arg language "$SPEECH_V3_LANGUAGE" '
        {audio: $audio, mediaType: $mime}
        + (if $language != "" then {language: $language} else {} end)
      ' > "$request" || return 1
      speech_v3_post "$SPEECH_V3_ENDPOINT" "$response" \
        -H 'Content-Type: application/json' \
        -H "ai-model-id: $SPEECH_V3_MODEL" \
        --data-binary "@$request"
    ;;
    chat-input-audio)
      prompt=$(ev3_field prompt)
      [[ -n $prompt ]] || { speech_v3_error 'chat-input-audio needs block.prompt.'; return 1; }
      speech_v3_encode || return 1
      jq -n \
        --arg model "$SPEECH_V3_MODEL" \
        --rawfile audio "$EV3_WORK/audio.b64" \
        --arg format "$SPEECH_V3_FORMAT" \
        --arg language "$SPEECH_V3_LANGUAGE" \
        --arg prompt "$prompt" '
        {
          messages: [
            {role: "system", content: $prompt},
            {role: "user", content: [
              {type: "input_audio", input_audio: {data: $audio, format: $format}}
            ]}
          ],
          model: $model
        }
        + (if $language != "" then {language: $language} else {} end)
      ' > "$request" || return 1
      speech_v3_post "$SPEECH_V3_ENDPOINT" "$response" \
        -H 'Content-Type: application/json' --data-binary "@$request"
    ;;
    async-transcription)
      speech_v3_async
    ;;
  esac
  rc=$?
  return "$rc"
}

# async-transcription: multipart submit -> {batch_id}; poll <results>/<id>;
# on a terminal success, the transcript comes from <results>/<id>/download.
speech_v3_async() {
  local response="$EV3_WORK/submit.json"
  local poll="$EV3_WORK/poll.json"
  local results batch_id url status text='' attempt rc

  results=$(ev3_field results)
  [[ $results == https://* ]] || { speech_v3_error 'async-transcription needs block.results.'; return 1; }

  local -a form ; form=(
    -F "file=@$SPEECH_V3_INPUT;type=$SPEECH_V3_MIME"
    --form-string "model=$SPEECH_V3_MODEL"
  )
  [[ -z $SPEECH_V3_LANGUAGE ]] || form+=(--form-string "language=$SPEECH_V3_LANGUAGE")
  speech_v3_post "$SPEECH_V3_ENDPOINT" "$response" "${form[@]}"
  rc=$?
  [[ $rc -eq 0 ]] || return "$rc"

  batch_id=$(jq -er '.batch_id | select(type == "string" and length > 0)' "$response") || {
    speech_v3_error 'Submission accepted but the response carries no batch_id.'
    return 1
  }
  url="${results%/}/$batch_id"

  for ((attempt = 1; attempt <= SPEECH_V3_POLL_MAX; attempt++)); do
    if ! ev3_http "$SPEECH_V3_PROVIDER" "$url" "$poll" true; then
      if [[ ${EV3_HTTP_CODE:-} == 404 ]]; then
        speech_v3_error "Batch '$batch_id' is unknown or expired; no retry."
        return 1
      fi
      speech_v3_warn "Poll attempt $attempt failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."
      sleep "$SPEECH_V3_POLL_INTERVAL"
      continue
    fi
    text=$(jq -r '.text // .data.text // empty' "$poll" 2>/dev/null)
    [[ -z $text ]] || break
    status=$(jq -r '.state // .status // .data.state // .data.status // empty' "$poll" 2>/dev/null)
    case "$status" in
      error|failed|cancelled)
        speech_v3_error "Batch '$batch_id' failed on the provider side (state: '$status')."
        return 1
      ;;
      success|done|completed|finished)
        ev3_http "$SPEECH_V3_PROVIDER" "$url/download" "$poll" true || {
          speech_v3_error "Result download failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."
          return 1
        }
        text=$(jq -r '.text // .data.text // empty' "$poll" 2>/dev/null)
        [[ -n $text ]] && break
        speech_v3_error "Batch '$batch_id' completed but the download carries no transcript."
        return 1
      ;;
    esac
    sleep "$SPEECH_V3_POLL_INTERVAL"
  done

  [[ -n $text ]] || {
    speech_v3_error "Polling limit reached for batch '$batch_id'; the batch still exists, DO NOT resubmit blindly."
    return 1
  }
  jq -n --arg t "$text" '{text: $t}' > "$EV3_WORK/response.json"
}

# ── Publication ─────────────────────────────────────────────────────────────

speech_v3_publish() {
  local destination

  jq -e 'type == "object"' "$EV3_WORK/response.json" >/dev/null 2>&1 || {
    speech_v3_error 'Invalid transcription response.'
    return 1
  }
  jq -er '.text // .choices[0].message.content | select(type == "string" and length > 0)' \
    "$EV3_WORK/response.json" > "$EV3_WORK/transcript.txt" || {
    # An empty transcript is an error, never an automatic prompt.
    speech_v3_error 'Transcription is empty; nothing will be sent to the chat.'
    return 1
  }
  destination=$(ev3_publish "$EV3_WORK" "$EV3_WORK/transcript.txt" txt) || return 1
  cat -- "$destination"
}

# ── Entry point ─────────────────────────────────────────────────────────────

transcribe_audio() (
  set -o pipefail
  umask 077

  local audio='' rc
  local SPEECH_V3_PROVIDER="${SPEECH_PROVIDER:-${VOICE_PROVIDER:-}}"
  # The whisper.cpp model path is a LOCAL runtime fact: only --model feeds
  # the remote resolver.
  local local_whisper_model="${WHISPER_CPP_MODEL:-}"
  local SPEECH_V3_MODEL='' SPEECH_V3_PROTOCOL='' SPEECH_V3_ENDPOINT=''
  local SPEECH_V3_AUDIO='' SPEECH_V3_INPUT='' SPEECH_V3_MIME='' SPEECH_V3_FORMAT=''
  local SPEECH_V3_LANGUAGE='' SPEECH_V3_LOCAL=false
  local EV3_WORK='' EV3_DRY_RUN=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h) speech_v3_help; return 0 ;;
      --audio|--provider|--model|--language)
        [[ $# -ge 2 && -n $2 ]] || { speech_v3_error "Missing value for $1."; return 1; }
        case "$1" in
          --audio)    audio="$2" ;;
          --provider) SPEECH_V3_PROVIDER="$2" ;;
          --model)    SPEECH_V3_MODEL="$2" ;;
          --language) SPEECH_V3_LANGUAGE="$2" ;;
        esac
        shift 2
      ;;
      --dry-run) EV3_DRY_RUN=true; shift ;;
      --*) speech_v3_error "Unknown option: $1"; return 1 ;;
      *) speech_v3_error "Unexpected argument: $1"; return 1 ;;
    esac
  done

  [[ -n $audio ]] || { speech_v3_error 'Transcription requires --audio FILE.'; return 1; }
  # Resolved before any dependency or network work: a rejected value costs nothing.
  SPEECH_V3_LANGUAGE=$(ev3_language "$SPEECH_V3_LANGUAGE") || return 1

  speech_v3_deps || return 1
  [[ -n ${DATA_STORE:-} ]] || { speech_v3_error 'DATA_STORE is not configured.'; return 1; }

  if [[ -z $SPEECH_V3_PROVIDER && -r ${STATE_FILE:-} ]]; then
    SPEECH_V3_PROVIDER=$(jq -r '[.speech, .voice, .provider] | map(select(type == "string" and length > 0)) | .[0] // empty' "$STATE_FILE")
  fi
  SPEECH_V3_PROVIDER="${SPEECH_V3_PROVIDER:-${PROVIDER:-}}"

  EV3_WORK=$(ev3_workdir audio) || { speech_v3_error 'Cannot create a private work directory.'; return 1; }
  trap 'rm -rf "$EV3_WORK"' EXIT

  speech_v3_resolve || return 1

  if [[ $SPEECH_V3_LOCAL == true ]]; then
    SPEECH_V3_MODEL="${SPEECH_V3_MODEL:-$local_whisper_model}"
  elif [[ $SPEECH_V3_LANGUAGE == auto ]]; then
    # 'auto' only travels to whisper-cli; remote endpoints auto-detect when
    # the field is absent (and some answer 400 on 'auto').
    SPEECH_V3_LANGUAGE=''
  fi

  SPEECH_V3_AUDIO="$audio"
  speech_v3_prepare_input || return 1

  if [[ $SPEECH_V3_LOCAL == true ]]; then
    if [[ $EV3_DRY_RUN == true ]]; then
      printf '{"dry_run":true,"local":true,"protocol":"local-stt"}\n'
      return 0
    fi
    speech_v3_local_run || return 1
  else
    speech_v3_send
    rc=$?
    [[ $rc -ne $EV3_DRY_STOP ]] || return 0
    [[ $rc -eq 0 ]] || {
      speech_v3_error "Transcription failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR}); no retry, no substitution."
      return 1
    }
  fi

  speech_v3_publish
)

# ── Controller (interactive shortcut, kept from v2) ─────────────────────────

voice_toggle_record() {
  local record_dir

  if [[ $VOICE_RECORD_ACTIVE == false ]]; then
    # ── STATE 1: Start recording ──────────────────────────────────────────
    record_dir="${TMPDIR:-/tmp}"

    if is_termux; then
      VOICE_RECORD_FILE="${record_dir}/voice_input.m4a"
      rm -f "$VOICE_RECORD_FILE"
      # Termux capture: mono 16kHz AAC (safety timeout 60s)
      termux-microphone-record -f "$VOICE_RECORD_FILE" -l 60 -e aac -r 16000 -c 1 -b 32 >/dev/null 2>&1
    else
      VOICE_RECORD_FILE="${record_dir}/voice_input.wav"
      rm -f "$VOICE_RECORD_FILE"
      # Desktop ALSA / Sox capture
      if command -v arecord >/dev/null 2>&1; then
        arecord -q -f S16_LE -r 16000 -c 1 "$VOICE_RECORD_FILE" >/dev/null 2>&1 &
        VOICE_RECORD_PID=$!
      elif command -v sox >/dev/null 2>&1; then
        rec -q -r 16000 -c 1 "$VOICE_RECORD_FILE" >/dev/null 2>&1 &
        VOICE_RECORD_PID=$!
      else
        echo -en "\n${CLR_B_RED}${ICON_ERROR} No recording tool found (arecord/sox).${ANSI_RESET}\n"
        return 1
      fi
    fi

    VOICE_RECORD_ACTIVE=true
    # Re-arm: next Alt+V will execute handler AND trigger accept-line (\n)
    bind '"\ev": "\C-x\C-v\n"' 2>/dev/null
    echo -e "\r\033[K${CLR_B_RED}${ICON_MIC} [Recording... press Alt+V to stop & transcribe]${ANSI_RESET}"

  else
    # ── STATE 2: Stop & Transcribe ────────────────────────────────────────
    VOICE_RECORD_ACTIVE=false
    # Disarm: revert Alt+V back to standard trigger
    bind '"\ev": "\C-x\C-v"' 2>/dev/null
    echo -e "\r\033[K${CLR_B_CYAN}${ICON_WAIT} [Transcribing audio...]${ANSI_RESET}"

    if is_termux; then
      termux-microphone-record -q >/dev/null 2>&1
    else
      [[ -n $VOICE_RECORD_PID ]] && kill -INT "$VOICE_RECORD_PID" 2>/dev/null
      wait "$VOICE_RECORD_PID" 2>/dev/null
      unset VOICE_RECORD_PID
    fi

    # Verify audio file presence and size
    if [[ -s $VOICE_RECORD_FILE ]]; then
      local transcript
      # Call STT v2 engine
      transcript=$(transcribe_audio --audio "$VOICE_RECORD_FILE" 2>/dev/null)
      # transcribe_audio --audio "$VOICE_RECORD_FILE"

      if [[ -n $transcript ]]; then
        # Clear temporary indicator line
        echo -en "\r\033[K"
        # Inject directly into Readline buffer
        READLINE_LINE="$transcript"
        READLINE_POINT=${#READLINE_LINE}
      else
        echo -en "\r\033[K${CLR_B_YELLOW}${ICON_WARNING} Empty or inaudible transcription.${ANSI_RESET}\n"
        READLINE_LINE=""
        READLINE_POINT=0
      fi
    else
      echo -en "\r\033[K${CLR_B_YELLOW}${ICON_WARNING} No audio captured.${ANSI_RESET}\n"
      READLINE_LINE=""
      READLINE_POINT=0
    fi

    rm -f "$VOICE_RECORD_FILE"
  fi
}

# ── Composition root ────────────────────────────────────────────────────────

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  SPEECH_V3_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  # shellcheck source=/dev/null
  source "$SPEECH_V3_ROOT/core.sh" || exit 1
  [[ $(type -t load_libs) == function ]] && load_libs
  transcribe_audio "$@"
fi
