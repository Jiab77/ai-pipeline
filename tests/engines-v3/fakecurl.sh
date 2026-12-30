# shellcheck shell=bash
# ==============================================================================
# tests/engines-v3/fakecurl.sh — offline stand-in for curl
# ==============================================================================
# Sourced, then exported with `export -f curl` so engine subprocesses use it.
# Records each request as one JSON line (secrets redacted) and writes a
# plausible response. Nothing leaves the machine.
#
# Env: EV3T_FX (fixtures dir), EV3T_LOG (jsonl file),
#      EV3T_MODEL (catalogue model id), EV3T_TYPE (restrict catalogue "type"),
#      EV3T_ARRAY=1 (catalogue as a root array), EV3T_HFTASK (fal mapping task).
# ==============================================================================

curl() {
  local out='' url='' proxy=false wout=0 arg
  local -a hdr ; hdr=()
  local -a data ; data=()
  local -a other ; other=()

  while (($#)); do
    arg=$1
    case $arg in
      --output|-o) out=$2; shift ;;
      --write-out|-w) wout=1; shift ;;
      -H|--header) hdr+=("$2"); shift ;;
      -d|--data|--data-binary|--data-raw|--data-urlencode) data+=("D:$2"); shift ;;
      -F|--form|--form-string) data+=("F:$2"); shift ;;
      -X|--request) other+=("X=$2"); shift ;;
      --proxy|-x) proxy=true; shift ;;
      --connect-timeout|--max-time|--proto|--proto-redir|--retry|-A|--user-agent) shift ;;
      -*) other+=("$arg") ;;
      *) url=$arg ;;
    esac
    shift
  done

  # Body summary: inline JSON for @files that are JSON, size for binaries.
  local body='' item file
  for item in "${data[@]}"; do
    case $item in
      D:@*)
        file=${item#D:@}
        if jq -e . "$file" >/dev/null 2>&1; then
          body+=$(jq -c 'walk(if type == "string" and length > 120 then (.[0:40] + "…<" + (length | tostring) + " chars>") else . end)' "$file")
        else
          body+="<binary $(wc -c < "$file" | tr -d ' ') bytes>"
        fi
      ;;
      D:*) body+=$(printf '%s' "${item#D:}" | head -c 400) ;;
      F:*=@*) body+=" [form ${item#F:}]" ;;
      F:*) body+=" [form $(printf '%s' "${item#F:}" | head -c 200)]" ;;
    esac
  done

  local header headers='' audio_in=false
  for header in "${hdr[@]}"; do
    case $header in
      [Aa]uthorization:*|[Xx]-api-key:*|[Xx]-goog-api-key:*) header="${header%%:*}: <redacted>" ;;
      [Cc]ontent-[Tt]ype:\ audio/*) audio_in=true ;;
    esac
    headers+="$header; "
  done

  jq -cn --arg url "$url" --arg h "$headers" --arg b "$body" --arg o "${other[*]}" \
    --argjson p "$proxy" '{url: $url, headers: $h, body: $b, flags: $o, tor: $p}' >> "$EV3T_LOG"

  # ── Response ──
  local fx="$EV3T_FX" png pcm status
  png=$(base64 < "$fx/img.png" | tr -d '\n')
  pcm=$(base64 < "$fx/tone.pcm" | tr -d '\n')
  [[ -n $out ]] || out=/dev/stdout
  case $url in
    *venice.ai*|*fal*|*huggingface*) status=COMPLETED ;;
    *) status=completed ;;
  esac

  case $url in
    */speech-json)
      jq -n --arg a "$(base64 < "$fx/tone.mp3" | tr -d '\n')" '{audio_data: $a}' > "$out"
    ;;
    */audio/speech|*speech-model*|*/v1/tts*)
      if [[ $url == *speech-model* ]]; then
        jq -n --arg a "$(base64 < "$fx/tone.mp3" | tr -d '\n')" '{audio: $a}' > "$out"
      else
        cp "$fx/tone.mp3" "$out"
      fi
    ;;
    */video/retrieve|*/content*|*/stream|*cdn.example*) cp "$fx/clip.mp4" "$out" ;;
    *hf-inference/models/*)
      if [[ $audio_in == true ]]; then
        printf '{"text":"hello world"}' > "$out"
      else
        cp "$fx/img.png" "$out"
      fi
    ;;
    *expand=inferenceProviderMapping*)
      jq -n --arg t "${EV3T_HFTASK:-text-to-video}" \
        '{inferenceProviderMapping: {"fal-ai": {status: "live", task: $t, providerId: "fal-ai/wan/test"}}}' > "$out"
    ;;
    */images/models|*/videos/models|*/audio/speech/models|*/audio/transcriptions/models)
      # Per-capability catalogues: modalities as objects, generation limits.
      jq -n --arg m "${EV3T_MODEL:-test-model}" '{data: [{
        id: $m,
        input_modalities: [{type: "text"}, {type: "image"}, {type: "audio"}],
        output_modalities: [{type: "image"}, {type: "video"}],
        supported_durations: [5, 10], supported_frame_images: ["first_frame"],
        supported_resolutions: ["720p"], supported_aspect_ratios: ["16:9"],
        supported_parameters: {input_references: {type: "range", min: 0, max: 14}}
      }]}' > "$out"
    ;;
    */models|*/models\?*|*/models/)
      # One record per known type so every catalogue filter finds the model.
      jq -n --arg m "${EV3T_MODEL:-test-model}" --arg only "${EV3T_TYPE:-}" '
        ["text","image","inpaint","tts","asr","video","language","speech","transcription"]
        | map(select($only == "" or . == $only)) as $t
        | ["text-to-video","image-to-video","video"] as $vt
        | ["text-to-image","image-to-image","automatic-speech-recognition","text-to-speech","text-to-video","image-to-video"] as $pt
        | [ $t[] as $type | $vt[] as $mt | $pt[] as $tag | {
            id: $m, modelId: $m, type: $type, pipeline_tag: $tag,
            tags: ["image-generation", "text-to-video", "image-to-video"],
            video_capabilities: {supported_operations: ["text-to-video", "image-to-video"],
              supported_durations_seconds: [5, 10], supported_resolutions: ["720p"], supported_aspect_ratios: ["16:9"]},
            architecture: {input_modalities: ["text","image","audio","video"], output_modalities: ["text","image","audio","speech","video","transcription"]},
            input_modalities: ["text","image","audio","video"], output_modalities: ["text","image","speech","transcription","video"],
            model_spec: {constraints: {model_type: $mt, video_input: ($mt == "video"), resolutions: ["720p"],
              durations: (if $mt == "video" then ["Auto"] else ["5s","10s"] end), aspect_ratios: (if $mt == "video" then [] else ["16:9"] end)}}
          } ]
        | if ($ENV.EV3T_ARRAY // "") == "1" then . else {data: .} end' > "$out"
    ;;
    *)
      jq -n --arg png "$png" --arg pcm "$pcm" --arg st "$status" '{
        id: "job-1", queue_id: "job-1", request_id: "job-1", task_id: "job-1", jobId: "job-1", batch_id: "job-1",
        status: $st, task_status: "SUCCESS", videoId: "vid-1",
        response_url: "https://cdn.example/res",
        text: "hello world",
        data: [{b64_json: $png, url: "https://cdn.example/img.png"}],
        video_result: [{url: "https://cdn.example/v.mp4"}],
        video: {url: "https://cdn.example/v.mp4"},
        videos: [{type: "url", url: "https://cdn.example/v.mp4"}],
        operation: {gatewayJobId: "job-1"},
        output: [{type: "image_generation_call", result: $png}],
        choices: [{message: {role: "assistant", content: "hello world",
          audio: {data: $pcm, transcript: "hello world"},
          images: [{type: "image_url", image_url: {url: ("data:image/png;base64," + $png)}}]}}]
      }' > "$out"
    ;;
  esac
  if [[ $wout == 1 ]]; then printf '200'; fi
  return 0
}
