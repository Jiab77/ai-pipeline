#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034
# ==============================================================================
# engines/voice.v3.sh — Text-to-speech engine (config v3)
# ==============================================================================
# Synthesizes speech with the protocol declared by the provider's voice.tts
# block in config/providers.v3.json. Sourced library or standalone CLI
# (Bash 3.2+). The engine knows protocols, never providers.
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.3.1
#
# Contract:
#   generate_speech         — text -> audio file ("Audio created: <path>")
#   voice_replay_last_audio — replays the last audio (controller shortcut)
#   voice_toggle_pause      — pauses / resumes the audio (controller shortcut)
#
# Protocols (voice.tts.protocol):
#   openai-speech  JSON {model, input, voice?, response_format?} -> audio bytes
#   vercel-speech  JSON {text, outputFormat?}, model in ai-model-id -> {audio: b64}
#   mistral-speech JSON {model, input, voice_id?, response_format?} -> {audio_data: b64}
#   chat-audio     chat/completions with modalities [text, audio] and a system
#                  prompt per gender (block.prompts) -> message.audio.data (b64)
#   xai-tts        JSON {text, language, voice_id?, output_format?} -> audio bytes
#   local-tts      termux-tts-speak | espeak-ng | espeak | pico2wave
#
# Dependencies: core.sh (keyring), engines/common.v3.sh, jq, curl, file,
#               ffprobe, ffmpeg (metadata strip), base64.
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Shared plumbing, loaded once.
if ! declare -F ev3_http >/dev/null; then
  # shellcheck source=/dev/null
  source "${BASH_SOURCE[0]%/*}/common.v3.sh" || return 1 2>/dev/null || exit 1
fi

# Config
VOICE_V3_MAX_TEXT=4096                           # cap when the block sets no limits.max_text
VOICE_V3_PROTOCOLS=(
  chat-audio
  local-tts
  mistral-speech
  openai-speech
  vercel-speech
  xai-tts
)

# ── Helpers ─────────────────────────────────────────────────────────────────

voice_v3_error() { printf 'TTS: %s\n' "$*" >&2; }
voice_v3_warn() {
  if declare -F log_warn >/dev/null; then log_warn "$*"; else voice_v3_error "$*"; fi
}

voice_v3_help() {
  cat <<'EOF'
Usage: voice.v3.sh [options] [TEXT]
  --text TEXT        Text to synthesize
  --provider NAME    TTS provider, or 'local' for the offline engine
  --model ID         Model id (checked against the provider config/catalogue)
  --gender ID        male | female | neutral
  --voice ID         Provider voice id (default: voices[gender] from the config)
  --format FMT       Output format, among the block's 'formats' when declared
  --play             Play the result
  --dry-run          Print the request that would be sent, send nothing
  --help             Show this help

Resolution: --provider > VOICE_PROVIDER > state.json .voice/.provider >
PROVIDER. A provider without TTS falls back to the local engine with a
warning. The output lands in data/audio/. No paid retry, no substitution.
EOF
}

voice_v3_deps() {
  local dependency
  for dependency in jq curl file ffprobe base64; do
    command -v "$dependency" >/dev/null 2>&1 || { voice_v3_error "Missing dependency: $dependency."; return 1; }
  done
  if [[ ${VOICE_STRIP_METADATA:-true} == true ]]; then
    command -v ffmpeg >/dev/null 2>&1 || { voice_v3_error 'Missing dependency: ffmpeg.'; return 1; }
  fi
  return 0
}

# ── Resolution ──────────────────────────────────────────────────────────────

# Falls back to the provider whose voice.tts speaks local-tts.
voice_v3_use_local() {
  VOICE_V3_LOCAL=true
  VOICE_V3_PROVIDER=$(ev3_find_protocol voice.tts local-tts)
  if [[ -n $VOICE_V3_PROVIDER ]]; then
    ev3_load_block "$VOICE_V3_PROVIDER" voice.tts || EV3_BLOCK='{}'
  else
    EV3_BLOCK='{}'
  fi
  VOICE_V3_PROTOCOL=local-tts
}

voice_v3_resolve() {
  local provider="$VOICE_V3_PROVIDER"
  local requested="$VOICE_V3_MODEL"

  if [[ -z $provider || $provider == local ]]; then
    voice_v3_use_local
    return 0
  fi
  ev3_provider_exists "$provider" || { voice_v3_error "Unknown provider '$provider'."; return 1; }
  if ! ev3_capable "$provider" voice || ! ev3_load_block "$provider" voice.tts; then
    voice_v3_warn "Provider '$provider' declares no TTS; using the local engine."
    voice_v3_use_local
    return 0
  fi

  VOICE_V3_PROTOCOL=$(ev3_field protocol)
  ev3_protocol_in "$VOICE_V3_PROTOCOL" "${VOICE_V3_PROTOCOLS[@]}" || {
    voice_v3_error "Unknown TTS protocol '${VOICE_V3_PROTOCOL:-none}' for '$provider'."
    return 1
  }
  if [[ $VOICE_V3_PROTOCOL == local-tts ]]; then
    VOICE_V3_LOCAL=true
    return 0
  fi
  VOICE_V3_ENDPOINT=$(ev3_field endpoint)
  [[ $VOICE_V3_ENDPOINT == https://* ]] || { voice_v3_error "No HTTPS endpoint for '$provider' voice.tts."; return 1; }
  ev3_zdr_ok "$provider" || { voice_v3_error "ZDR is enforced and '$provider' does not declare ZDR."; return 1; }

  # xai-tts takes no model; every other protocol needs one.
  if [[ $VOICE_V3_PROTOCOL == xai-tts ]]; then
    [[ -z $requested ]] || voice_v3_warn "This protocol takes no model; ignoring '--model $requested'."
    VOICE_V3_MODEL=''
  else
    ev3_resolve_model "$provider" "$requested" || return 1
    VOICE_V3_MODEL="$EV3_MODEL"
  fi

  if [[ -z $VOICE_V3_VOICE ]]; then
    VOICE_V3_VOICE=$(ev3_field "voices.$VOICE_V3_GENDER")
    [[ -n $VOICE_V3_VOICE ]] || VOICE_V3_VOICE=$(ev3_field voices.neutral)
  fi

  if [[ -n $VOICE_V3_FORMAT ]]; then
    if ev3_field_is_list formats && ! ev3_field_has formats "$VOICE_V3_FORMAT"; then
      voice_v3_error "Format '$VOICE_V3_FORMAT' is not offered by '$provider' ($(ev3_field formats))."
      return 1
    fi
  else
    VOICE_V3_FORMAT=$(ev3_field format_default)
  fi

  ev3_key "$provider" || return 1
  VOICE_V3_LOCAL=false
}

# ── Local engine ────────────────────────────────────────────────────────────

voice_v3_local_probe() {
  if command -v termux-tts-speak >/dev/null 2>&1; then VOICE_V3_BACKEND=termux-tts-speak
  elif command -v espeak-ng >/dev/null 2>&1; then VOICE_V3_BACKEND=espeak-ng
  elif command -v espeak >/dev/null 2>&1; then VOICE_V3_BACKEND=espeak
  elif command -v pico2wave >/dev/null 2>&1; then VOICE_V3_BACKEND=pico2wave
  else
    voice_v3_error 'No local TTS engine found (tried: termux-tts-speak, espeak-ng, espeak, pico2wave).'
    return 1
  fi
  return 0
}

# No --voice: the spoken language picks the espeak voice, plus the gender
# variant from the local block (e.g. +m3, +f2). pico2wave selects by locale.
voice_v3_local_voice() {
  local language variant

  [[ -z $VOICE_V3_VOICE && $VOICE_V3_BACKEND != pico2wave ]] || return 0
  language=$(ev3_language) || return 1
  if [[ $language == auto ]]; then
    voice_v3_warn 'No audio language: neither LANG nor /lang gave one; the local engine keeps its own default voice.'
    return 0
  fi
  variant=''
  if [[ $VOICE_V3_BACKEND == espeak* ]]; then
    variant=$(ev3_field "voices.$VOICE_V3_GENDER")
  fi
  VOICE_V3_VOICE="${language}${variant}"
}

voice_v3_local_run() {
  local output="$EV3_WORK/local.wav"

  case "$VOICE_V3_BACKEND" in
    termux-tts-speak)
      local -a arguments ; arguments=(-s MUSIC)
      [[ -z $VOICE_V3_VOICE ]] || arguments+=(-l "$VOICE_V3_VOICE")
      termux-tts-speak "${arguments[@]}" < "$EV3_WORK/text" || {
        voice_v3_error "Local synthesis failed ($VOICE_V3_BACKEND)."
        return 1
      }
      # termux speaks directly: publish an empty, valid WAV (24 kHz mono 16-bit).
      ev3_wav_header 24000 1 16 0 > "$output" || return 1
      mv "$output" "$EV3_WORK/response" || return 1
      return 0
    ;;
    espeak-ng|espeak)
      local -a arguments ; arguments=()
      [[ -z $VOICE_V3_VOICE ]] || arguments+=(-v "$VOICE_V3_VOICE")
      # Text on stdin: it can be long and must not reach argv.
      "$VOICE_V3_BACKEND" "${arguments[@]}" -w "$output" < "$EV3_WORK/text" >/dev/null 2>&1 || {
        voice_v3_error "Local synthesis failed ($VOICE_V3_BACKEND)."
        return 1
      }
    ;;
    pico2wave)
      pico2wave -w "$output" "$(<"$EV3_WORK/text")" >/dev/null 2>&1 || {
        voice_v3_error "Local synthesis failed ($VOICE_V3_BACKEND)."
        return 1
      }
    ;;
  esac

  mv "$output" "$EV3_WORK/response" || return 1
  ev3_audio_valid "$EV3_WORK/response" || {
    voice_v3_error 'Local synthesis produced no readable audio.'
    return 1
  }
}

# ── Remote request ──────────────────────────────────────────────────────────

voice_v3_build_request() {
  local rc
  local request="$EV3_WORK/request.json"
  local params prompt language

  params=$(jq -c '.params // {}' <<< "$EV3_BLOCK")

  case "$VOICE_V3_PROTOCOL" in
    openai-speech)
      jq -n \
        --arg model "$VOICE_V3_MODEL" \
        --rawfile input "$EV3_WORK/text" \
        --arg voice "$VOICE_V3_VOICE" \
        --arg format "$VOICE_V3_FORMAT" \
        --argjson params "$params" '
        {model: $model, input: $input}
        + (if $voice != "" then {voice: $voice} else {} end)
        + (if $format != "" then {response_format: $format} else {} end)
        + $params
      ' > "$request"
    ;;
    mistral-speech)
      jq -n \
        --arg model "$VOICE_V3_MODEL" \
        --rawfile input "$EV3_WORK/text" \
        --arg voice "$VOICE_V3_VOICE" \
        --arg format "$VOICE_V3_FORMAT" \
        --argjson params "$params" '
        {model: $model, input: $input}
        + (if $voice != "" then {voice_id: $voice} else {} end)
        + (if $format != "" then {response_format: $format} else {} end)
        + $params
      ' > "$request"
    ;;
    vercel-speech)
      jq -n \
        --rawfile text "$EV3_WORK/text" \
        --arg voice "$VOICE_V3_VOICE" \
        --arg format "$VOICE_V3_FORMAT" \
        --argjson params "$params" '
        {text: $text}
        + (if $voice != "" then {voice: $voice} else {} end)
        + (if $format != "" then {outputFormat: $format} else {} end)
        + $params
      ' > "$request"
    ;;
    chat-audio)
      prompt=$(ev3_field "prompts.$VOICE_V3_GENDER")
      [[ -n $prompt ]] || prompt=$(ev3_field prompts.neutral)
      [[ -n $prompt ]] || { voice_v3_error 'chat-audio needs block.prompts (per gender).'; return 1; }
      [[ -n $VOICE_V3_FORMAT ]] || { voice_v3_error 'chat-audio needs a format (block.format_default).'; return 1; }
      jq -n \
        --arg model "$VOICE_V3_MODEL" \
        --rawfile input "$EV3_WORK/text" \
        --arg voice "$VOICE_V3_VOICE" \
        --arg format "$VOICE_V3_FORMAT" \
        --arg prompt "$prompt" \
        --argjson params "$params" '
        {
          model: $model,
          modalities: ["text", "audio"],
          audio: ({format: $format} + (if $voice != "" then {voice: $voice} else {} end)),
          messages: [
            {role: "system", content: $prompt},
            {role: "user", content: [{type: "text", text: $input}]}
          ]
        }
        + $params
      ' > "$request"
    ;;
    xai-tts)
      language=$(ev3_language) || return 1
      jq -n \
        --rawfile text "$EV3_WORK/text" \
        --arg language "$language" \
        --arg voice "$VOICE_V3_VOICE" \
        --arg format "$VOICE_V3_FORMAT" \
        --argjson params "$params" '
        {text: $text, language: $language}
        + (if $voice != "" then {voice_id: $voice} else {} end)
        + (if $format != "" then {output_format: {codec: $format}} else {} end)
        + $params
      ' > "$request"
    ;;
  esac
  rc=$?
  return "$rc"
}

# Decodes a base64 audio field, wrapping headerless PCM into WAV when needed.
voice_v3_decode_b64() {
  local response="$1"
  local path="$2"

  jq -er "$path | select(type == \"string\" and length > 0)" "$response" \
    | b64d > "$EV3_WORK/audio.raw" || {
    voice_v3_error 'The response carries no base64 audio.'
    return 1
  }
  voice_v3_finish_raw "$EV3_WORK/audio.raw"
}

# Headerless PCM (format pcm/pcm16 with a block.pcm description) gets a WAV header.
voice_v3_finish_raw() {
  local raw="$1"

  case "$VOICE_V3_FORMAT" in
    pcm|pcm16)
      if [[ -n $(ev3_field pcm) ]]; then
        ev3_wrap_pcm "$raw" "$EV3_WORK/response" || return 1
        rm -f -- "$raw"
        return 0
      fi
    ;;
  esac
  mv -- "$raw" "$EV3_WORK/response"
}

voice_v3_send() {
  local response="$EV3_WORK/http.out"
  local rc
  local -a args ; args=(-H 'Content-Type: application/json')

  ev3_header_args args
  [[ $VOICE_V3_PROTOCOL != vercel-speech ]] || args+=(-H "ai-model-id: $VOICE_V3_MODEL")
  args+=(--data-binary "@$EV3_WORK/request.json")

  ev3_http "$VOICE_V3_PROVIDER" "$VOICE_V3_ENDPOINT" "$response" true "${args[@]}"
  rc=$?
  [[ $rc -ne $EV3_DRY_STOP ]] || return "$rc"
  [[ $rc -eq 0 ]] || {
    voice_v3_error "Synthesis failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR}); no retry, no substitution."
    return 1
  }

  case "$VOICE_V3_PROTOCOL" in
    openai-speech|xai-tts) voice_v3_finish_raw "$response" ;;
    vercel-speech)         voice_v3_decode_b64 "$response" '.audio' ;;
    mistral-speech)        voice_v3_decode_b64 "$response" '.audio_data' ;;
    chat-audio)            voice_v3_decode_b64 "$response" '.choices[0].message.audio.data' ;;
  esac
  rc=$?
  return "$rc"
}

# ── Publication ─────────────────────────────────────────────────────────────

voice_v3_publish() {
  local response="$EV3_WORK/response"
  local extension destination

  ev3_audio_valid "$response" || { voice_v3_error 'Response is not a readable audio stream.'; return 1; }
  extension=$(ev3_audio_ext "$response") || {
    voice_v3_error 'Unrecognised audio container (headerless PCM needs block.pcm); nothing published.'
    return 1
  }

  if [[ ${VOICE_STRIP_METADATA:-true} == true ]]; then
    ev3_strip_audio "$response" "$EV3_WORK/clean.$extension" || {
      voice_v3_error 'Metadata stripping failed; nothing published.'
      return 1
    }
    ev3_audio_valid "$EV3_WORK/clean.$extension" || {
      voice_v3_error 'Metadata stripping broke the audio; nothing published.'
      return 1
    }
    mv "$EV3_WORK/clean.$extension" "$EV3_WORK/output.$extension" || return 1
  else
    mv "$response" "$EV3_WORK/output.$extension" || return 1
  fi

  destination=$(ev3_publish "$EV3_WORK" "$EV3_WORK/output.$extension" "$extension") || return 1
  printf '%s' "$destination"
}

voice_v3_play() {
  local file="$1"
  local ext="${file##*.}"
  local player
  local -a ladder

  if [[ $ext == [Ww][Aa][Vv] ]]; then
    ladder=(termux-media-player aplay paplay ffplay mpv afplay)
  else
    ladder=(termux-media-player ffplay mpv afplay)
  fi

  for player in "${ladder[@]}"; do
    command -v "$player" >/dev/null 2>&1 || continue
    case "$player" in
      termux-media-player) termux-media-player play "$file"    >/dev/null 2>&1 && return 0 ;;
      aplay)  aplay -q "$file"                                 >/dev/null 2>&1 && return 0 ;;
      paplay) paplay "$file"                                   >/dev/null 2>&1 && return 0 ;;
      ffplay) ffplay -autoexit -loglevel quiet -nodisp "$file" >/dev/null 2>&1 && return 0 ;;
      mpv)    mpv --no-video --really-quiet "$file"            >/dev/null 2>&1 && return 0 ;;
      afplay) afplay "$file"                                   >/dev/null 2>&1 && return 0 ;;
    esac
  done

  voice_v3_warn 'Playback failed (no usable player, or the device refused); the audio file remains available.'
  return 0
}

# Is a sound playing or paused? Its process group goes to VOICE_V3_GROUP.
voice_v3_active() {
  VOICE_V3_GROUP=''
  [[ -r ${TMPDIR:-/tmp}/voice.pid ]] && read -r VOICE_V3_GROUP < "${TMPDIR:-/tmp}/voice.pid"
  [[ $VOICE_V3_GROUP =~ ^[0-9]+$ ]] && kill -0 -- "-$VOICE_V3_GROUP" 2>/dev/null
}

voice_v3_paused() { [[ $(ps -o stat= -p "$VOICE_V3_GROUP" 2>/dev/null) == T* ]]; }

# TERM first: a paused group only receives it once awake.
voice_v3_stop() { kill -TERM -- "-$VOICE_V3_GROUP" 2>/dev/null; kill -CONT -- "-$VOICE_V3_GROUP" 2>/dev/null; }

# Plays a file in the background. 'set -m' gives it its own process group: the player
# and the function trying them one by one are paused and stopped together.
voice_v3_start() {
  voice_v3_active && voice_v3_stop    # A new sound takes the place of the previous one
  (
    set -m
    voice_v3_play "$1" </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$!" > "${TMPDIR:-/tmp}/voice.pid"
  )
}

# ── Entry point ─────────────────────────────────────────────────────────────

generate_speech() (
  set -o pipefail
  umask 077

  local text='' play=false destination limit rc
  local VOICE_V3_PROVIDER="${VOICE_PROVIDER:-}"
  local VOICE_V3_MODEL='' VOICE_V3_VOICE='' VOICE_V3_FORMAT='' VOICE_V3_GENDER=''
  local VOICE_V3_PROTOCOL='' VOICE_V3_ENDPOINT='' VOICE_V3_LOCAL=false VOICE_V3_BACKEND=''
  local EV3_WORK='' EV3_DRY_RUN=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h) voice_v3_help; return 0 ;;
      --text|--prompt|--provider|--model|--voice|--format|--gender)
        [[ $# -ge 2 && -n $2 ]] || { voice_v3_error "Missing value for $1."; return 1; }
        case "$1" in
          --text|--prompt) text="$2" ;;
          --provider)      VOICE_V3_PROVIDER="$2" ;;
          --model)         VOICE_V3_MODEL="$2" ;;
          --voice)         VOICE_V3_VOICE="$2" ;;
          --format)        VOICE_V3_FORMAT="$2" ;;
          --gender)        VOICE_V3_GENDER="$2" ;;
        esac
        shift 2
      ;;
      --play) play=true; shift ;;
      --dry-run) EV3_DRY_RUN=true; shift ;;
      --*) voice_v3_error "Unknown option: $1"; return 1 ;;
      *)
        [[ -z $text ]] || { voice_v3_error 'Quote the text as one argument.'; return 1; }
        text="$1"
        shift
      ;;
    esac
  done

  VOICE_V3_GENDER=$(ev3_lower "${VOICE_V3_GENDER:-${AI_GENDER:-neutral}}")
  case "$VOICE_V3_GENDER" in
    male|female|neutral) ;;
    *) voice_v3_error "Invalid gender '$VOICE_V3_GENDER' (male|female|neutral)."; return 1 ;;
  esac
  voice_v3_deps || return 1
  [[ -n ${DATA_STORE:-} ]] || { voice_v3_error 'DATA_STORE is not configured.'; return 1; }

  if [[ -z $VOICE_V3_PROVIDER && -r ${STATE_FILE:-} ]]; then
    VOICE_V3_PROVIDER=$(jq -r '[.voice, .provider] | map(select(type == "string" and length > 0)) | .[0] // empty' "$STATE_FILE")
  fi
  VOICE_V3_PROVIDER="${VOICE_V3_PROVIDER:-${PROVIDER:-}}"
  # Expanded at call time: AI_NAME is only set once core.sh is loaded.
  text="${text:-Hello, this is $AI_NAME.}"

  EV3_WORK=$(ev3_workdir audio) || { voice_v3_error 'Cannot create a private work directory.'; return 1; }
  trap 'rm -rf "$EV3_WORK"' EXIT

  voice_v3_resolve || return 1

  # Checked before any request: an oversized text must never cost a call.
  limit=$(ev3_field limits.max_text)
  limit="${limit:-$VOICE_V3_MAX_TEXT}"
  (( ${#text} <= limit )) || { voice_v3_error "Text exceeds the ${limit}-character cap."; return 1; }
  printf '%s' "$text" > "$EV3_WORK/text" || return 1

  if [[ $VOICE_V3_LOCAL == true ]]; then
    [[ -z $VOICE_V3_FORMAT ]] || voice_v3_warn "The local engine synthesizes WAV only; ignoring '--format $VOICE_V3_FORMAT'."
    [[ -z $VOICE_V3_MODEL ]] || voice_v3_warn "The local engine has no model selection; ignoring '--model $VOICE_V3_MODEL'."
    VOICE_V3_FORMAT=''
    if [[ $EV3_DRY_RUN == true ]]; then
      printf '{"dry_run":true,"local":true,"protocol":"local-tts"}\n'
      return 0
    fi
    voice_v3_local_probe || return 1
    voice_v3_local_voice || return 1
    voice_v3_local_run || return 1
  else
    voice_v3_build_request || return 1
    voice_v3_send
    rc=$?
    [[ $rc -ne $EV3_DRY_STOP ]] || return 0
    [[ $rc -eq 0 ]] || return 1
  fi

  destination=$(voice_v3_publish) || return 1
  printf '%s' "$destination" > "$DATA_STORE/audio/.last_audio" 2>/dev/null || :
  printf 'Audio created: %s\n' "$destination"

  if [[ $play == true ]]; then
    voice_v3_start "$destination"
  fi
  return 0
)

# ── Controller (interactive shortcut, kept from v2) ─────────────────────────

voice_replay_last_audio() {
  local last_audio=""
  local store="${DATA_STORE:-data}"

  # One sound at a time
  if voice_v3_active; then
    if voice_v3_paused; then
      echo -e "\r\033[K${CLR_B_YELLOW}${ICON_SPEAKER} [Audio paused... press Alt+K to resume]${ANSI_RESET}"
    else
      echo -e "\r\033[K${CLR_B_YELLOW}${ICON_SPEAKER} [Audio already playing]${ANSI_RESET}"
    fi
    sleep 0.7
    return 0
  fi

  # Replay last created audio file
  if [[ -r "${store}/audio/.last_audio" ]]; then
    last_audio=$(<"${store}/audio/.last_audio")
  fi

  # Security fallback: take the most recent file if pointer is missing
  if [[ -z $last_audio || ! -r $last_audio ]]; then
    last_audio=$(find "${store}/audio" -maxdepth 1 -type f \( -name "*.wav" -o -name "*.mp3" -o -name "*.m4a" -o -name "*.ogg" \) 2>/dev/null | sort -r | head -n1)
  fi

  # Replay last created audio file discovered from previous step
  if [[ -n $last_audio && -r $last_audio ]]; then
    voice_v3_start "$last_audio"
    echo -e "\r\033[K${CLR_B_CYAN}${ICON_SPEAKER} [Replaying audio...]${ANSI_RESET}"
    sleep 0.7
  else
    echo -e "\r\033[K${CLR_B_YELLOW}${ICON_WARNING} [Nothing to replay]${ANSI_RESET}"
    sleep 0.7
  fi
}

voice_toggle_pause() {
  if ! voice_v3_active; then
    echo -e "\r\033[K${CLR_B_YELLOW}${ICON_WARNING} [Nothing playing]${ANSI_RESET}"
  elif voice_v3_paused; then
    kill -CONT -- "-$VOICE_V3_GROUP"
    echo -e "\r\033[K${CLR_B_CYAN}${ICON_SPEAKER} [Audio resumed]${ANSI_RESET}"
  else
    kill -STOP -- "-$VOICE_V3_GROUP"
    echo -e "\r\033[K${CLR_B_CYAN}${ICON_SPEAKER} [Audio paused... press Alt+K to resume]${ANSI_RESET}"
  fi
  sleep 0.7
}

# On exit: nobody could resume a paused sound.
voice_stop_paused() { voice_v3_active && voice_v3_paused && voice_v3_stop; }

# ── Composition root ────────────────────────────────────────────────────────

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  VOICE_V3_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  # shellcheck source=/dev/null
  source "$VOICE_V3_ROOT/core.sh" || exit 1
  [[ $(type -t load_libs) == function ]] && load_libs
  generate_speech "$@"
fi
