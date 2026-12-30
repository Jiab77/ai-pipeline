#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tests/engines-v3/run-all.sh — offline test suite for the v3 media engines
# ==============================================================================
# Sections: lint, wav, tor, acme (fictitious provider), matrix (every provider
# x capability against a fake curl). No network, no paid call. The engines run
# in a sandbox root (symlinks to the repo, private data/), so data/ and
# data/audio/.last_audio are never touched. The matrix needs the key chest
# (keys/) exactly like the pipeline; keys are never printed.
#
# Usage: tests/engines-v3/run-all.sh [section...]   (default: all)
#        EV3T_KEEP=1 keeps the work directory for inspection.
#
# Author: Jiab77
# Collaborator: Claude
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Config
EV3T_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EV3T_REPO="$(cd "$EV3T_DIR/../.." && pwd)"
EV3T_PASS=0
EV3T_FAIL=0

# ── Helpers ─────────────────────────────────────────────────────────────────

pass() { EV3T_PASS=$((EV3T_PASS + 1)); printf '  \033[32mPASS\033[0m %s\n' "$*"; }
fail() { EV3T_FAIL=$((EV3T_FAIL + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$*"; }
section() { printf '\n== %s\n' "$*"; }

check() {
  local label="$1"
  shift
  if "$@"; then pass "$label"; else fail "$label"; fi
  return 0
}

# Sandbox root: every repo entry symlinked except data/, which is private.
make_sandbox() {
  local entry

  EV3T_WORK=$(mktemp -d "${TMPDIR:-/tmp}/ev3-tests.XXXXXX") || return 1
  EV3T_ROOT="$EV3T_WORK/root"
  EV3T_FX="$EV3T_WORK/fx"
  mkdir -p "$EV3T_ROOT/data/audio" "$EV3T_ROOT/data/images" "$EV3T_ROOT/data/videos" "$EV3T_FX" "$EV3T_WORK/out" || return 1
  for entry in "$EV3T_REPO"/* "$EV3T_REPO"/.[!.]*; do
    [[ -e $entry && ${entry##*/} != data && ${entry##*/} != .git ]] || continue
    ln -s "$entry" "$EV3T_ROOT/${entry##*/}" || return 1
  done
  export AIDE_ROOT="$EV3T_ROOT"
  export ENGINE_VERSION=.v3
  export VIDEO_POLL_INTERVAL=0
  return 0
}

# Fixtures are generated, never stored in git.
make_fixtures() {
  local ff=(ffmpeg -nostdin -hide_banner -loglevel error -y)

  "${ff[@]}" -f lavfi -i 'sine=frequency=440:duration=0.3' -ar 24000 -ac 1 "$EV3T_FX/tone.wav" || return 1
  "${ff[@]}" -i "$EV3T_FX/tone.wav" -f s16le "$EV3T_FX/tone.pcm" || return 1
  "${ff[@]}" -i "$EV3T_FX/tone.wav" "$EV3T_FX/tone.mp3" 2>/dev/null || cp "$EV3T_FX/tone.wav" "$EV3T_FX/tone.mp3"
  "${ff[@]}" -f lavfi -i 'color=c=red:s=64x64' -frames:v 1 "$EV3T_FX/img.png" || return 1
  "${ff[@]}" -f lavfi -i 'testsrc=duration=1:size=64x64:rate=10' -pix_fmt yuv420p "$EV3T_FX/clip.mp4" 2>/dev/null \
    || "${ff[@]}" -f lavfi -i 'testsrc=duration=1:size=64x64:rate=10' -c:v mpeg4 "$EV3T_FX/clip.mp4" || return 1
  return 0
}

cleanup() {
  if [[ ${EV3T_KEEP:-0} == 1 ]]; then
    printf '\nWork directory kept: %s\n' "$EV3T_WORK"
  else
    rm -rf -- "$EV3T_WORK"
  fi
  return 0
}

# ── Sections ────────────────────────────────────────────────────────────────

test_lint() {
  local file names urls

  section 'lint (done criterion 1: no provider name, no URL in the engines)'
  for file in "$EV3T_REPO"/engines/*.v3.sh; do
    check "bash -n ${file##*/}" bash -n "$file"
    # shellcheck disable=SC2016  # literal pattern
    check "debug switch in ${file##*/}" grep -q '^\[\[ -e \$HOME/\.debug \]\] && set -x' "$file"
  done
  if command -v shellcheck >/dev/null 2>&1; then
    check 'shellcheck engines/*.v3.sh' shellcheck -x "$EV3T_REPO"/engines/*.v3.sh
  else
    printf '  SKIP shellcheck (not installed)\n'
  fi
  # "local" is also a Bash keyword: its provider block is found by protocol (local-*).
  names=$(jq -r 'keys - ["local"] | join("|")' "$EV3T_REPO/config/providers.v3.json")
  # Code lines only; protocol names such as "venice-queue" are protocols, not providers.
  if grep -nE "\\b($names)\\b" "$EV3T_REPO"/engines/*.v3.sh | grep -vE '^[^:]+:[0-9]+:\s*#' \
       | grep -vE "\\b($names)-[a-z]" >/dev/null; then
    fail 'no provider name in engine code'
  else
    pass 'no provider name in engine code'
  fi
  urls=$(grep -nE 'https://[a-z]' "$EV3T_REPO"/engines/*.v3.sh | grep -vE '^[^:]+:[0-9]+:\s*#' || true)
  check 'no URL in engine code' test -z "$urls"
  return 0
}

test_wav() {
  local ours="$EV3T_WORK/ours.wav" ref="$EV3T_WORK/ref.wav"

  section 'wav (printf header vs ffmpeg)'
  bash -c '
    source "$1/engines/common.v3.sh"
    EV3_BLOCK="{\"pcm\":{\"sample_rate\":24000,\"channels\":1,\"bits\":16}}"
    ev3_wrap_pcm "$2" "$3"
  ' _ "$EV3T_REPO" "$EV3T_FX/tone.pcm" "$ours" >/dev/null 2>&1
  ffmpeg -nostdin -loglevel error -y -f s16le -ar 24000 -ac 1 -i "$EV3T_FX/tone.pcm" \
    -map_metadata -1 -fflags +bitexact -flags:a +bitexact "$ref"
  check 'WAV header and data identical to ffmpeg' cmp -s "$ours" "$ref"
  return 0
}

test_tor() {
  local result

  section 'tor (USE_TOR master switch + provider "tor" field)'
  result=$(bash -c '
    source "$1/engines/common.v3.sh"
    PROVIDERS_CONFIG="$1/config/providers.v3.json"
    TOR_PROXY=socks5h://127.0.0.1:9350
    for u in true false; do
      for p in venice groq liquid infomaniak; do
        USE_TOR=$u ev3_use_tor "$p" 2>/dev/null; printf "%s:%s:%s " "$u" "$p" "$?"
      done
    done
    PROVIDERS_CONFIG=<(printf "{\"x\":{}}") ; USE_TOR=true ev3_use_tor x 2>/dev/null; printf "missing:%s " "$?"
    TOR_PROXY="" ; PROVIDERS_CONFIG="$1/config/providers.v3.json"; USE_TOR=true ev3_use_tor venice 2>/dev/null; printf "noproxy:%s" "$?"
  ' _ "$EV3T_REPO" 2>/dev/null)
  check 'engines: venice proxied, tor:false direct, USE_TOR=false direct, missing field and missing proxy refused' \
    test "$result" = 'true:venice:0 true:groq:1 true:liquid:1 true:infomaniak:1 false:venice:1 false:groq:1 false:liquid:1 false:infomaniak:1 missing:2 noproxy:2'
  result=$(AIDE_ROOT="$EV3T_ROOT" bash -c '
    source "$1/core.sh" >/dev/null 2>&1
    for u in true false; do
      for p in venice groq; do USE_TOR=$u; provider_uses_tor "$p"; printf "%s:%s:%s " "$u" "$p" "$?"; done
    done
    USE_TOR=false; bash -c "printf child:%s \"\$USE_TOR\""
  ' _ "$EV3T_ROOT" 2>/dev/null)
  check 'core: provider_uses_tor follows both switches; USE_TOR reaches child processes' \
    test "$result" = 'true:venice:0 true:groq:1 false:venice:1 false:groq:1 child:false'
  return 0
}

test_acme() {
  local config="$EV3T_WORK/providers.acme.json" out

  section 'acme (done criterion 2: a new provider is config only)'
  jq '. + {acme: {name: "ACME AI (fictitious)", status: "experimental", auth: true, tor: false,
    protocol: "openai-chat", url: "https://api.acme.example/v1/chat/completions",
    default: {memory: "index", model: "acme-chat", vision: false, image: true, edit: true, video: true, voice: true, speech: true, zdr: true},
    voice: {tts: {protocol: "openai-speech", endpoint: "https://api.acme.example/v1/audio/speech", default: "acme-tts", models: ["acme-tts"],
                  voices: {female: "luna", neutral: "sol"}, formats: ["mp3", "wav"], format_default: "mp3"},
            stt: {protocol: "chat-input-audio", endpoint: "https://api.acme.example/v1/chat/completions", default: "acme-asr", models: ["acme-asr"],
                  prompt: "Transcribe this audio."}},
    image: {t2i: {protocol: "openai-images", endpoint: "https://api.acme.example/v1/images/generations", default: "acme-img", models: ["acme-img"],
                  options: ["size", "ratio"], params: {n: 1}},
            i2i: {protocol: "json-images-edit", endpoint: "https://api.acme.example/v1/images/edits", default: "acme-img", models: ["acme-img"]}},
    video: {t2v: {protocol: "zai-async", endpoint: "https://api.acme.example/v1/videos", status: "https://api.acme.example/v1/videos/status",
                  default: "acme-vid", models: ["acme-vid"], durations: [5, 10], fps: [24]}}}}' \
    "$EV3T_REPO/config/providers.v3.json" > "$config"

  acme() {
    local engine="$1"
    shift
    PROVIDERS_CONFIG="$config" timeout 60 bash "$EV3T_ROOT/engines/$engine.v3.sh" "$@" --provider acme --dry-run 2>/dev/null
  }
  out=$(acme voice --gender female --text Bonjour | jq -c '.body')
  check 'tts request' test "$out" = '{"model":"acme-tts","input":"Bonjour","voice":"luna","response_format":"mp3"}'
  out=$(acme speech --audio "$EV3T_FX/tone.wav" | jq -r '.url')
  check 'stt request' test "$out" = 'https://api.acme.example/v1/chat/completions'
  out=$(acme image --prompt cube --ratio 16:9 | jq -c '.body')
  check 't2i request' test "$out" = '{"model":"acme-img","prompt":"cube","aspect_ratio":"16:9","n":1}'
  out=$(acme image edit --prompt blue --image "$EV3T_FX/img.png" | jq -r '.body.image.url[0:22]')
  check 'i2i request' test "$out" = 'data:image/png;base64,'
  out=$(acme video --prompt cube --duration 10 | jq -c '.body')
  check 't2v request' test "$out" = '{"model":"acme-vid","prompt":"cube","duration":10,"fps":24}'
  out=$(PROVIDERS_CONFIG="$config" timeout 60 bash "$EV3T_ROOT/engines/video.v3.sh" --provider acme --prompt cube --duration 7 --dry-run 2>&1 >/dev/null | grep '^Video:')
  check 'unsupported duration refused before sending' test -n "$out"

  # mistral-speech: JSON body with voice_id, base64 audio in 'audio_data'. No key
  # (auth false), so the whole cycle runs against the fake curl.
  jq '. + {acmevox: {name: "ACME Voice (fictitious)", status: "experimental", auth: false, tor: false,
    protocol: "openai-chat", url: "https://api.acme.example/v1/chat/completions",
    default: {memory: "index", model: "acme-chat", vision: false, image: false, edit: false, video: false, voice: true, speech: false, zdr: true},
    voice: {tts: {protocol: "mistral-speech", endpoint: "https://api.acme.example/v1/audio/speech-json", default: "acme-tts", models: ["acme-tts"],
                  voices: {male: "voice_1", female: "voice_2"}, formats: ["mp3", "wav"], format_default: "mp3"}}}}' \
    "$config" > "$config.vox"
  out=$(PROVIDERS_CONFIG="$config.vox" timeout 60 bash "$EV3T_ROOT/engines/voice.v3.sh" --provider acmevox --gender female --text Bonjour --dry-run 2>/dev/null | jq -c '.body')
  check 'mistral-speech request' test "$out" = '{"model":"acme-tts","input":"Bonjour","voice_id":"voice_2","response_format":"mp3"}'
  out=$(
    # shellcheck source=/dev/null
    source "$EV3T_DIR/fakecurl.sh"
    export -f curl
    export EV3T_FX EV3T_LOG="$EV3T_WORK/out/acmevox.jsonl"
    PROVIDERS_CONFIG="$config.vox" timeout 60 bash "$EV3T_ROOT/engines/voice.v3.sh" --provider acmevox --text Bonjour 2>/dev/null < /dev/null
  )
  out=$(sed -n 's/^Audio created: //p' <<< "$out")
  check 'mistral-speech audio_data decoded and published' test -s "$out"
  return 0
}

# matrix_args <cap> — engine and arguments for one capability.
matrix_args() {
  case "$1" in
    tts) EV3T_ENGINE=voice;  EV3T_ARGS=(--text 'Bonjour, ceci est un test.') ;;
    stt) EV3T_ENGINE=speech; EV3T_ARGS=(--audio "$EV3T_FX/tone.wav" --language fr) ;;
    t2i) EV3T_ENGINE=image;  EV3T_ARGS=(--prompt 'a red cube') ;;
    i2i) EV3T_ENGINE=image;  EV3T_ARGS=(edit --prompt 'make it blue' --image "$EV3T_FX/img.png") ;;
    t2v) EV3T_ENGINE=video;  EV3T_ARGS=(--prompt 'a red cube spinning') ;;
    i2v) EV3T_ENGINE=video;  EV3T_ARGS=(--prompt 'make it spin' --image "$EV3T_FX/img.png") ;;
    v2v) EV3T_ENGINE=video;  EV3T_ARGS=(--prompt 'make it blue' --video "$EV3T_FX/clip.mp4") ;;
    *) return 1 ;;
  esac
  return 0
}

test_matrix() {
  local provider cap expected token label rc tor_cfg bad dry
  local -a envs extra

  section 'matrix (every provider x capability, fake curl)'
  # shellcheck source=/dev/null
  source "$EV3T_DIR/fakecurl.sh"
  export -f curl
  export EV3T_FX

  while read -r provider cap expected rest; do
    [[ -n $provider && $provider != \#* ]] || continue
    envs=() ; extra=()
    local in_extra=false
    for token in $rest; do
      if [[ $token == -- ]]; then in_extra=true; continue; fi
      if [[ $in_extra == true ]]; then extra+=("${token/EV3T_FX/$EV3T_FX}"); else envs+=("$token"); fi
    done
    matrix_args "$cap" || { fail "$provider $cap: unknown capability"; continue; }
    # A later --image replaces the default one (vercel accepts HTTPS only).
    if [[ " ${extra[*]} " == *' --image '* && $cap == i2v ]]; then EV3T_ARGS=(--prompt 'make it spin'); fi
    label="$provider-$cap${extra[*]:+-x}"
    label="${label// /}"
    export EV3T_LOG="$EV3T_WORK/out/$label.jsonl"
    : > "$EV3T_LOG"
    env "${envs[@]}" timeout 90 bash "$EV3T_ROOT/engines/$EV3T_ENGINE.v3.sh" "${EV3T_ARGS[@]}" --provider "$provider" "${extra[@]}" \
      > "$EV3T_WORK/out/$label.stdout" 2> "$EV3T_WORK/out/$label.stderr" < /dev/null
    rc=$?
    if [[ $rc -ne $expected ]]; then
      fail "$provider $cap ${extra[*]}: rc=$rc (expected $expected) — $(grep -vE '^\++ |^\+ |/dev/tty' "$EV3T_WORK/out/$label.stderr" | grep -v '^\s*$' | tail -1 | cut -c1-120)"
      continue
    fi
    dry=false
    [[ " ${extra[*]} " != *' --dry-run '* ]] || dry=true
    if [[ $expected -eq 0 && $dry == false ]]; then
      if [[ ! -s $EV3T_LOG ]]; then
        fail "$provider $cap: no request recorded"
        continue
      fi
      tor_cfg=$(jq -r --arg p "$provider" '.[$p].tor' "$EV3T_REPO/config/providers.v3.json")
      bad=$(jq -r --argjson t "$tor_cfg" 'select(.tor != $t) | .url' "$EV3T_LOG" | head -1)
      if [[ -n $bad ]]; then
        fail "$provider $cap: Tor routing differs from tor:$tor_cfg for $bad"
        continue
      fi
    fi
    pass "$provider $cap ${extra[*]} (rc=$rc, requests=$(wc -l < "$EV3T_LOG" | tr -d ' '))"
  done < "$EV3T_DIR/matrix.txt"
  return 0
}

# ── Composition root ────────────────────────────────────────────────────────

main() {
  local -a sections ; sections=("$@")
  local name

  [[ ${#sections[@]} -gt 0 ]] || sections=(lint wav tor acme matrix)
  make_sandbox || { printf 'Cannot create the sandbox.\n' >&2; return 1; }
  trap cleanup EXIT
  make_fixtures || { printf 'Cannot generate fixtures (ffmpeg).\n' >&2; return 1; }
  for name in "${sections[@]}"; do
    case "$name" in
      lint|wav|tor|acme|matrix) "test_$name" ;;
      *) printf 'Unknown section: %s\n' "$name" >&2; return 1 ;;
    esac
  done
  printf '\n%d passed, %d failed\n' "$EV3T_PASS" "$EV3T_FAIL"
  [[ $EV3T_FAIL -eq 0 ]] || return 1
  return 0
}

main "$@"
