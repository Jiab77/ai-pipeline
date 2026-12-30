#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# engines/common.v2.sh — Shared plumbing of the v2 media engines
# ==============================================================================
# What the media and vocal engines repeat without any protocol in it: the
# capability gate, a private work directory, a transfer whose body never
# enters a shell variable, and the publication of a validated artefact next
# to that directory. What stays in each engine is what actually differs: the
# destination allowlist, the request body and the response shape.
#
# Deliberately absent: HTTP destinations. One allowlist written for every
# engine would authorise a key on endpoints no adapter documented.
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.1.0
#
# Dependencies: core.sh (PROVIDERS_CONFIG, DATA_STORE, Tor settings),
#               lib/helpers.sh (curl_wrapper, get_infomaniak_product_id),
#               jq, curl, ffprobe, ffmpeg.
# Loading: source only, by the v2 engines.
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Same rule as the engines: a harness that sources only one of them still gets
# the project helpers, loaded once, when they are missing.
if ! declare -F curl_wrapper >/dev/null; then
  # shellcheck source=/dev/null
  source "${BASH_SOURCE[0]%/*}/../lib/helpers.sh" || return 1 2>/dev/null || exit 1
fi

# engine_v2_block_field <provider> <block> <field>
# Reads one field of a directional block (image.t2i, video.t2v, voice.tts...).
# Empty when the provider, the block or the field is absent: an absent fact is
# not a default value, and each engine decides what absence means.
engine_v2_block_field() {
  local provider="$1"
  local block="$2"
  local field="$3"

  [[ -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -r --arg p "$provider" --arg b "$block" --arg f "$field" '
    ((.[$p]) // {})
    | ((getpath($b | split("."))) // {})
    | (.[$f] // empty)
  ' "$PROVIDERS_CONFIG" 2>/dev/null
}

# engine_v2_block_models <provider> <block>
# One static model id per line. Present only for the catalogues that publish
# no modality (openai, mammouth, zai, cyberneurova); every other provider is
# discovered at call time, so this returns nothing there.
engine_v2_block_models() {
  local provider="$1"
  local block="$2"

  [[ -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -r --arg p "$provider" --arg b "$block" '
    ((.[$p]) // {})
    | ((getpath($b | split("."))) // {})
    | (.models // [])[]
  ' "$PROVIDERS_CONFIG" 2>/dev/null
}

# engine_v2_documentation <provider> <field>
# Free-form provider facts that are not part of a directional block: the chat
# `url`, the model catalogue URL, an API version.
engine_v2_documentation() {
  local provider="$1"
  local field="$2"

  [[ -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -r --arg p "$provider" --arg f "$field" '((.[$p]) // {}) | (.[$f] // empty)' \
    "$PROVIDERS_CONFIG" 2>/dev/null
}

# engine_v2_inference_model <provider> <field> <pipeline_tag>
# Picks the first model whose `pipeline_tag` matches, from a Hub-style listing
# declared in the registry (Hugging Face: `.inference`, the hf-inference
# surface). The listing is public, so the call carries NO credentials: a
# catalogue read must never be the reason a key leaves the machine. Prints the
# model id, or nothing when the listing is absent or lists no such tag — the
# caller names the failure, because only it knows the direction at stake.
engine_v2_inference_model() {
  local provider="$1"
  local field="$2"
  local tag="$3"
  local url body

  url=$(engine_v2_documentation "$provider" "$field") || return 1
  [[ -n $url ]] || return 1

  body=$(mktemp) || return 1
  if ! engine_v2_http "$url" "$body" false ''; then
    rm -f "$body"
    printf 'catalogue unreachable (HTTP %s)' "${ENGINE_V2_HTTP_CODE:-none}" >&2
    return 1
  fi
  # A rate-limited Hub answers HTML instead of an array; name that instead of
  # leaking a jq parse error to the user.
  if [[ $(head -c 1 "$body") != '[' ]]; then
    rm -f "$body"
    printf 'catalogue returned HTML, not JSON (rate limit?)' >&2
    return 1
  fi
  jq -r --arg t "$tag" '[.[] | select(.pipeline_tag == $t)][0].id // empty' "$body"
  rm -f "$body"
}

# engine_v2_capable <provider> <capability>
# The booleans are the only human capability decision: true means the provider
# is allowed for that operation and the engine resolves a real model.
engine_v2_capable() {
  local provider="$1"
  local capability="$2"

  [[ -n $provider && -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -e --arg p "$provider" --arg c "$capability" \
    'has($p) and (.[$p].default[$c] == true)' \
    "$PROVIDERS_CONFIG" >/dev/null 2>&1
}

# engine_v2_workdir <family>
# Prints a private directory under DATA_STORE/<family>. The caller owns the
# EXIT trap: the artefact must be published OUTSIDE it before the trap runs.
engine_v2_workdir() {
  local family="$1"
  local dir

  [[ -n ${DATA_STORE:-} ]] || return 1
  mkdir -p "$DATA_STORE/$family" || return 1
  dir=$(mktemp -d "$DATA_STORE/$family/$(date +%Y%m%d-%H%M%S).XXXXXX") || return 1
  printf '%s' "$dir"
}

# engine_v2_publish <work> <file> <extension>
# Moves a validated artefact next to the work directory and prints its path.
engine_v2_publish() {
  local work="$1"
  local file="$2"
  local extension="$3"
  local destination

  [[ -n $work && -n $extension && -f $file && ! -L $file ]] || return 1
  destination="${work%/*}/${work##*/}.$extension"
  mv "$file" "$destination" || return 1
  printf '%s' "$destination"
}

# engine_v2_http <url> <output> <auth> <key> [curl arguments...]
# Transport only: HTTPS, no redirect on an authenticated call, Tor when the
# pipeline enables it, response body on disk, HTTP code left in
# ENGINE_V2_HTTP_CODE. The CALLER matches <url> against its own documented
# allowlist before calling: that decision is provider-specific.
engine_v2_http() {
  local url="$1"
  local output="$2"
  local auth="$3"
  local key="$4"
  local code
  local rc
  shift 4

  # Rewrite provider url for Infomaniak
  if [[ $url == *product_id* ]]; then
    # Get user product id and cache it
    [[ -n $IFM_PID_CACHE ]] || IFM_PID_CACHE=$(get_infomaniak_product_id "$key") || return 1

    # Check product id
    [[ $IFM_PID_CACHE != null ]] || return 1

    # Rewrite URL with gathered product id
    url="${url//product_id/$IFM_PID_CACHE}"
  fi

  ENGINE_V2_HTTP_CODE=''
  [[ $url == https://* ]] || return 1

  local -a options ; options=(
    --silent --show-error
    --connect-timeout "${ENGINE_V2_CONNECT_TIMEOUT:-10}"
    --max-time "${ENGINE_V2_TIMEOUT:-180}"
    --proto '=https' --proto-redir '=https'
    --output "$output" --write-out '%{http_code}'
  )
  if [[ ${USE_TOR:-true} == true && -n ${TOR_PROXY:-} ]]; then
    options+=(--proxy "$TOR_PROXY")
  fi

  if [[ $auth == true ]]; then
    [[ -n $key ]] || return 1
    options+=(-H "Authorization: Bearer $key")
  else
    options+=(--location)
  fi

  code=$(curl_wrapper "${options[@]}" "$@" "$url")
  rc=$?
  # Read by every caller to report the failing status; not used here.
  # shellcheck disable=SC2034
  ENGINE_V2_HTTP_CODE="$code"
  [[ $rc -eq 0 ]] || return 1
  case "$code" in 2??) return 0 ;; *) return 1 ;; esac
}

# engine_v2_audio_valid <file>
engine_v2_audio_valid() {
  local file="$1"

  [[ -s $file ]] || return 1
  ffprobe -v error -select_streams a:0 \
    -show_entries stream=codec_type -of csv=p=0 "$file" 2>/dev/null | grep -qx audio
}

# engine_v2_audio_ext <file> — container extension, empty when unrecognised.
engine_v2_audio_ext() {
  local file="$1"
  local format

  format=$(ffprobe -v error -show_entries format=format_name -of csv=p=0 "$file" 2>/dev/null) || return 1
  case "$format" in
    *mp3*) printf 'mp3' ;;
    *wav*) printf 'wav' ;;
    *flac*) printf 'flac' ;;
    *ogg*|*opus*) printf 'ogg' ;;
    *aac*) printf 'aac' ;;
    *ipod*|*m4a*|*mov*|*mp4*) printf 'm4a' ;;
    *s16le*|*u16le*|*pcm*|*rawvideo*) printf 'pcm' ;;
    *) return 1 ;;
  esac
}

# engine_v2_strip_audio <input> <output> <extension>
# ffmpeg infers the muxer from the output extension, hence <extension>.
# Stream copy: the samples are untouched, the tags are gone.
engine_v2_strip_audio() {
  local input="$1"
  local output="$2"
  local extension="$3"

  [[ $extension != pcm ]] || return 1
  ffmpeg -nostdin -hide_banner -loglevel error -y -i "$input" \
    -map 0:a -map_metadata -1 -map_chapters -1 -c:a copy "$output"
}
