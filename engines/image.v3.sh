#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034
# ==============================================================================
# engines/image.v3.sh — Image generation and editing engine (config v3)
# ==============================================================================
# Generates (image.t2i) or edits (image.i2i) images with the protocol declared
# by the provider's block in config/providers.v3.json. Sourced library or
# standalone CLI (Bash 3.2+). The engine knows protocols, never providers.
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.3.2
#
# Contract:
#   generate_image — prompt -> image; the last stdout line is the bare path
#   modify_image   — prompt + image(s) (+ mask) -> image; same output contract
#
# Protocols (image.t2i/i2i.protocol):
#   chat-image              chat/completions with modalities [text, image]
#   hf-image                JSON {inputs} POSTed to <endpoint>/<model> -> image bytes
#   json-images-edit        JSON {model, prompt, image:{url: data URL}, aspect_ratio?}
#   openai-images           JSON {model, prompt, size?, aspect_ratio?, output_format?, resolution?}
#   openai-images-edit      multipart prompt, model, <image_field>, mask?, size?, output_format?
#   openai-responses-image  Responses API with the image_generation tool
#   openrouter-images       JSON {model, prompt, aspect_ratio?, resolution?, input_references?}
#   venice-images           Venice native generate (model constraints from the catalogue)
#   venice-images-edit      Venice native edit (raw base64 image); several images: endpoint.multi
# Accepted options come from the block: "options" (size, ratio, format, resolution)
# and the optional "sizes", "ratios", "formats", "resolutions" lists; "params" are static extra
# body fields; "variants_by"/"variants" pick another protocol per model.
# An edit takes one image, up to "max_images", or what the catalogue publishes.
#
# Dependencies: core.sh (keyring), engines/common.v3.sh, jq, curl, file,
#               base64, ffprobe, ffmpeg, exiftool (metadata strip).
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Shared plumbing, loaded once.
if ! declare -F ev3_http >/dev/null; then
  # shellcheck source=/dev/null
  source "${BASH_SOURCE[0]%/*}/common.v3.sh" || return 1 2>/dev/null || exit 1
fi

# Config
IMG_V3_DEFAULT_PROMPT='Generate anything you have in mind.'
IMG_V3_MAX_UPLOAD=52428800                # bytes, when the block sets no limits.max_upload
IMG_V3_VENICE_PROMPT_LIMIT=1500           # venice-images default promptCharacterLimit
IMG_V3_PROTOCOLS=(
  chat-image
  hf-image
  json-images-edit
  openai-images
  openai-images-edit
  openai-responses-image
  openrouter-images
  venice-images
  venice-images-edit
)

# ── Helpers ─────────────────────────────────────────────────────────────────

img_v3_error() { printf 'Image: %s\n' "$*" >&2; }
img_v3_warn() {
  if declare -F log_warn >/dev/null; then log_warn "$*"; else img_v3_error "$*"; fi
}

img_v3_help() {
  cat <<'EOF'
Usage: image.v3.sh [edit] [--prompt TEXT] [options]
  --provider NAME --model ID
  --size WxH           Exact dimensions, where the provider block accepts 'size'
  --ratio W:H          Aspect ratio, where the provider block accepts 'ratio'
  --resolution TIER    Resolution tier (1K, 2K...), where the provider block accepts 'resolution'
  --format FMT         Output format, where the provider block accepts 'format'
  --image FILE         Required for edit; PNG, JPEG or WebP. Can be repeated where the
                       provider takes several: the first one is the image to edit
  --mask FILE          PNG with alpha, same dimensions (blocks with "mask": true)
  --dry-run            Print the request that would be sent, send nothing
  --help               Show this help

Unsupported parameters fail before anything is submitted: no silent resize,
no automatic retry, no provider substitution.
EOF
}

img_v3_deps() {
  local dependency
  for dependency in jq curl file base64 ffprobe ffmpeg; do
    command -v "$dependency" >/dev/null 2>&1 || { img_v3_error "Missing dependency: $dependency."; return 1; }
  done
  return 0
}

# ── Resolution ──────────────────────────────────────────────────────────────

# img_v3_max_images — jq expression, on a catalogue record: most images per edit.
img_v3_max_images() {
  case "$(ev3_field protocol)" in
    venice-images-edit) printf '(.model_spec.constraints | .maxInputImages // (if .combineImages == false then 1 else 3 end))' ;;
    openrouter-images)  printf '(.supported_parameters.input_references.max // 1)' ;;
    *)                  printf '%s' "$(ev3_field max_images)" ;;
  esac
}

img_v3_resolve() {
  local provider="$IMG_V3_PROVIDER"
  local count=$(( ${#IMG_V3_EXTRAS[@]} + 1 ))
  local capability block limit selector='.'

  case "$IMG_V3_OP" in
    generate) capability=image; block=image.t2i ;;
    edit)     capability=edit;  block=image.i2i ;;
    *) img_v3_error "Unknown image operation '$IMG_V3_OP'."; return 1 ;;
  esac

  ev3_provider_exists "$provider" || { img_v3_error "Unknown provider '$provider'."; return 1; }
  ev3_capable "$provider" "$capability" || { img_v3_error "Provider '$provider' does not offer $capability for images."; return 1; }
  ev3_load_block "$provider" "$block" || { img_v3_error "Provider '$provider' has no '$block' block."; return 1; }
  ev3_zdr_ok "$provider" || { img_v3_error "ZDR is enforced and '$provider' does not declare ZDR."; return 1; }

  # Several images: a model that takes that many, checked before any upload
  if (( count > 1 )); then
    limit=$(img_v3_max_images)
    [[ -n $limit ]] || { img_v3_error "Provider '$provider' takes a single --image."; return 1; }
    [[ $limit == '('* ]] && selector="$limit >= $count"
  fi
  ev3_resolve_model "$provider" "$IMG_V3_MODEL" "$selector" || return 1
  IMG_V3_MODEL="$EV3_MODEL"
  if (( count > 1 )); then
    if [[ $limit == '('* ]]; then
      limit=$count   # Dry run: no catalogue to check
      [[ -z $EV3_RECORD ]] || limit=$(jq -r "$(img_v3_max_images)" <<< "$EV3_RECORD") || return 1
    fi
    (( count <= limit )) || { img_v3_error "Model '$IMG_V3_MODEL' takes $limit image(s) at most, $count given."; return 1; }
  fi
  ev3_apply_variant || return 1

  IMG_V3_PROTOCOL=$(ev3_field protocol)
  ev3_protocol_in "$IMG_V3_PROTOCOL" "${IMG_V3_PROTOCOLS[@]}" || {
    img_v3_error "Unknown image protocol '${IMG_V3_PROTOCOL:-none}' for '$provider'."
    return 1
  }
  IMG_V3_ENDPOINT=$(ev3_field endpoint)
  # Object: one address for a single image, another one for several
  if [[ $IMG_V3_ENDPOINT == '{'* ]]; then
    if (( count > 1 )); then
      IMG_V3_ENDPOINT=$(ev3_field endpoint.multi)
    else
      IMG_V3_ENDPOINT=$(ev3_field endpoint.single)
    fi
  fi
  [[ $IMG_V3_ENDPOINT == https://* ]] || { img_v3_error "No HTTPS endpoint for '$provider' $block."; return 1; }

  case "$IMG_V3_PROTOCOL" in
    hf-image)
      [[ $IMG_V3_MODEL == '<'* || $IMG_V3_MODEL =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || {
        img_v3_error "Invalid repository model id '$IMG_V3_MODEL'."
        return 1
      }
      IMG_V3_ENDPOINT="${IMG_V3_ENDPOINT%/}/$IMG_V3_MODEL"
    ;;
    venice-images|venice-images-edit)
      if [[ -n $EV3_RECORD ]]; then
        jq -e '.model_spec.offline != true' <<< "$EV3_RECORD" >/dev/null || {
          img_v3_error "Model '$IMG_V3_MODEL' is offline."
          return 1
        }
        IMG_V3_CONSTRAINTS=$(jq -c '.model_spec.constraints // {}' <<< "$EV3_RECORD")
      fi
    ;;
  esac
  ev3_key "$provider" || return 1
}

# ── Input side ──────────────────────────────────────────────────────────────

img_v3_probe() {
  local file="$1"

  [[ -f $file && -r $file && ! -L $file ]] || return 1
  case "$(file -b --mime-type "$file")" in
    image/png|image/jpeg|image/webp) ;;
    *) return 1 ;;
  esac
  ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of json "$file" 2>/dev/null \
    | jq -e '.streams[0] | select(.width > 0 and .height > 0)'
}

# A recognizable header is not enough: the decoder must accept the file.
img_v3_decodable() { ffmpeg -nostdin -v error -xerror -i "$1" -frames:v 1 -f null - >/dev/null 2>&1; }

# img_v3_check_input <file> <info> — readable, decodable and not too large.
img_v3_check_input() {
  local file="$1"
  local info="$2"
  local limit

  img_v3_probe "$file" > "$info" || { img_v3_error "Input is not a readable raster image: '$file'."; return 1; }
  img_v3_decodable "$file" || { img_v3_error "Input image cannot be decoded: '$file'."; return 1; }
  limit=$(ev3_field limits.max_upload)
  limit="${limit:-$IMG_V3_MAX_UPLOAD}"
  [[ $(wc -c < "$file" | tr -d ' ') -le $limit ]] || { img_v3_error "Input exceeds the ${limit}-byte upload limit: '$file'."; return 1; }
}

img_v3_prepare_input() {
  local file="$1"
  local info="$EV3_WORK/input-info"

  img_v3_check_input "$file" "$info" || return 1
  IMG_V3_INPUT_W=$(jq -r '.streams[0].width' "$info")
  IMG_V3_INPUT_H=$(jq -r '.streams[0].height' "$info")
  IMG_V3_MIME=$(file -b --mime-type "$file")
  cp -- "$file" "$EV3_WORK/input" || return 1
  printf 'data:%s;base64,' "$IMG_V3_MIME" > "$EV3_WORK/reference" || return 1
  b64e < "$EV3_WORK/input" | tr -d '\r\n' >> "$EV3_WORK/reference" || return 1
}

# The images after the first one: a copy each (multipart) and one JSON string
# per line with its data URL.
img_v3_prepare_extras() {
  local file mime number=0

  : > "$EV3_WORK/extras"
  for file in "${IMG_V3_EXTRAS[@]}"; do
    number=$((number + 1))
    img_v3_check_input "$file" "$EV3_WORK/extra-info" || return 1
    mime=$(file -b --mime-type "$file") || return 1
    cp -- "$file" "$EV3_WORK/extra.$number" || return 1
    IMG_V3_EXTRA_MIMES+=("$mime")
    { printf 'data:%s;base64,' "$mime"; b64e < "$file" | tr -d '\r\n'; } > "$EV3_WORK/extra-url" || return 1
    jq -Rs '.' < "$EV3_WORK/extra-url" >> "$EV3_WORK/extras" || return 1
  done
}

img_v3_prepare_mask() {
  local mask="$1"
  local info="$EV3_WORK/mask-info"

  [[ -n $mask ]] || return 0
  [[ $(ev3_field mask) == true && $IMG_V3_PROTOCOL == openai-images-edit ]] || {
    img_v3_error 'This provider block documents no mask; refusing a whole-image edit.'
    return 1
  }
  [[ $(file -b --mime-type "$mask") == image/png ]] || { img_v3_error 'Mask must be PNG.'; return 1; }
  ffprobe -v error -select_streams v:0 -show_entries stream=width,height,pix_fmt -of json "$mask" > "$info" 2>/dev/null || {
    img_v3_error 'Mask is not a readable PNG.'
    return 1
  }
  jq -e --argjson w "$IMG_V3_INPUT_W" --argjson h "$IMG_V3_INPUT_H" '
    .streams[0] | .width == $w and .height == $h
    and (.pix_fmt | test("rgba|bgra|argb|abgr|yuva|gbrap|ya"))
  ' "$info" >/dev/null || {
    img_v3_error 'Mask dimensions or alpha channel do not match the input.'
    return 1
  }
  img_v3_decodable "$mask" || { img_v3_error 'Mask cannot be decoded.'; return 1; }
  cp -- "$mask" "$EV3_WORK/mask" || return 1
}

# ── Options ─────────────────────────────────────────────────────────────────

img_v3_option_allowed() { ev3_field_has options "$1"; }

img_v3_options() {
  local width height limit resolution

  if [[ -n $IMG_V3_SIZE ]]; then
    img_v3_option_allowed size || { img_v3_error "This provider takes no --size."; return 1; }
    if ev3_field_is_list sizes; then
      ev3_field_has sizes "$IMG_V3_SIZE" || { img_v3_error "Size '$IMG_V3_SIZE' not offered ($(ev3_field sizes))."; return 1; }
    else
      [[ $IMG_V3_SIZE =~ ^([1-9][0-9]{0,4})x([1-9][0-9]{0,4})$ ]] || { img_v3_error 'Invalid size; expected WxH.'; return 1; }
      width="${BASH_REMATCH[1]}"
      height="${BASH_REMATCH[2]}"
      (( width % 16 == 0 && height % 16 == 0 && width >= 16 && height >= 16
         && width <= 4096 && height <= 4096 )) || {
        img_v3_error "Size '$IMG_V3_SIZE' violates the dimension grid (multiples of 16, 16-4096)."
        return 1
      }
    fi
  fi

  if [[ -n $IMG_V3_RATIO ]]; then
    img_v3_option_allowed ratio || { img_v3_error "This provider takes no --ratio."; return 1; }
    [[ $IMG_V3_RATIO =~ ^[0-9.]+:[0-9.]+$ || $IMG_V3_RATIO == auto ]] || { img_v3_error 'Invalid ratio; expected W:H.'; return 1; }
    if ev3_field_is_list ratios; then
      ev3_field_has ratios "$IMG_V3_RATIO" || { img_v3_error "Ratio '$IMG_V3_RATIO' not offered ($(ev3_field ratios))."; return 1; }
    fi
  fi

  if [[ -n $IMG_V3_FORMAT ]]; then
    img_v3_option_allowed format || { img_v3_error "This provider takes no --format."; return 1; }
    if ev3_field_is_list formats; then
      ev3_field_has formats "$IMG_V3_FORMAT" || { img_v3_error "Format '$IMG_V3_FORMAT' not offered ($(ev3_field formats))."; return 1; }
    fi
  fi

  if [[ -n $IMG_V3_RESOLUTION ]]; then
    img_v3_option_allowed resolution || { img_v3_error "This provider takes no --resolution."; return 1; }
    if ev3_field_is_list resolutions; then
      # Sent the way the block spells it (xai: 1k, 2k)
      resolution=$(jq -r --arg r "$IMG_V3_RESOLUTION" 'first(.resolutions[] | select(ascii_downcase == ($r | ascii_downcase))) // empty' <<< "$EV3_BLOCK")
      [[ -n $resolution ]] || { img_v3_error "Resolution '$IMG_V3_RESOLUTION' not offered ($(ev3_field resolutions))."; return 1; }
      IMG_V3_RESOLUTION="$resolution"
    elif [[ -n $EV3_RECORD ]]; then
      # Published per model in the catalogue (venice, openrouter)
      resolution=$(jq -c '.model_spec.constraints.resolutions // .supported_parameters.resolution.values // []' <<< "$EV3_RECORD")
      jq -e --arg r "$IMG_V3_RESOLUTION" 'index($r) != null' <<< "$resolution" >/dev/null || {
        img_v3_error "Model '$IMG_V3_MODEL' does not accept the resolution '$IMG_V3_RESOLUTION' (accepted: $resolution)."
        return 1
      }
    fi
  fi

  # Avatar intent: a square ratio, only where the block accepts ratios.
  if [[ ${IMG_V3_SQUARE_DEFAULT:-${IMG_V2_SQUARE_DEFAULT:-}} == 1 && -z $IMG_V3_RATIO && -z $IMG_V3_SIZE ]] \
     && img_v3_option_allowed ratio; then
    if ! ev3_field_is_list ratios || ev3_field_has ratios '1:1'; then
      IMG_V3_RATIO='1:1'
    fi
  fi

  # Venice publishes ratios and a prompt ceiling per model.
  if [[ -n $IMG_V3_CONSTRAINTS ]]; then
    if jq -e '(.aspectRatios // []) | length > 0' <<< "$IMG_V3_CONSTRAINTS" >/dev/null 2>&1; then
      if [[ -n $IMG_V3_RATIO ]]; then
        jq -e --arg r "$IMG_V3_RATIO" '(.aspectRatios // []) | index($r) != null' <<< "$IMG_V3_CONSTRAINTS" >/dev/null || {
          img_v3_error "Model '$IMG_V3_MODEL' does not accept the ratio '$IMG_V3_RATIO'."
          return 1
        }
      elif [[ $IMG_V3_OP == generate ]]; then
        # Generation only: an edit without --ratio keeps the source framing (as v2).
        IMG_V3_RATIO=$(jq -r '(.aspectRatios // []) | (index("16:9") // 0) as $i | .[$i]' <<< "$IMG_V3_CONSTRAINTS")
      fi
    fi
    jq -e --argjson n "${#IMG_V3_PROMPT}" --argjson d "$IMG_V3_VENICE_PROMPT_LIMIT" \
      '(.promptCharacterLimit // $d) >= $n' <<< "$IMG_V3_CONSTRAINTS" >/dev/null || {
      img_v3_error 'Prompt exceeds the model character limit.'
      return 1
    }
  fi

  limit=$(ev3_field limits.max_prompt)
  if [[ -n $limit ]] && (( ${#IMG_V3_PROMPT} > limit )); then
    img_v3_error "Prompt exceeds the ${limit}-character limit."
    return 1
  fi

  # A multipart edit reuses the source size when it fits the grid.
  if [[ $IMG_V3_PROTOCOL == openai-images-edit && -z $IMG_V3_SIZE && -z $IMG_V3_RATIO ]] \
     && img_v3_option_allowed size \
     && [[ $IMG_V3_INPUT_W =~ ^[1-9][0-9]*$ && $IMG_V3_INPUT_H =~ ^[1-9][0-9]*$ ]] \
     && (( IMG_V3_INPUT_W % 16 == 0 && IMG_V3_INPUT_H % 16 == 0 )); then
    IMG_V3_SIZE="${IMG_V3_INPUT_W}x${IMG_V3_INPUT_H}"
  fi
  return 0
}

# ── Request ─────────────────────────────────────────────────────────────────

img_v3_build_request() {
  local rc
  local prompt="$EV3_WORK/prompt"
  local request="$EV3_WORK/request.json"
  local reference="$EV3_WORK/reference"
  local params

  local extras="$EV3_WORK/extras"

  [[ -f $reference ]] || : > "$reference"
  [[ -f $extras ]] || : > "$extras"
  params=$(jq -c '.params // {}' <<< "$EV3_BLOCK")

  case "$IMG_V3_PROTOCOL" in
    openai-images)
      jq -n \
        --arg m "$IMG_V3_MODEL" \
        --rawfile p "$prompt" \
        --arg s "$IMG_V3_SIZE" \
        --arg r "$IMG_V3_RATIO" \
        --arg t "$IMG_V3_RESOLUTION" \
        --arg f "$IMG_V3_FORMAT" \
        --argjson params "$params" '
        {model: $m, prompt: $p}
        + (if $s != "" then {size: $s} else {} end)
        + (if $r != "" then {aspect_ratio: $r} else {} end)
        + (if $t != "" then {resolution: $t} else {} end)
        + (if $f != "" then {output_format: $f} else {} end)
        + $params
      ' > "$request"
    ;;
    json-images-edit)
      jq -n \
        --arg m "$IMG_V3_MODEL" \
        --rawfile p "$prompt" \
        --rawfile i "$reference" \
        --arg r "$IMG_V3_RATIO" \
        --argjson params "$params" '
        {model: $m, prompt: $p, image: {url: $i}}
        + (if $r != "" then {aspect_ratio: $r} else {} end)
        + $params
      ' > "$request"
    ;;
    openai-responses-image)
      jq -n \
        --arg m "$IMG_V3_MODEL" \
        --rawfile p "$prompt" '
        {
          model: $m,
          input: [{role: "user", content: [{type: "input_text", text: $p}]}],
          tools: [{type: "image_generation"}]
        }
      ' > "$request"
    ;;
    chat-image)
      jq -n \
        --arg m "$IMG_V3_MODEL" \
        --rawfile p "$prompt" \
        --rawfile i "$reference" '
        {
          model: $m,
          messages: [{role: "user", content: (
            if $i == "" then $p
            else [{type: "text", text: $p}, {type: "image_url", image_url: {url: $i}}] end
          )}],
          modalities: ["text", "image"],
          stream: false
        }
      ' > "$request"
    ;;
    openrouter-images)
      jq -n \
        --arg m "$IMG_V3_MODEL" \
        --rawfile p "$prompt" \
        --arg r "$IMG_V3_RATIO" \
        --arg t "$IMG_V3_RESOLUTION" \
        --rawfile i "$reference" \
        --slurpfile extras "$extras" \
        --argjson params "$params" '
        {model: $m, prompt: $p}
        + (if $r != "" then {aspect_ratio: $r} else {} end)
        + (if $t != "" then {resolution: $t} else {} end)
        + (if $i != "" then {input_references: ([$i] + $extras | map({type: "image_url", image_url: {url: .}}))} else {} end)
        + $params
      ' > "$request"
    ;;
    venice-images)
      jq -n \
        --arg m "$IMG_V3_MODEL" \
        --rawfile p "$prompt" \
        --arg r "$IMG_V3_RATIO" \
        --arg t "$IMG_V3_RESOLUTION" \
        --arg f "$IMG_V3_FORMAT" \
        --argjson params "$params" '
        {model: $m, prompt: $p}
        + $params
        + (if $r != "" then {aspect_ratio: $r} else {} end)
        + (if $t != "" then {resolution: $t} else {} end)
        + (if $f != "" then {format: $f} else {} end)
      ' > "$request"
    ;;
    venice-images-edit)
      jq -n \
        --arg m "$IMG_V3_MODEL" \
        --rawfile p "$prompt" \
        --rawfile i "$reference" \
        --slurpfile extras "$extras" \
        --arg r "$IMG_V3_RATIO" \
        --argjson params "$params" '
        (if $extras == [] then {model: $m, prompt: $p, image: ($i | sub("^data:[^;]+;base64,"; ""))}
         else {modelId: $m, prompt: $p, images: ([$i] + $extras)} end)
        + (if $r != "" then {aspect_ratio: $r} else {} end)
        + $params
      ' > "$request"
    ;;
    hf-image)
      jq -n --rawfile p "$prompt" '{inputs: $p}' > "$request"
    ;;
    openai-images-edit)
      return 0   # multipart: the form is the body
    ;;
  esac
  rc=$?
  return "$rc"
}

img_v3_send() {
  local response="$EV3_WORK/response"
  local field key value number
  local -a args ; args=()

  ev3_header_args args
  if [[ $IMG_V3_PROTOCOL == openai-images-edit ]]; then
    field=$(ev3_field image_field)
    [[ ${#IMG_V3_EXTRAS[@]} -eq 0 ]] || field='image[]'
    args+=(
      -F "prompt=<$EV3_WORK/prompt"
      --form-string "model=$IMG_V3_MODEL"
      -F "${field:-image}=@$EV3_WORK/input;type=$IMG_V3_MIME;filename=input"
    )
    for (( number = 1; number <= ${#IMG_V3_EXTRAS[@]}; number++ )); do
      args+=(-F "$field=@$EV3_WORK/extra.$number;type=${IMG_V3_EXTRA_MIMES[number - 1]};filename=extra$number")
    done
    [[ ! -f $EV3_WORK/mask ]] || args+=(-F "mask=@$EV3_WORK/mask;type=image/png;filename=mask.png")
    [[ -z $IMG_V3_SIZE ]] || args+=(--form-string "size=$IMG_V3_SIZE")
    [[ -z $IMG_V3_FORMAT ]] || args+=(--form-string "output_format=$IMG_V3_FORMAT")
    while IFS= read -r -d '' key && IFS= read -r -d '' value; do
      args+=(--form-string "$key=$value")
    done < <(jq -j '(.params // {}) | to_entries[] | .key, "\u0000", (.value | tostring), "\u0000"' <<< "$EV3_BLOCK")
  else
    args+=(-H 'Content-Type: application/json' --data-binary "@$EV3_WORK/request.json")
  fi

  ev3_http "$IMG_V3_PROVIDER" "$IMG_V3_ENDPOINT" "$response" true "${args[@]}"
}

# ── Response ────────────────────────────────────────────────────────────────

# Every documented shape: base64 JSON, URL JSON, Venice images[], Responses
# image_generation output, chat message images with a data URL.
img_v3_result_reference() {
  jq -r '
    def usable: select(type == "string" and length > 0);
    [
      (try (.data[0].b64_json) catch empty),
      (try (.data[0].url) catch empty),
      ((try (.images[0]) catch null) | if type == "string" then . else empty end),
      (try (.images[0].url) catch empty),
      (try ([.output[] | select(.type == "image_generation_call") | .result][0]) catch empty),
      (try (.choices[0].message.images[0].image_url.url) catch empty),
      (try (.image.url) catch empty)
    ] | map(usable) | (.[0] // empty)
  ' "$1" 2>/dev/null
}

img_v3_save() {
  local response="$EV3_WORK/response"
  local output="$EV3_WORK/output"
  local reference extension destination

  if img_v3_probe "$response" >/dev/null 2>&1; then
    cp -- "$response" "$output" || return 1
  else
    jq -e 'type == "object" and (.error == null)' "$response" >/dev/null 2>&1 || {
      img_v3_error 'Provider returned an error object; nothing was published.'
      return 1
    }
    reference=$(img_v3_result_reference "$response") || return 1
    [[ -n $reference ]] || { img_v3_error 'Response carries no image reference.'; return 1; }
    case "$reference" in
      https://*)
        # A link returned by the API: fetched without the provider key.
        ev3_http "$IMG_V3_PROVIDER" "$reference" "$output" false || {
          img_v3_error "Image download failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."
          return 1
        }
      ;;
      data:*) printf '%s' "${reference#*,}" | b64d > "$output" || return 1 ;;
      *)      printf '%s' "$reference" | b64d > "$output" || return 1 ;;
    esac
  fi

  img_v3_probe "$output" >/dev/null 2>&1 || { img_v3_error 'Response is not a valid raster image.'; return 1; }
  img_v3_decodable "$output" || { img_v3_error 'Response image cannot be decoded.'; return 1; }
  case "$(file -b --mime-type "$output")" in
    image/png)  extension=png ;;
    image/jpeg) extension=jpg ;;
    image/webp) extension=webp ;;
    *) img_v3_error 'Unsupported output container.'; return 1 ;;
  esac

  if [[ ${IMG_STRIP_METADATA:-true} == true ]]; then
    command -v exiftool >/dev/null 2>&1 || { img_v3_error 'Missing dependency: exiftool.'; return 1; }
    exiftool -overwrite_original -all= "$output" >/dev/null 2>&1 || {
      img_v3_error 'Metadata stripping failed; output not published.'
      return 1
    }
  fi

  destination=$(ev3_publish "$EV3_WORK" "$output" "$extension") || return 1
  IMG_V3_DEST="$destination"
}

# ── Entry points ────────────────────────────────────────────────────────────

img_v3_run() (
  set -o pipefail
  umask 077

  local IMG_V3_OP="$1"
  shift

  local prompt='' input='' mask='' rc
  local IMG_V3_PROVIDER="${IMAGE_PROVIDER:-}"
  local IMG_V3_MODEL='' IMG_V3_PROTOCOL='' IMG_V3_ENDPOINT='' IMG_V3_CONSTRAINTS=''
  local IMG_V3_SIZE='' IMG_V3_RATIO='' IMG_V3_FORMAT='' IMG_V3_RESOLUTION='' IMG_V3_PROMPT=''
  local IMG_V3_INPUT_W='' IMG_V3_INPUT_H='' IMG_V3_MIME='' IMG_V3_DEST=''
  local EV3_WORK='' EV3_DRY_RUN=false
  local -a IMG_V3_EXTRAS IMG_V3_EXTRA_MIMES ; IMG_V3_EXTRAS=() ; IMG_V3_EXTRA_MIMES=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h) img_v3_help; return 0 ;;
      --prompt|--image|--mask|--provider|--model|--size|--ratio|--format|--resolution)
        [[ $# -ge 2 && -n $2 ]] || { img_v3_error "Missing value for $1."; return 1; }
        case "$1" in
          --prompt)   prompt="$2" ;;
          --image)    if [[ -z $input ]]; then input="$2"; else IMG_V3_EXTRAS+=("$2"); fi ;;
          --mask)     mask="$2" ;;
          --provider) IMG_V3_PROVIDER="$2" ;;
          --model)    IMG_V3_MODEL="$2" ;;
          --size)     IMG_V3_SIZE="$2" ;;
          --ratio)    IMG_V3_RATIO="$2" ;;
          --format)   IMG_V3_FORMAT="$2" ;;
          --resolution) IMG_V3_RESOLUTION="$2" ;;
        esac
        shift 2
      ;;
      --dry-run) EV3_DRY_RUN=true; shift ;;
      --*) img_v3_error "Unknown option: $1"; return 1 ;;
      *)
        [[ -z $prompt ]] || { img_v3_error 'Quote the prompt as one argument.'; return 1; }
        prompt="$1"
        shift
      ;;
    esac
  done

  if [[ -z $IMG_V3_PROVIDER && -r ${STATE_FILE:-} ]]; then
    IMG_V3_PROVIDER=$(jq -r '[.image, .provider] | map(select(type == "string" and length > 0)) | .[0] // empty' "$STATE_FILE")
  fi
  IMG_V3_PROVIDER="${IMG_V3_PROVIDER:-${PROVIDER:-}}"
  [[ -n $IMG_V3_PROVIDER ]] || { img_v3_error 'No image provider selected.'; return 1; }

  case "$IMG_V3_OP" in
    generate)
      prompt="${prompt:-$IMG_V3_DEFAULT_PROMPT}"
      [[ -z $input && -z $mask ]] || { img_v3_error 'Use modify_image for image inputs.'; return 1; }
    ;;
    edit)
      [[ -n $prompt ]] || { img_v3_error 'Editing requires a prompt.'; return 1; }
      [[ -n $input ]] || { img_v3_error 'Editing requires --image FILE.'; return 1; }
    ;;
  esac
  IMG_V3_PROMPT="$prompt"

  img_v3_deps || return 1
  [[ -n ${DATA_STORE:-} ]] || { img_v3_error 'DATA_STORE is not configured.'; return 1; }
  EV3_WORK=$(ev3_workdir images) || { img_v3_error 'Cannot create a private work directory.'; return 1; }
  trap 'rm -rf "$EV3_WORK"' EXIT

  img_v3_resolve || return 1
  printf '%s' "$prompt" > "$EV3_WORK/prompt" || return 1

  if [[ $IMG_V3_OP == edit ]]; then
    img_v3_prepare_input "$input" || return 1
    img_v3_prepare_extras || return 1
    img_v3_prepare_mask "$mask" || return 1
  fi

  img_v3_options || return 1
  img_v3_build_request || return 1
  img_v3_send
  rc=$?
  [[ $rc -ne $EV3_DRY_STOP ]] || return 0
  [[ $rc -eq 0 ]] || {
    img_v3_error "Submission failed (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR}); no retry, no substitution."
    return 1
  }
  img_v3_save || return 1

  if declare -F log_image >/dev/null; then
    log_image "Image created in '$IMG_V3_DEST'."
  fi
  printf '%s\n' "$IMG_V3_DEST"
)

generate_image() { img_v3_run generate "$@"; }
modify_image() { img_v3_run edit "$@"; }

# ── Composition root ────────────────────────────────────────────────────────

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  IMG_V3_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  # shellcheck source=/dev/null
  source "$IMG_V3_ROOT/core.sh" || exit 1
  [[ $(type -t load_libs) == function ]] && load_libs
  case "${1:-}" in
    edit) shift; modify_image "$@" ;;
    --help|-h) img_v3_help ;;
    *) generate_image "$@" ;;
  esac
fi
