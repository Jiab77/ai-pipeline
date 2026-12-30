#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034
# ==============================================================================
# engines/video.v3.sh — Asynchronous video generation engine (config v3)
# ==============================================================================
# Text-to-video (video.t2v), image-to-video (video.i2v) and video-to-video
# (video.v2v: edit, extend, upscale, restore) with the protocol declared by the
# provider's block in config/providers.v3.json: submit, poll, download,
# validate. Sourced library or standalone CLI (Bash 3.2+). The engine knows
# protocols, never providers.
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.3.2
#
# Contract:
#   generate_video — prompt (+ image or video) -> MP4 ("Video created: <path>")
#
# Protocols (video.t2v/i2v/v2v.protocol) and the block fields they read:
#   venice-queue       endpoint (queue), status (retrieve); catalogue constraints
#   zai-async          endpoint, status (async-result); durations, fps, resolutions
#   openrouter-videos  endpoint (also polled and downloaded from); catalogue limits
#   vercel-video       endpoint (start), status; headers; catalogue capabilities
#   fal-queue          endpoint (router base), mapping (model provider mapping)
#   cyberneurova-jobs  endpoint, status, download
#   xai-videos         endpoint, status; durations, resolutions, ratios
#
# Lifecycle: the work directory keeps job.json while the job is pending, so
# --resume can poll it without resubmitting. Once the MP4 is published next
# to it, the work directory is removed.
#
# Dependencies: core.sh (keyring), engines/common.v3.sh, jq, curl, file,
#               base64, ffprobe, ffmpeg (metadata strip).
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Shared plumbing, loaded once.
if ! declare -F ev3_http >/dev/null; then
  # shellcheck source=/dev/null
  source "${BASH_SOURCE[0]%/*}/common.v3.sh" || return 1 2>/dev/null || exit 1
fi

# Config
VIDEO_V3_DEFAULT_PROMPT='Create a short video of anything you have in mind.'
VIDEO_V3_DEFAULT_DURATION=5           # seconds
VIDEO_V3_VENICE_PROMPT_LIMIT=2500     # venice-queue default prompt_character_limit
VIDEO_V3_PROTOCOLS=(
  cyberneurova-jobs
  fal-queue
  openrouter-videos
  venice-queue
  vercel-video
  xai-videos
  zai-async
)

# ── Helpers ─────────────────────────────────────────────────────────────────

video_v3_error() { printf 'Video: %s\n' "$*" >&2; }
video_v3_warn() {
  if declare -F log_warn >/dev/null; then log_warn "$*"; else video_v3_error "$*"; fi
}

video_v3_help() {
  cat <<'EOF'
Usage: video.v3.sh [prompt] [options]
  --prompt TEXT       Explicit prompt
  --image FILE|URL    Image-to-video; without image or video: text-to-video
  --video FILE|URL    Video-to-video: edit, extend, upscale or restore it (MP4, MOV, WebM);
                      with --image too (character, reference): --model is required
  --reference FILE|URL
                      Image, video or audio the model takes as inspiration, can be
                      repeated; --model is required
  --provider NAME     Video provider
  --model NAME        Model; it must belong to that direction
  --duration N[s]     Duration in seconds (5 and 5s both accepted); with --video,
                      left out: the length of the source, where the model allows it
  --resolution VALUE  Provider resolution, e.g. 1080p or 1920x1080; 2x or 4x to upscale
  --ratio W:H         Aspect ratio, where the protocol takes one
  --fps N             Frames per second, where the block lists 'fps'
  --frames N          Frame count (fal-queue)
  --resume JOB.json   Resume a saved job without resubmitting it
  --dry-run           Print the submission that would be sent, send nothing
  --help              Show this help

Unsupported providers, modes and parameters fail before submission. No paid
retry, no provider substitution. Output is a validated MP4.
EOF
}

video_v3_deps() {
  local dependency
  for dependency in jq curl file base64 ffprobe; do
    command -v "$dependency" >/dev/null 2>&1 || { video_v3_error "Missing dependency: $dependency."; return 1; }
  done
  if [[ ${VIDEO_STRIP_METADATA:-true} == true ]]; then
    command -v ffmpeg >/dev/null 2>&1 || { video_v3_error 'Missing dependency: ffmpeg.'; return 1; }
  fi
  return 0
}

video_v3_mode() {
  case "$VIDEO_V3_OPERATION" in
    t2v) printf 'text-to-video' ;;
    v2v) if [[ $VIDEO_V3_PROTOCOL == venice-queue ]]; then printf 'video'; else printf 'video-to-video'; fi ;;
    *)   printf 'image-to-video' ;;
  esac
}

# video_v3_takes <option> — options each protocol can actually send.
video_v3_takes() {
  case "$VIDEO_V3_PROTOCOL:$1" in
    venice-queue:duration|venice-queue:resolution|venice-queue:ratio|venice-queue:reference) return 0 ;;
    zai-async:duration|zai-async:resolution|zai-async:fps) return 0 ;;
    openrouter-videos:duration|openrouter-videos:resolution|openrouter-videos:ratio) return 0 ;;
    vercel-video:duration|vercel-video:resolution|vercel-video:ratio) return 0 ;;
    fal-queue:frames) return 0 ;;
    xai-videos:duration|xai-videos:resolution) return 0 ;;
    xai-videos:ratio) [[ $VIDEO_V3_OPERATION == t2v ]] && return 0 ;;
  esac
  return 1
}

# ── Resolution ──────────────────────────────────────────────────────────────

video_v3_resolve_provider() {
  local provider="$VIDEO_V3_PROVIDER"

  [[ -n $provider ]] || { video_v3_error 'No video provider selected.'; return 1; }
  ev3_provider_exists "$provider" || { video_v3_error "Unknown provider '$provider'."; return 1; }
  ev3_capable "$provider" video || { video_v3_error "Provider '$provider' does not offer video generation."; return 1; }
  ev3_load_block "$provider" "$VIDEO_V3_BLOCK" || { video_v3_error "Provider '$provider' has no '$VIDEO_V3_BLOCK' block."; return 1; }
  VIDEO_V3_PROTOCOL=$(ev3_field protocol)
  ev3_protocol_in "$VIDEO_V3_PROTOCOL" "${VIDEO_V3_PROTOCOLS[@]}" || {
    video_v3_error "Unknown video protocol '${VIDEO_V3_PROTOCOL:-none}' for '$provider'."
    return 1
  }
  VIDEO_V3_ENDPOINT=$(ev3_field endpoint)
  VIDEO_V3_STATUS_URL=$(ev3_field status)
  VIDEO_V3_DOWNLOAD_BASE=$(ev3_field download)
  [[ $VIDEO_V3_ENDPOINT == https://* ]] || { video_v3_error "No HTTPS endpoint for '$provider' $VIDEO_V3_BLOCK."; return 1; }
  case "$VIDEO_V3_PROTOCOL" in
    venice-queue|zai-async|vercel-video|cyberneurova-jobs|xai-videos)
      [[ $VIDEO_V3_STATUS_URL == https://* ]] || { video_v3_error "Protocol '$VIDEO_V3_PROTOCOL' needs block.status."; return 1; }
    ;;
  esac
  [[ $VIDEO_V3_PROTOCOL != cyberneurova-jobs || $VIDEO_V3_DOWNLOAD_BASE == https://* ]] || {
    video_v3_error "Protocol '$VIDEO_V3_PROTOCOL' needs block.download."
    return 1
  }
  ev3_zdr_ok "$provider" || {
    video_v3_error "ZDR is enforced and '$provider' does not declare ZDR; refusing submission or resume."
    return 1
  }
}

video_v3_resolve_model() {
  local selector='.'

  # venice-queue: the first catalogue model whose constraints accept the
  # requested duration (and resolution/ratio when set). v2v without a duration
  # also takes "Auto", the length of the source.
  if [[ $VIDEO_V3_PROTOCOL == venice-queue ]]; then
    selector=$(jq -nr --arg m "$(video_v3_mode)" --arg d "${VIDEO_V3_DURATION}s" --argjson set "$VIDEO_V3_DURATION_SET" \
      --arg r "$VIDEO_V3_RESOLUTION" --arg a "$VIDEO_V3_RATIO" '
      "(.model_spec.constraints.model_type // \"\") == \($m | tojson)"
      + " and ((.model_spec.constraints.durations // []) | index(\($d | tojson)) != null"
      + (if $m == "video" and ($set | not) then " or index(\"Auto\") != null" else "" end) + ")"
      + (if $m == "video" then " and .model_spec.constraints.video_input == true" else "" end)
      + (if $r != "" then " and ((.model_spec.constraints.resolutions // []) | index(\($r | tojson))) != null" else "" end)
      + (if $a != "" then " and ((.model_spec.constraints.aspect_ratios // []) | index(\($a | tojson))) != null" else "" end)
    ')
  fi
  # openrouter-videos: the first catalogue model that generates at this
  # duration (and resolution/ratio when set); i2v also needs a first frame.
  if [[ $VIDEO_V3_PROTOCOL == openrouter-videos ]]; then
    selector=$(jq -nr --argjson d "$VIDEO_V3_DURATION" --arg op "$VIDEO_V3_OPERATION" \
      --arg r "$VIDEO_V3_RESOLUTION" --arg a "$VIDEO_V3_RATIO" '
      "((.supported_durations // []) | index(\($d))) != null"
      + (if $op == "i2v" then " and ((.supported_frame_images // []) | index(\"first_frame\")) != null" else "" end)
      + (if $r != "" then " and ((.supported_resolutions // []) | index(\($r | tojson))) != null" else "" end)
      + (if $a != "" then " and ((.supported_aspect_ratios // []) | index(\($a | tojson))) != null" else "" end)
    ')
  fi
  ev3_resolve_model "$VIDEO_V3_PROVIDER" "$VIDEO_V3_MODEL" "$selector" || return 1
  VIDEO_V3_MODEL="$EV3_MODEL"

  # "Auto": the provider measures the source, the duration is not sent
  if [[ $VIDEO_V3_PROTOCOL == venice-queue && $VIDEO_V3_OPERATION == v2v && $VIDEO_V3_DURATION_SET == false ]]; then
    if [[ -z $EV3_RECORD ]] || jq -e '(.model_spec.constraints.durations // []) | index("Auto") != null' <<< "$EV3_RECORD" >/dev/null; then
      VIDEO_V3_DURATION=''
    fi
  fi
}

# ── Parameter validation (before any billable call) ─────────────────────────

video_v3_check_list() {
  local field="$1"
  local value="$2"
  local label="$3"

  [[ -n $value ]] || return 0
  if ev3_field_is_list "$field" && ! ev3_field_has "$field" "$value"; then
    video_v3_error "Unsupported $label '$value' (accepted: $(ev3_field "$field"))."
    return 1
  fi
  return 0
}

video_v3_options() {
  local option value limit reason

  for option in resolution ratio fps frames reference; do
    case "$option" in
      resolution) value="$VIDEO_V3_RESOLUTION" ;;
      ratio)      value="$VIDEO_V3_RATIO" ;;
      fps)        value="$VIDEO_V3_FPS" ;;
      frames)     value="$VIDEO_V3_FRAMES" ;;
      reference)  value="${VIDEO_V3_REFERENCES[*]}" ;;
    esac
    [[ -z $value ]] || video_v3_takes "$option" || {
      video_v3_error "Protocol '$VIDEO_V3_PROTOCOL' takes no --$option."
      return 1
    }
  done
  if [[ $VIDEO_V3_DURATION_SET == true ]] && ! video_v3_takes duration; then
    video_v3_error "Protocol '$VIDEO_V3_PROTOCOL' takes no --duration."
    return 1
  fi
  [[ -z $VIDEO_V3_FRAMES || $VIDEO_V3_FRAMES =~ ^[1-9][0-9]*$ ]] || { video_v3_error '--frames must be a positive integer.'; return 1; }

  video_v3_check_list durations "$VIDEO_V3_DURATION" duration || return 1
  video_v3_check_list resolutions "$VIDEO_V3_RESOLUTION" resolution || return 1
  video_v3_check_list ratios "$VIDEO_V3_RATIO" 'aspect ratio' || return 1
  video_v3_check_list fps "$VIDEO_V3_FPS" fps || return 1
  if [[ -z $VIDEO_V3_FPS ]] && video_v3_takes fps && ev3_field_is_list fps; then
    VIDEO_V3_FPS=$(ev3_field fps.0)
  fi

  limit=$(ev3_field limits.max_prompt)
  if [[ -n $limit ]] && (( ${#VIDEO_V3_PROMPT} > limit )); then
    video_v3_error "Prompt exceeds the ${limit}-character limit."
    return 1
  fi

  # Model metadata published by the protocol's own catalogue.
  [[ -n $EV3_RECORD ]] || return 0
  case "$VIDEO_V3_PROTOCOL" in
    venice-queue)
      reason=$(jq -r --arg mode "$(video_v3_mode)" --arg d "${VIDEO_V3_DURATION:+${VIDEO_V3_DURATION}s}" \
        --arg r "$VIDEO_V3_RESOLUTION" --arg a "$VIDEO_V3_RATIO" \
        --argjson n "${#VIDEO_V3_PROMPT}" --argjson lim "$VIDEO_V3_VENICE_PROMPT_LIMIT" '
        (.model_spec.constraints // {})
        | if (.model_type // "") != $mode then "operation (model_type: \(.model_type // "none"))"
          elif ($d != "" and ((.durations // []) | index($d)) == null) then "duration \"\($d)\" (accepted: \((.durations // []) | join(", ")))"
          elif ($r != "" and ((.resolutions // []) | index($r)) == null) then "resolution \"\($r)\" (accepted: \((.resolutions // []) | join(", ")))"
          elif ($a != "" and ((.aspect_ratios // []) | index($a)) == null) then "aspect ratio \"\($a)\" (accepted: \((.aspect_ratios // []) | join(", ")))"
          elif $n > (.prompt_character_limit // $lim) then "prompt length (\($n) > \(.prompt_character_limit // $lim) characters)"
          else empty end
      ' <<< "$EV3_RECORD")
      [[ -z $reason ]] || { video_v3_error "Model '$VIDEO_V3_MODEL' does not accept this $reason."; return 1; }
      if [[ -z $VIDEO_V3_RATIO ]]; then
        # A source video keeps its own ratio where the model allows it
        VIDEO_V3_RATIO=$(jq -r --arg mode "$(video_v3_mode)" '
          (.model_spec.constraints.aspect_ratios // [])
          | ((if $mode == "video" then index("auto") // index("adaptive") else null end) // index("16:9") // 0) as $i
          | .[$i] // empty' <<< "$EV3_RECORD" | head -n 1)
      fi
    ;;
    openrouter-videos)
      jq -e --argjson d "$VIDEO_V3_DURATION" --arg r "$VIDEO_V3_RESOLUTION" --arg a "$VIDEO_V3_RATIO" '
        def accepts($list; $value): ($list == null) or (($list | length) == 0) or (($list | index($value)) != null);
        accepts(.supported_durations; $d)
        and ($r == "" or accepts(.supported_resolutions; $r))
        and ($a == "" or accepts(.supported_aspect_ratios; $a))
      ' <<< "$EV3_RECORD" >/dev/null || {
        video_v3_error "Model '$VIDEO_V3_MODEL' does not accept these parameters."
        return 1
      }
    ;;
    vercel-video)
      jq -e --arg op "$(video_v3_mode)" --argjson d "$VIDEO_V3_DURATION" \
        --arg r "$VIDEO_V3_RESOLUTION" --arg a "$VIDEO_V3_RATIO" '
        .video_capabilities
        | ((.supported_operations // []) | index($op) != null)
        and ((.supported_durations_seconds // []) | index($d) != null)
        and ($r == "" or ((.supported_resolutions // []) | index($r) != null))
        and ($a == "" or ((.supported_aspect_ratios // []) | index($a) != null))
      ' <<< "$EV3_RECORD" >/dev/null || {
        video_v3_error "Model '$VIDEO_V3_MODEL' does not accept this mode/duration/resolution/ratio."
        return 1
      }
    ;;
  esac
  return 0
}

# fal-queue: the model must be served live through fal-ai for this direction.
video_v3_fal_mapping() {
  local mapping_base encoded out="$EV3_WORK/mapping.json" rc

  [[ $VIDEO_V3_PROTOCOL == fal-queue ]] || return 0
  mapping_base=$(ev3_field mapping)
  [[ $mapping_base == https://* ]] || { video_v3_error 'fal-queue needs block.mapping.'; return 1; }
  if [[ $EV3_DRY_RUN == true ]]; then
    VIDEO_V3_UPSTREAM='<fal-ai provider id>'
    return 0
  fi
  encoded=$(jq -nr --arg m "$VIDEO_V3_MODEL" '$m | @uri') || return 1
  ev3_http "$VIDEO_V3_PROVIDER" "${mapping_base%/}/${encoded}?expand=inferenceProviderMapping" "$out" true
  rc=$?
  [[ $rc -eq 0 ]] || { video_v3_error "Model mapping lookup failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."; return 1; }
  jq -e --arg op "$(video_v3_mode)" '
    .inferenceProviderMapping["fal-ai"]?
    | select(.status == "live" and .task == $op and (.providerId | startswith("fal-ai/")))
  ' "$out" >/dev/null || {
    video_v3_error "Model '$VIDEO_V3_MODEL' is not live through fal-ai for $VIDEO_V3_OPERATION."
    return 1
  }
  VIDEO_V3_UPSTREAM=$(jq -r '.inferenceProviderMapping["fal-ai"].providerId' "$out")
}

# ── Request ─────────────────────────────────────────────────────────────────

# video_v3_prepare_source <image|video|audio> <file or URL> <output> — a local source
# is read into a private file (data URL); an https one is passed by reference,
# never downloaded.
video_v3_prepare_source() {
  local kind="$1"
  local source="$2"
  local output="$3"
  local formats='PNG, JPEG or WebP' mime limit

  : > "$output"
  [[ -n $source ]] || return 0
  case "$kind" in
    video) formats='MP4, MOV or WebM' ;;
    audio) formats='MP3 or WAV' ;;
  esac
  if [[ $source == https://* ]]; then
    printf '%s' "$source" > "$output"
    return
  fi
  [[ $VIDEO_V3_PROTOCOL != vercel-video ]] || {
    video_v3_error "This protocol accepts a source $kind by HTTPS URL only."
    return 1
  }
  [[ -f $source && -r $source && ! -L $source ]] || {
    video_v3_error "Input $kind must be a readable file ($formats) or an HTTPS URL."
    return 1
  }
  mime=$(file -b --mime-type "$source") || return 1
  case "$kind:$mime" in
    image:image/jpeg|image:image/png) ;;
    image:image/webp)
      case "$VIDEO_V3_PROTOCOL" in
        venice-queue|xai-videos) ;;
        *) video_v3_error "Protocol '$VIDEO_V3_PROTOCOL' does not accept WebP input; use PNG or JPEG."; return 1 ;;
      esac
    ;;
    video:video/mp4|video:video/quicktime|video:video/webm) ;;
    audio:audio/mpeg|audio:audio/wav|audio:audio/x-wav) ;;
    *) video_v3_error "Input $kind must be $formats."; return 1 ;;
  esac
  limit=$(ev3_field limits.max_upload)
  if [[ -n $limit ]] && [[ $(wc -c < "$source" | tr -d ' ') -gt $limit ]]; then
    video_v3_error "Source $kind exceeds the ${limit}-byte limit."
    return 1
  fi
  printf 'data:%s;base64,' "$mime" > "$output" || return 1
  b64e < "$source" | tr -d '\r\n' >> "$output"
}

# References: one {field, source} line each; the kind of the file gives the field.
video_v3_prepare_references() {
  local reference kind path

  : > "$EV3_WORK/references"
  for reference in "${VIDEO_V3_REFERENCES[@]}"; do
    if [[ $reference == https://* ]]; then
      # Never downloaded: only the extension tells the kind
      path="${reference%%[?#]*}"
      case "$path" in
        *.[pP][nN][gG]|*.[jJ][pP][gG]|*.[jJ][pP][eE][gG]|*.[wW][eE][bB][pP]) kind=image ;;
        *.[mM][pP]4|*.[mM][oO][vV]|*.[wW][eE][bB][mM]) kind=video ;;
        *.[mM][pP]3|*.[wW][aA][vV]) kind=audio ;;
        *) video_v3_error "Cannot tell the kind of the reference '$reference': its address has no image, video or audio extension."; return 1 ;;
      esac
    else
      [[ -f $reference && -r $reference ]] || { video_v3_error "Reference not found or not readable: '$reference'."; return 1; }
      kind=$(file -b --mime-type "$reference") || return 1
      kind="${kind%%/*}"
      case "$kind" in
        image|video|audio) ;;
        *) video_v3_error "A reference must be an image, a video or an audio file: '$reference'."; return 1 ;;
      esac
    fi
    video_v3_prepare_source "$kind" "$reference" "$EV3_WORK/reference.one" || return 1
    jq -nc --arg field "reference_${kind}_urls" --rawfile source "$EV3_WORK/reference.one" \
      '{field: $field, source: $source}' >> "$EV3_WORK/references" || return 1
    rm -f "$EV3_WORK/reference.one"
  done
}

video_v3_build_request() {
  local rc
  local request="$EV3_WORK/request.json"
  local prompt="$EV3_WORK/prompt"
  local reference="$EV3_WORK/reference"
  local constraints='{}'

  case "$VIDEO_V3_PROTOCOL" in
    venice-queue)
      # The catalogue tells how a model takes its sources
      [[ -z $EV3_RECORD ]] || constraints=$(jq -c '.model_spec.constraints // {}' <<< "$EV3_RECORD") || return 1
      jq -n \
        --arg m "$VIDEO_V3_MODEL" \
        --rawfile p "$prompt" \
        --arg d "${VIDEO_V3_DURATION:+${VIDEO_V3_DURATION}s}" \
        --arg r "$VIDEO_V3_RESOLUTION" \
        --arg a "$VIDEO_V3_RATIO" \
        --argjson c "$constraints" \
        --rawfile v "$EV3_WORK/video" \
        --slurpfile refs "$EV3_WORK/references" \
        --rawfile i "$reference" '
        {model: $m}
        + (if $p != "" then {prompt: $p} else {} end)
        + (if $d != "" then {duration: $d} else {} end)
        + (if ($r | test("^[124]x$")) then {upscale_factor: ($r[:1] | tonumber)}
           elif $r != "" then {resolution: $r} else {} end)
        + (if $a != "" then {aspect_ratio: $a} else {} end)
        + (if $v == "" then {}
           elif $c.video_input == false then {reference_video_urls: [$v]}
           else {video_url: $v} end)
        + (if $i == "" then {}
           elif $v != "" and ($c | keys | any(startswith("reference_image"))) then {reference_image_urls: [$i]}
           else {image_url: $i} end)
        | reduce $refs[] as $ref (.; .[$ref.field] += [$ref.source])
      ' > "$request"
    ;;
    zai-async)
      jq -n \
        --arg m "$VIDEO_V3_MODEL" \
        --rawfile p "$prompt" \
        --argjson d "$VIDEO_V3_DURATION" \
        --arg fps "$VIDEO_V3_FPS" \
        --arg s "$VIDEO_V3_RESOLUTION" \
        --rawfile i "$reference" '
        {model: $m, prompt: $p, duration: $d}
        + (if $fps != "" then {fps: ($fps | tonumber)} else {} end)
        + (if $s != "" then {size: $s} else {} end)
        + (if $i != "" then {image_url: [$i]} else {} end)
      ' > "$request"
    ;;
    openrouter-videos)
      jq -n \
        --arg m "$VIDEO_V3_MODEL" \
        --rawfile p "$prompt" \
        --argjson d "$VIDEO_V3_DURATION" \
        --arg r "$VIDEO_V3_RESOLUTION" \
        --arg a "$VIDEO_V3_RATIO" \
        --rawfile i "$reference" '
        {model: $m, prompt: $p, duration: $d}
        + (if $r != "" then {resolution: $r} else {} end)
        + (if $a != "" then {aspect_ratio: $a} else {} end)
        + (if $i != "" then {frame_images: [{type: "image_url", image_url: {url: $i}, frame_type: "first_frame"}]} else {} end)
      ' > "$request"
    ;;
    vercel-video)
      jq -n \
        --rawfile p "$prompt" \
        --argjson d "$VIDEO_V3_DURATION" \
        --arg r "$VIDEO_V3_RESOLUTION" \
        --arg a "$VIDEO_V3_RATIO" \
        --rawfile i "$reference" '
        {prompt: $p, duration: $d, n: 1}
        + (if $r != "" then {resolution: $r} else {} end)
        + (if $a != "" then {aspect_ratio: $a} else {} end)
        + (if $i != "" then {image: {type: "url", url: $i}} else {} end)
      ' > "$request"
    ;;
    fal-queue)
      jq -n \
        --rawfile p "$prompt" \
        --rawfile i "$reference" \
        --arg f "$VIDEO_V3_FRAMES" '
        {prompt: $p}
        + (if $i != "" then {image_url: $i} else {} end)
        + (if $f != "" then {frames: ($f | tonumber)} else {} end)
      ' > "$request"
    ;;
    cyberneurova-jobs)
      jq -n --rawfile p "$prompt" '{prompt: $p}' > "$request"
    ;;
    xai-videos)
      jq -n \
        --arg m "$VIDEO_V3_MODEL" \
        --rawfile p "$prompt" \
        --argjson d "$VIDEO_V3_DURATION" \
        --arg r "$VIDEO_V3_RESOLUTION" \
        --arg a "$VIDEO_V3_RATIO" \
        --rawfile i "$reference" '
        {model: $m, prompt: $p, duration: $d}
        + (if $r != "" then {resolution: $r} else {} end)
        + (if $a != "" then {aspect_ratio: $a} else {} end)
        + (if $i != "" then {image: {url: $i}} else {} end)
      ' > "$request"
    ;;
  esac
  rc=$?
  return "$rc"
}

# video_v3_call <url> <out> [curl args...] — authenticated, with block headers.
video_v3_call() {
  local url="$1"
  local out="$2"
  local -a args ; args=()
  shift 2

  ev3_header_args args
  ev3_http "$VIDEO_V3_PROVIDER" "$url" "$out" true "${args[@]}" "$@"
}

video_v3_submit() {
  local response="$EV3_WORK/submission.json"
  local url="$VIDEO_V3_ENDPOINT" rc
  local -a args ; args=(-H 'Content-Type: application/json')

  case "$VIDEO_V3_PROTOCOL" in
    fal-queue)    url="${VIDEO_V3_ENDPOINT%/}/$VIDEO_V3_UPSTREAM" ;;
    vercel-video) args+=(-H "ai-model-id: $VIDEO_V3_MODEL") ;;
  esac
  args+=(--data-binary "@$EV3_WORK/request.json")

  video_v3_call "$url" "$response" "${args[@]}"
  rc=$?
  [[ $rc -ne $EV3_DRY_STOP ]] || return "$rc"
  [[ $rc -eq 0 ]] || {
    video_v3_error "Submission failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR}); no retry, no substitution."
    return 1
  }

  video_v3_parse_submission "$response" || {
    video_v3_error "Submission accepted but its response carries no job id; NOT resubmitting. Response: $(head -c 300 "$response" | tr '\n' ' ')"
    return 1
  }

  video_v3_save_job || {
    video_v3_error 'Cannot persist the job; the submission response is retained. DO NOT resubmit blindly.'
    return 1
  }
}

# video_v3_parse_submission <response> — job id and the URLs polling needs.
video_v3_parse_submission() {
  local response="$1"
  local path

  VIDEO_V3_DOWNLOAD_URL=''
  VIDEO_V3_RESULT_URL=''
  VIDEO_V3_OPERATION_JSON=''
  case "$VIDEO_V3_PROTOCOL" in
    venice-queue)
      VIDEO_V3_JOB_ID=$(jq -er '.queue_id | select(type == "string" and length > 0)' "$response") || return 1
      VIDEO_V3_DOWNLOAD_URL=$(jq -r '.download_url // empty' "$response")
    ;;
    zai-async|openrouter-videos)
      VIDEO_V3_JOB_ID=$(jq -er '.id | select(type == "string" and length > 0)' "$response") || return 1
    ;;
    vercel-video)
      VIDEO_V3_JOB_ID=$(jq -er '.operation.gatewayJobId | select(type == "string" and length > 0)' "$response") || return 1
      VIDEO_V3_OPERATION_JSON=$(jq -c '.operation' "$response") || return 1
    ;;
    fal-queue)
      VIDEO_V3_JOB_ID=$(jq -er '.request_id | select(type == "string" and length > 0)' "$response") || return 1
      path=$(jq -er '.response_url | select(type == "string" and length > 0)' "$response") || return 1
      path="${path#*://}"   # drop the scheme
      path="/${path#*/}"    # drop the host, keep the leading slash
      # Rebased on the configured endpoint: the key never follows an API-given host.
      VIDEO_V3_RESULT_URL="${VIDEO_V3_ENDPOINT%/}${path%%\?*}"
    ;;
    cyberneurova-jobs)
      VIDEO_V3_JOB_ID=$(jq -er '.jobId | select(type == "string" and length > 0)' "$response") || return 1
    ;;
    xai-videos)
      VIDEO_V3_JOB_ID=$(jq -er '.request_id | select(type == "string" and length > 0)' "$response") || return 1
    ;;
  esac
  return 0
}

video_v3_save_job() {
  jq -n \
    --arg p "$VIDEO_V3_PROVIDER" \
    --arg b "$VIDEO_V3_BLOCK" \
    --arg proto "$VIDEO_V3_PROTOCOL" \
    --arg m "$VIDEO_V3_MODEL" \
    --arg id "$VIDEO_V3_JOB_ID" \
    --arg link "$VIDEO_V3_DOWNLOAD_URL" \
    --arg rurl "$VIDEO_V3_RESULT_URL" \
    --argjson op "${VIDEO_V3_OPERATION_JSON:-null}" '
    {version: 3, provider: $p, block: $b, protocol: $proto, model: $m, id: $id,
     download_url: $link, result_url: $rurl, operation: $op}
  ' > "$EV3_WORK/job.tmp" || return 1
  chmod 600 "$EV3_WORK/job.tmp" || return 1
  mv "$EV3_WORK/job.tmp" "$EV3_WORK/job.json"
}

# ── Media ───────────────────────────────────────────────────────────────────

video_v3_valid_media() {
  [[ -s $1 ]] || return 1
  grep -qx video < <(ffprobe -v error -select_streams v:0 -show_entries stream=codec_type -of csv=p=0 "$1" 2>/dev/null) || return 1
  grep -q mp4 < <(ffprobe -v error -show_entries format=format_name -of csv=p=0 "$1" 2>/dev/null)
}

# Publishes the MP4 next to the work directory, then removes the directory.
video_v3_finish() {
  local input="$1"
  local clean="$EV3_WORK/clean.mp4"
  local published

  video_v3_valid_media "$input" || { video_v3_error 'Downloaded data is not a readable MP4.'; return 1; }
  if [[ ${VIDEO_STRIP_METADATA:-true} == true ]]; then
    ffmpeg -nostdin -hide_banner -loglevel error -y -i "$input" \
      -map 0:v -map '0:a?' -map_metadata -1 -map_chapters -1 -c copy "$clean" || {
      video_v3_error 'Metadata cleanup failed; nothing published.'
      return 1
    }
    video_v3_valid_media "$clean" || { video_v3_error 'Metadata cleanup broke the MP4.'; return 1; }
    mv "$clean" "$input" || return 1
  fi

  published=$(ev3_publish "$EV3_WORK" "$input" mp4) || return 1
  rm -rf -- "$EV3_WORK"
  printf 'Video created: %s\n' "$published"
}

# ── Polling ─────────────────────────────────────────────────────────────────

# video_v3_poll_status — 0 published, 2 still pending, 1 failure.
video_v3_poll_status() {
  local response="$EV3_WORK/result"
  local encoded status link='' auth=true rc

  encoded=$(jq -nr --arg id "$VIDEO_V3_JOB_ID" '$id | @uri') || return 1

  case "$VIDEO_V3_PROTOCOL" in
    venice-queue)
      jq -n --arg m "$VIDEO_V3_MODEL" --arg id "$VIDEO_V3_JOB_ID" '{model: $m, queue_id: $id}' > "$EV3_WORK/poll.json" || return 1
      video_v3_call "$VIDEO_V3_STATUS_URL" "$response" -H 'Content-Type: application/json' --data-binary "@$EV3_WORK/poll.json"
    ;;
    vercel-video)
      jq -n --argjson op "$VIDEO_V3_OPERATION_JSON" '{operation: $op}' > "$EV3_WORK/poll.json" || return 1
      video_v3_call "$VIDEO_V3_STATUS_URL" "$response" -H 'Content-Type: application/json' --data-binary "@$EV3_WORK/poll.json"
    ;;
    zai-async|cyberneurova-jobs|xai-videos) video_v3_call "${VIDEO_V3_STATUS_URL%/}/$encoded" "$response" ;;
    openrouter-videos) video_v3_call "${VIDEO_V3_ENDPOINT%/}/$encoded" "$response" ;;
    fal-queue)         video_v3_call "${VIDEO_V3_RESULT_URL}/status?_subdomain=queue" "$response" ;;
  esac
  rc=$?
  [[ $rc -eq 0 ]] || { video_v3_error "Status request failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."; return 1; }

  # Some retrieve endpoints answer with the media itself.
  if [[ $VIDEO_V3_PROTOCOL == venice-queue ]] && video_v3_valid_media "$response"; then
    video_v3_finish "$response"
    return
  fi
  jq -e 'type == "object"' "$response" >/dev/null 2>&1 || { video_v3_error 'Invalid polling response.'; return 1; }

  case "$VIDEO_V3_PROTOCOL" in
    venice-queue)
      status=$(jq -r '.status // empty' "$response")
      link="$VIDEO_V3_DOWNLOAD_URL"
      auth=false
    ;;
    zai-async)
      status=$(jq -r '.task_status // empty' "$response")
      link=$(jq -r '.video_result[0].url // empty' "$response")
      auth=false
    ;;
    openrouter-videos)
      status=$(jq -r '.status // empty' "$response")
      link="${VIDEO_V3_ENDPOINT%/}/$encoded/content?index=0"
    ;;
    fal-queue)
      status=$(jq -r '.status // empty' "$response")
      if [[ $status == COMPLETED ]]; then
        video_v3_call "$VIDEO_V3_RESULT_URL" "$response" || {
          video_v3_error "Result request failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."
          return 1
        }
        link=$(jq -er '.video.url | select(type == "string" and length > 0)' "$response") || return 1
        auth=false
      fi
    ;;
    vercel-video)
      status=$(jq -r '.status // empty' "$response")
      if [[ $status == completed ]]; then
        case "$(jq -r '.videos[0].type // empty' "$response")" in
          url)
            link=$(jq -er '.videos[0].url | select(type == "string" and length > 0)' "$response") || return 1
            auth=false
          ;;
          base64)
            jq -r '.videos[0].data' "$response" | b64d > "$EV3_WORK/media.part" || return 1
            video_v3_finish "$EV3_WORK/media.part"
            return
          ;;
          *) video_v3_error 'Completed job carries no usable video payload.'; return 1 ;;
        esac
      fi
    ;;
    cyberneurova-jobs)
      status=$(jq -r '.status // empty' "$response")
      if [[ $status == completed ]]; then
        local video_id
        video_id=$(jq -er '.videoId | select(type == "string" and length > 0)' "$response") || return 1
        link="${VIDEO_V3_DOWNLOAD_BASE%/}/$video_id/stream"
      fi
    ;;
    xai-videos)
      status=$(jq -r '.status // empty' "$response")
      link=$(jq -r '.video.url // empty' "$response")
      auth=false
    ;;
  esac

  case "$status" in
    COMPLETED|SUCCESS|completed|done)
      [[ -n $link ]] || { video_v3_error 'Completed job has no media URL.'; return 1; }
      ev3_http "$VIDEO_V3_PROVIDER" "$link" "$EV3_WORK/media.part" "$auth" || {
        video_v3_error "Media download failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."
        return 1
      }
      video_v3_finish "$EV3_WORK/media.part"
      return
    ;;
    PROCESSING|PENDING|IN_PROGRESS|IN_QUEUE|pending|in_progress|queued|processing) return 2 ;;
    '') video_v3_error 'Polling response carries no status.'; return 1 ;;
    *)
      video_v3_error "Terminal status '$status' ($(jq -r '.error.message // .error // empty' "$response" 2>/dev/null)); response retained, no resubmission."
      return 1
    ;;
  esac
}

video_v3_poll() {
  local attempt rc max interval

  max=$(ev3_field poll.max)
  interval=$(ev3_field poll.interval)
  max="${VIDEO_POLL_MAX:-${max:-120}}"
  interval="${VIDEO_POLL_INTERVAL:-${interval:-5}}"

  for ((attempt = 0; attempt < max; attempt++)); do
    video_v3_poll_status
    rc=$?
    case "$rc" in
      0) return 0 ;;
      2) ;;
      *) return 1 ;;
    esac
    if (( attempt + 1 < max )); then sleep "$interval"; fi
  done
  video_v3_error "Polling limit reached; resume '$EV3_WORK/job.json' instead of resubmitting."
  return 1
}

# ── Resume ──────────────────────────────────────────────────────────────────

video_v3_resume() {
  local resume="$1"
  local root

  root=$(cd "$DATA_STORE/videos" && pwd -P) || return 1
  [[ -f $resume && -r $resume && ! -L $resume ]] || { video_v3_error 'Resume needs a regular job.json file.'; return 1; }
  [[ ${resume##*/} == job.json ]] || { video_v3_error 'Resume expects a file named job.json.'; return 1; }
  EV3_WORK=$(cd "$(dirname "$resume")" && pwd -P) || return 1
  [[ $EV3_WORK == "$root/"* ]] || { video_v3_error 'Resume only accepts a job.json under DATA_STORE/videos.'; return 1; }
  jq -e '.version == 3 and (.id | type == "string" and length > 0)' "$resume" >/dev/null || {
    video_v3_error 'Invalid or pre-v3 job file.'
    return 1
  }

  VIDEO_V3_PROVIDER=$(jq -er '.provider' "$resume") || return 1
  VIDEO_V3_BLOCK=$(jq -er '.block' "$resume") || return 1
  VIDEO_V3_MODEL=$(jq -er '.model' "$resume") || return 1
  VIDEO_V3_JOB_ID=$(jq -er '.id' "$resume") || return 1
  VIDEO_V3_DOWNLOAD_URL=$(jq -r '.download_url // empty' "$resume")
  VIDEO_V3_RESULT_URL=$(jq -r '.result_url // empty' "$resume")
  VIDEO_V3_OPERATION_JSON=$(jq -c '.operation // null' "$resume")
  VIDEO_V3_OPERATION="${VIDEO_V3_BLOCK#video.}"
  video_v3_resolve_provider || return 1
  [[ $(jq -r '.protocol' "$resume") == "$VIDEO_V3_PROTOCOL" ]] || {
    video_v3_error 'The provider block changed protocol since submission; refusing to resume.'
    return 1
  }
  ev3_key "$VIDEO_V3_PROVIDER" || return 1
  video_v3_poll
}

# ── Entry point ─────────────────────────────────────────────────────────────

generate_video() (
  set -o pipefail
  umask 077

  local prompt='' image='' video='' resume='' generation_args=false rc
  local VIDEO_V3_PROVIDER="${VIDEO_PROVIDER:-}"
  local VIDEO_V3_MODEL='' VIDEO_V3_OPERATION='' VIDEO_V3_BLOCK='' VIDEO_V3_PROTOCOL=''
  local VIDEO_V3_ENDPOINT='' VIDEO_V3_STATUS_URL='' VIDEO_V3_DOWNLOAD_BASE=''
  local VIDEO_V3_UPSTREAM='' VIDEO_V3_JOB_ID='' VIDEO_V3_DOWNLOAD_URL=''
  local VIDEO_V3_RESULT_URL='' VIDEO_V3_OPERATION_JSON=''
  local VIDEO_V3_PROMPT='' VIDEO_V3_IMAGE='' VIDEO_V3_VIDEO='' VIDEO_V3_DURATION='' VIDEO_V3_DURATION_SET=false
  local VIDEO_V3_RESOLUTION='' VIDEO_V3_RATIO='' VIDEO_V3_FPS='' VIDEO_V3_FRAMES=''
  local -a VIDEO_V3_REFERENCES ; VIDEO_V3_REFERENCES=()
  local EV3_WORK='' EV3_DRY_RUN=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h) video_v3_help; return 0 ;;
      --prompt|--image|--video|--reference|--model|--provider|--duration|--resolution|--ratio|--fps|--frames|--resume)
        [[ $# -ge 2 && -n $2 ]] || { video_v3_error "Missing value for $1."; return 1; }
        [[ $1 == --resume ]] || generation_args=true
        case "$1" in
          --prompt)     prompt="$2" ;;
          --image)      image="$2" ;;
          --video)      video="$2" ;;
          --reference)  VIDEO_V3_REFERENCES+=("$2") ;;
          --model)      VIDEO_V3_MODEL="$2" ;;
          --provider)   VIDEO_V3_PROVIDER="$2" ;;
          --duration)   VIDEO_V3_DURATION="$2"; VIDEO_V3_DURATION_SET=true ;;
          --resolution) VIDEO_V3_RESOLUTION="$2" ;;
          --ratio)      VIDEO_V3_RATIO="$2" ;;
          --fps)        VIDEO_V3_FPS="$2" ;;
          --frames)     VIDEO_V3_FRAMES="$2" ;;
          --resume)     resume="$2" ;;
        esac
        shift 2
      ;;
      --dry-run) EV3_DRY_RUN=true; shift ;;
      --*) video_v3_error "Unknown option: $1"; return 1 ;;
      *)
        [[ -z $prompt ]] || { video_v3_error 'Quote the prompt as one argument.'; return 1; }
        prompt="$1"
        generation_args=true
        shift
      ;;
    esac
  done

  video_v3_deps || return 1
  [[ -n ${DATA_STORE:-} ]] || { video_v3_error 'DATA_STORE is not configured.'; return 1; }
  mkdir -p "$DATA_STORE/videos" || return 1

  if [[ -n $resume ]]; then
    [[ $generation_args == false ]] || { video_v3_error 'Resume cannot be combined with generation options.'; return 1; }
    video_v3_resume "$resume"
    return
  fi

  [[ -z $image || -z $video || -n $VIDEO_V3_MODEL ]] || {
    video_v3_error '--image and --video together need --model: only some models take both.'
    return 1
  }
  [[ ${#VIDEO_V3_REFERENCES[@]} -eq 0 || -n $VIDEO_V3_MODEL ]] || {
    video_v3_error '--reference needs --model: only some models take references.'
    return 1
  }
  VIDEO_V3_PROMPT="${prompt:-$VIDEO_V3_DEFAULT_PROMPT}"
  VIDEO_V3_IMAGE="$image"
  VIDEO_V3_VIDEO="$video"
  if [[ -n $video ]]; then
    VIDEO_V3_OPERATION=v2v
    VIDEO_V3_PROMPT="$prompt"   # No default: upscaling refuses a prompt, and an edit must be asked for
  elif [[ -n $image || ${#VIDEO_V3_REFERENCES[@]} -gt 0 ]]; then
    VIDEO_V3_OPERATION=i2v
  else
    VIDEO_V3_OPERATION=t2v
  fi
  VIDEO_V3_BLOCK="video.$VIDEO_V3_OPERATION"

  VIDEO_V3_DURATION="${VIDEO_V3_DURATION%s}"
  VIDEO_V3_DURATION="${VIDEO_V3_DURATION:-$VIDEO_V3_DEFAULT_DURATION}"
  [[ $VIDEO_V3_DURATION =~ ^[1-9][0-9]*$ ]] || { video_v3_error 'Duration must be a positive integer.'; return 1; }
  [[ -z $VIDEO_V3_RATIO || $VIDEO_V3_RATIO =~ ^[0-9.]+:[0-9.]+$ ]] || { video_v3_error 'Invalid aspect ratio.'; return 1; }
  [[ -z $VIDEO_V3_FPS || $VIDEO_V3_FPS =~ ^[1-9][0-9]*$ ]] || { video_v3_error '--fps must be a positive integer.'; return 1; }

  if [[ -z $VIDEO_V3_PROVIDER && -r ${STATE_FILE:-} ]]; then
    VIDEO_V3_PROVIDER=$(jq -r '[.video, .provider] | map(select(type == "string" and length > 0)) | .[0] // empty' "$STATE_FILE")
  fi
  VIDEO_V3_PROVIDER="${VIDEO_V3_PROVIDER:-${PROVIDER:-}}"

  EV3_WORK=$(ev3_workdir videos) || { video_v3_error 'Cannot create a private work directory.'; return 1; }
  # Request material never outlives the call; job.json stays while pending.
  if [[ $EV3_DRY_RUN == true ]]; then
    trap 'rm -rf "$EV3_WORK"' EXIT
  else
    trap 'rm -f "$EV3_WORK/reference" "$EV3_WORK/reference.one" "$EV3_WORK/references" "$EV3_WORK/video" "$EV3_WORK/prompt" "$EV3_WORK/request.json" "$EV3_WORK/catalogue.raw" "$EV3_WORK/catalogue.json"; [[ -e "$EV3_WORK/job.json" ]] || rm -rf "$EV3_WORK"' EXIT
  fi

  video_v3_resolve_provider || return 1
  video_v3_resolve_model || return 1
  video_v3_options || return 1
  ev3_key "$VIDEO_V3_PROVIDER" || return 1
  video_v3_fal_mapping || return 1

  printf '%s' "$VIDEO_V3_PROMPT" > "$EV3_WORK/prompt" || return 1
  video_v3_prepare_source image "$VIDEO_V3_IMAGE" "$EV3_WORK/reference" || return 1
  video_v3_prepare_source video "$VIDEO_V3_VIDEO" "$EV3_WORK/video" || return 1
  video_v3_prepare_references || return 1
  video_v3_build_request || return 1
  video_v3_submit
  rc=$?
  [[ $rc -ne $EV3_DRY_STOP ]] || return 0
  [[ $rc -eq 0 ]] || return 1
  rm -f "$EV3_WORK/reference" "$EV3_WORK/reference.one" "$EV3_WORK/references" "$EV3_WORK/video" "$EV3_WORK/prompt" "$EV3_WORK/request.json"
  video_v3_poll
)

# ── Composition root ────────────────────────────────────────────────────────

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  VIDEO_V3_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  # shellcheck source=/dev/null
  source "$VIDEO_V3_ROOT/core.sh" || exit 1
  [[ $(type -t load_libs) == function ]] && load_libs
  generate_video "$@"
fi
