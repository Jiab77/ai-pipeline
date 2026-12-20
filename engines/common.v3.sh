#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034
# ==============================================================================
# engines/common.v3.sh — Shared plumbing of the v3 media engines
# ==============================================================================
# Source-only library. Reads config/providers.v3.json: the config describes
# every provider (endpoints, protocol, models, limits, voices...), the engines
# only implement protocols. No provider name, URL or allowlist lives here.
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.3.0
#
# Contract (all functions prefixed ev3_):
#   ev3_load_block <provider> <block>      — EV3_BLOCK = block JSON (compact)
#   ev3_field <field.path>                 — one field of EV3_BLOCK (raw)
#   ev3_http <provider> <url> <out> <auth> [curl args...]
#   ev3_catalogue <provider>               — EV3_CATALOGUE_FILE = filtered records
#   ev3_resolve_model <provider> <model>   — EV3_MODEL, EV3_RECORD
#   ev3_key <provider>                     — EV3_KEY
#
# Rules implemented once, for every provider:
#   - Tor: USE_TOR is the master switch; then only providers with "tor": true
#     are proxied. A provider without a "tor" field is refused.
#   - Credentials: the key is only sent to an origin that appears in this
#     provider's own config entry. URLs returned by an API (CDN links) are
#     fetched without the key.
#   - ZDR: when ZDR is enforced, a provider is refused unless it declares
#     "default.zdr": true.
#   - Dry run (EV3_DRY_RUN=true): the first request is printed instead of
#     sent; ev3_http returns 3 and the engine stops there. No key is read.
#   - Payloads travel through files (--rawfile, --data-binary @file), never
#     through argv.
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Config
EV3_CONNECT_TIMEOUT="${EV3_CONNECT_TIMEOUT:-10}"   # seconds
EV3_TIMEOUT="${EV3_TIMEOUT:-180}"                  # seconds, per request
EV3_DRY_STOP=3                                     # ev3_http status in dry-run

# Internals
EV3_BLOCK=''            # effective capability block (JSON)
EV3_MODEL=''            # resolved model id
EV3_RECORD=''           # catalogue record of the model (JSON), when known
EV3_KEY=''              # provider key (never printed)
EV3_HTTP_CODE=''        # last HTTP status
EV3_HTTP_ERROR=''       # provider error message of the last failed request
EV3_CATALOGUE_FILE=''   # filtered catalogue records (JSON array)
EV3_ACCOUNT_VALUE=''    # resolved account placeholder value (session cache)
EV3_ACCOUNT_PROVIDER='' # provider the cached value belongs to

# ── Helpers: messages ────────────────────────────────────────────────────────

ev3_error() { printf '%s\n' "$*" >&2; }

# ── Helpers: config ──────────────────────────────────────────────────────────

# ev3_cfg <provider> <field.path> — raw value from the provider entry.
ev3_cfg() {
  local provider="$1"
  local path="$2"

  [[ -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -r --arg p "$provider" --arg f "$path" '
    (.[$p] // {})
    | getpath($f | split(".") | map(if test("^[0-9]+$") then tonumber else . end))
    | if . == null then empty elif type == "string" then . else tojson end
  ' "$PROVIDERS_CONFIG" 2>/dev/null
}

ev3_provider_exists() {
  [[ -n $1 && -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -e --arg p "$1" 'has($p)' "$PROVIDERS_CONFIG" >/dev/null 2>&1
}

# ev3_capable <provider> <capability> — the human switch default.<capability>.
ev3_capable() {
  [[ -n $1 && -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -e --arg p "$1" --arg c "$2" '(.[$p].default[$c] // false) == true' \
    "$PROVIDERS_CONFIG" >/dev/null 2>&1
}

# ev3_load_block <provider> <block> — e.g. voice.tts, image.t2i, video.i2v.
ev3_load_block() {
  local provider="$1"
  local block="$2"

  EV3_BLOCK=''
  [[ -r ${PROVIDERS_CONFIG:-} ]] || return 1
  EV3_BLOCK=$(jq -c --arg p "$provider" --arg b "$block" '
    (.[$p] // {}) | getpath($b | split(".")) | select(type == "object")
  ' "$PROVIDERS_CONFIG" 2>/dev/null) || return 1
  [[ -n $EV3_BLOCK ]]
}

# ev3_field <field.path> — raw field of the effective block; lists and objects as JSON.
ev3_field() {
  jq -r --arg f "$1" '
    getpath($f | split(".") | map(if test("^[0-9]+$") then tonumber else . end))
    | if . == null then empty elif type == "string" then . else tojson end
  ' <<< "${EV3_BLOCK:-{\}}" 2>/dev/null
}

# ev3_field_has <list field> <value> — true when the block list contains <value>.
ev3_field_has() {
  jq -e --arg f "$1" --arg v "$2" '
    (getpath($f | split(".")) // []) | map(tostring) | index($v) != null
  ' <<< "${EV3_BLOCK:-{\}}" >/dev/null 2>&1
}

# ev3_field_is_list <list field> — true when the block declares that list.
ev3_field_is_list() {
  jq -e --arg f "$1" '(getpath($f | split(".")) | type) == "array"' \
    <<< "${EV3_BLOCK:-{\}}" >/dev/null 2>&1
}

# ev3_header_args <array name> — appends the block's static headers as -H.
ev3_header_args() {
  local name="$1"
  local line

  while IFS= read -r -d '' line; do
    [[ -n $line ]] || continue
    eval "$name+=(-H \"\$line\")"
  done < <(jq -j '(.headers // {}) | to_entries[] | "\(.key): \(.value)", "\u0000"' \
    <<< "${EV3_BLOCK:-{\}}" 2>/dev/null)
}

# ev3_protocol_in <protocol> <known...> — closed list check.
ev3_protocol_in() {
  local protocol="$1"
  local known
  shift

  for known in "$@"; do
    [[ $protocol == "$known" ]] && return 0
  done
  return 1
}

# ev3_find_protocol <block> <protocol> — first provider whose block speaks it.
ev3_find_protocol() {
  [[ -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -r --arg b "$1" --arg proto "$2" '
    [to_entries[] | select((.value | getpath($b | split(".")) | .protocol?) == $proto) | .key][0] // empty
  ' "$PROVIDERS_CONFIG" 2>/dev/null
}

# ── Helpers: policy ──────────────────────────────────────────────────────────

# ev3_use_tor <provider> — USE_TOR is the master switch; the provider's own
# "tor" field (true or false, required as in core.sh) decides per request.
# 0 proxy, 1 direct, 2 refused (field missing, or Tor on without a proxy).
ev3_use_tor() {
  local tor

  tor=$(ev3_cfg "$1" tor)
  case "$tor" in
    true|false) ;;
    *) ev3_error "Provider '$1' declares no \"tor\" field (true or false)."; return 2 ;;
  esac
  [[ ${USE_TOR:-true} == true && $tor == true ]] || return 1
  [[ -n ${TOR_PROXY:-} ]] || { ev3_error "Tor is on for '$1' but no proxy is configured."; return 2; }
  return 0
}

# ev3_zdr_ok <provider>
ev3_zdr_ok() {
  [[ ${ZDR_ENFORCED:-false} == true ]] || return 0
  [[ $(ev3_cfg "$1" default.zdr) == true ]]
}

# ev3_origin <url> — scheme://host[:port]
ev3_origin() {
  local url="$1"
  local rest="${url#*://}"

  printf '%s://%s' "${url%%://*}" "${rest%%/*}"
}

# ev3_trusted_origin <provider> <url> — the origin appears in the provider entry.
ev3_trusted_origin() {
  local provider="$1"
  local origin

  origin=$(ev3_origin "$2")
  [[ -r ${PROVIDERS_CONFIG:-} ]] || return 1
  jq -e --arg p "$provider" --arg o "$origin" '
    [(.[$p] // {}) | del(.docs, .api, .keys) | .. | strings
     | select(startswith("https://")) | capture("^(?<o>https://[^/?#]+)").o]
    | index($o) != null
  ' "$PROVIDERS_CONFIG" >/dev/null 2>&1
}

# ev3_key <provider> — EV3_KEY from the local keyring (core.sh).
ev3_key() {
  local provider="$1"

  EV3_KEY=''
  [[ $(ev3_cfg "$provider" auth) != false ]] || return 0
  if [[ ${EV3_DRY_RUN:-false} == true ]]; then
    EV3_KEY='<redacted>'
    return 0
  fi
  declare -F has_provider_key >/dev/null || { ev3_error "Keyring unavailable (core.sh not loaded)."; return 1; }
  has_provider_key "$provider" || { ev3_error "Missing provider key for '$provider'."; return 1; }
  EV3_KEY=$(decrypt_provider_key "$provider") || return 1
  [[ -n $EV3_KEY ]] || { ev3_error "Empty provider key for '$provider'."; return 1; }
  return 0
}

# ── Helpers: JSON ────────────────────────────────────────────────────────────

# ev3_json_path <file> <field.path> — raw value at a dotted path of a JSON file.
ev3_json_path() {
  jq -r --arg f "$2" '
    getpath($f | split(".") | map(if test("^[0-9]+$") then tonumber else . end))
    | if . == null then empty elif type == "string" then . else tojson end
  ' "$1" 2>/dev/null
}

# ── Helpers: account placeholder (e.g. a product id inside the URLs) ─────────

ev3_account_resolve() {
  local provider="$1"
  local endpoint field placeholder check_field check_value out value

  endpoint=$(ev3_cfg "$provider" account.endpoint)
  [[ -n $endpoint ]] || return 0
  [[ $EV3_ACCOUNT_PROVIDER != "$provider" || -z $EV3_ACCOUNT_VALUE ]] || return 0
  [[ ${EV3_DRY_RUN:-false} != true ]] || return 0

  field=$(ev3_cfg "$provider" account.field)
  placeholder=$(ev3_cfg "$provider" account.placeholder)
  check_field=$(ev3_cfg "$provider" account.check.field)
  check_value=$(ev3_cfg "$provider" account.check.value)
  [[ -n $field && -n $placeholder ]] || { ev3_error "Incomplete 'account' block for '$provider'."; return 1; }

  out=$(mktemp) || return 1
  ev3_http_raw "$provider" "$endpoint" "$out" true || {
    rm -f "$out"
    ev3_error "Account lookup failed for '$provider' (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."
    return 1
  }
  if [[ -n $check_field && $(ev3_json_path "$out" "$check_field") != "$check_value" ]]; then
    rm -f "$out"
    ev3_error "Account lookup for '$provider' did not succeed."
    return 1
  fi
  value=$(ev3_json_path "$out" "$field")
  rm -f "$out"
  [[ -n $value && $value =~ ^[A-Za-z0-9_.-]+$ ]] || { ev3_error "Invalid account value for '$provider'."; return 1; }
  EV3_ACCOUNT_PROVIDER="$provider"
  EV3_ACCOUNT_VALUE="$value"
}

# ev3_url <provider> <url> — replaces the account placeholder when resolved.
ev3_url() {
  local provider="$1"
  local url="$2"
  local placeholder

  placeholder=$(ev3_cfg "$provider" account.placeholder)
  if [[ -n $placeholder && $EV3_ACCOUNT_PROVIDER == "$provider" && -n $EV3_ACCOUNT_VALUE ]]; then
    url="${url//$placeholder/$EV3_ACCOUNT_VALUE}"
  fi
  printf '%s' "$url"
}

# ── Transport ────────────────────────────────────────────────────────────────

# ev3_dry_print <url> <auth> [curl args...] — one JSON line on stdout.
ev3_dry_print() {
  local url="$1"
  local auth="$2"
  local arg body='' method=GET
  local -a headers ; headers=()
  local -a parts ; parts=()
  shift 2

  [[ $auth != true ]] || headers+=("Authorization: Bearer <redacted>")
  while [[ $# -gt 0 ]]; do
    arg="$1"
    case "$arg" in
      -H) headers+=("$2"); shift ;;
      --data-binary)
        method=POST
        if [[ $2 == @* ]] && jq -e . "${2#@}" >/dev/null 2>&1; then
          body=$(jq -c 'walk(if type == "string" and length > 96 then .[0:48] + "…<\(length) chars>" else . end)' "${2#@}")
        elif [[ $2 == @* ]]; then
          body=$(jq -cn --arg n "$(wc -c < "${2#@}" | tr -d ' ')" '"<binary \($n) bytes>"')
        else
          body=$(jq -cn --arg b "$2" '$b')
        fi
        shift
      ;;
      -F|--form-string) method=POST; parts+=("$2"); shift ;;
      -X) method="$2"; shift ;;
    esac
    shift
  done
  [[ -n $body ]] || body=null

  jq -cn --arg m "$method" --arg u "$url" --argjson b "$body" \
    --arg h "$(printf '%s\n' "${headers[@]}")" --arg f "$(printf '%s\n' "${parts[@]}")" '
    {dry_run:true, method:$m, url:$u,
     headers:($h | split("\n") | map(select(length > 0))),
     body:$b}
    + (if ($f | length) > 0 then {form:($f | split("\n") | map(select(length > 0)))} else {} end)
  '
}

# ev3_http_raw <provider> <url> <out> <auth> [curl args...] — no dry-run check.
ev3_http_raw() {
  local provider="$1"
  local url="$2"
  local output="$3"
  local auth="$4"
  local code rc
  shift 4

  EV3_HTTP_CODE=''
  [[ $url == https://* ]] || { ev3_error "Refusing a non-HTTPS URL."; return 1; }

  local -a options ; options=(
    --silent --show-error
    --connect-timeout "$EV3_CONNECT_TIMEOUT"
    --max-time "$EV3_TIMEOUT"
    --proto '=https' --proto-redir '=https'
    --output "$output" --write-out '%{http_code}'
  )
  ev3_use_tor "$provider"
  case "$?" in
    0) options+=(--proxy "$TOR_PROXY") ;;
    1) ;;
    *) return 1 ;;
  esac

  if [[ $auth == true ]]; then
    ev3_trusted_origin "$provider" "$url" || {
      ev3_error "Refusing to send the '$provider' key to $(ev3_origin "$url"): origin absent from its config."
      return 1
    }
    [[ -n $EV3_KEY ]] || { ev3_error "No key loaded for '$provider'."; return 1; }
    options+=(-H "Authorization: Bearer $EV3_KEY")
  else
    options+=(--location)
  fi

  EV3_HTTP_ERROR=''
  code=$(curl "${options[@]}" "$@" "$url")
  rc=$?
  EV3_HTTP_CODE="$code"
  [[ $rc -eq 0 ]] || return 1
  case "$code" in
    2??) return 0 ;;
  esac
  ev3_read_error "$output"
  return 1
}

# ev3_read_error <response file> — EV3_HTTP_ERROR: the provider's message, short.
ev3_read_error() {
  EV3_HTTP_ERROR=$(jq -r '
    [.error.message?, .error?, .message?, .detail?, .errors?[0]?.message?]
    | map(select(type == "string" and length > 0)) | .[0] // empty
  ' "$1" 2>/dev/null | head -c 300)
  if [[ -z $EV3_HTTP_ERROR && -s $1 ]]; then
    EV3_HTTP_ERROR=$(head -c 200 "$1" | tr -d '\000' | tr '\n' ' ')
  fi
  return 0
}

# ev3_http <provider> <url> <out> <auth> [curl args...]
# Returns 0 on 2xx, 3 in dry-run (request printed), 1 otherwise.
# A provider with "auth": false never sends a key.
ev3_http() {
  local provider="$1"
  local url="$2"
  local output="$3"
  local auth="$4"
  shift 4

  [[ $(ev3_cfg "$provider" auth) != false ]] || auth=false
  if [[ ${EV3_DRY_RUN:-false} == true ]]; then
    ev3_dry_print "$url" "$auth" "$@"
    return "$EV3_DRY_STOP"
  fi
  if [[ $auth == true && -z $EV3_KEY ]]; then
    ev3_key "$provider" || return 1
  fi
  ev3_account_resolve "$provider" || return 1
  url=$(ev3_url "$provider" "$url")
  ev3_http_raw "$provider" "$url" "$output" "$auth" "$@"
}

# ── Catalogue ────────────────────────────────────────────────────────────────

# ev3_catalogue <provider> — fetches and filters the block's model catalogue.
# Records come from the root array or from .data; filters are plain data:
# [{field: "a.b", values: [...]}], all must match; a list field matches when
# it contains one of the values; a path step on a list maps over its items.
# {field, values_file: "name.json"} takes its values from the .models list of
# that file, next to the providers config; a missing or empty list is an error.
ev3_catalogue() {
  local provider="$1"
  local url source query auth raw rc filters list file

  url=$(ev3_field catalogue.url)
  if [[ -z $url ]]; then
    source=$(ev3_field catalogue.source)
    url=$(ev3_cfg "$provider" "${source:-models}")
  fi
  [[ -n $url ]] || { ev3_error "No catalogue URL for '$provider'."; return 1; }
  query=$(ev3_field catalogue.query)
  auth=$(ev3_field catalogue.auth)
  [[ $auth == false ]] || auth=true

  filters=$(jq -c '.catalogue.filters // []' <<< "$EV3_BLOCK")
  while IFS= read -r list; do
    [[ -n $list ]] || continue
    file="${PROVIDERS_CONFIG%/*}/$list"
    if ! jq -e '(.models | type) == "array" and (.models | length) > 0' "$file" >/dev/null 2>&1; then
      ev3_error "Unreadable or empty model list '$file' for '$provider'."
      return 1
    fi
    filters=$(jq -c --arg n "$list" --slurpfile l "$file" \
      'map(if .values_file == $n then {field, values: $l[0].models} else . end)' <<< "$filters")
  done < <(jq -r '.[].values_file // empty' <<< "$filters")

  raw="$EV3_WORK/catalogue.raw"
  EV3_CATALOGUE_FILE="$EV3_WORK/catalogue.json"
  ev3_http "$provider" "${url}${query}" "$raw" "$auth"
  rc=$?
  case "$rc" in
    0) ;;
    "$EV3_DRY_STOP") return "$rc" ;;
    *) ev3_error "Catalogue lookup failed for '$provider' (HTTP ${EV3_HTTP_CODE:-none}${EV3_HTTP_ERROR:+: $EV3_HTTP_ERROR})."; return 1 ;;
  esac

  jq -c --argjson filters "$filters" '
    # A path step on a list applies to every element: "a.type" on [{type: x}] -> [x].
    def at($f): reduce ($f | split("."))[] as $s (.;
      if type == "array" then (if ($s | test("^[0-9]+$")) then .[$s | tonumber] else map(.[$s]?) end)
      elif type == "object" then .[$s]
      else null end);
    def match($r; $flt):
      ($r | at($flt.field)) as $v
      | if ($v | type) == "array" then any($v[]; . as $x | $flt.values | index($x) != null)
        else ($flt.values | index($v)) != null end;
    (if type == "array" then . else (.data // []) end)
    | map(. as $r | select(all($filters[]; match($r; .))))
    | map(. + {id: (.id // .modelId)})
  ' "$raw" > "$EV3_CATALOGUE_FILE" 2>/dev/null || {
    ev3_error "Unreadable catalogue for '$provider'."
    return 1
  }
}

# ev3_resolve_model <provider> <requested> [selector]
# Static list (block.models) → the requested model must be listed, unless the
# block routes unlisted models to a variant. No list but a catalogue → the
# model must be in it. Neither → an explicit model is trusted.
# Without a requested model: block.default, else the first catalogue record
# (or the first one accepted by <selector>, a jq filter given by the engine).
ev3_resolve_model() {
  local provider="$1"
  local model="$2"
  local selector="${3:-.}"
  local static default by rc

  EV3_MODEL=''
  EV3_RECORD=''
  static=$(ev3_field models)
  default=$(ev3_field default)
  by=$(ev3_field variants_by)

  if [[ -n $model && -n $static ]]; then
    if ! ev3_field_has models "$model" && [[ $by != listed ]]; then
      ev3_error "Model '$model' is not listed for '$provider'."
      return 1
    fi
  elif [[ -z $model && -n $default ]]; then
    model="$default"
  fi

  # A catalogue is read when the model must be discovered or checked, or
  # when a variant is chosen from its record.
  if [[ $(ev3_field catalogue) != '' ]] && [[ -z $static || ( -n $by && $by != listed ) ]]; then
    ev3_catalogue "$provider"
    rc=$?
    if [[ $rc -eq $EV3_DRY_STOP ]]; then
      # Dry run: no network; the model stays symbolic.
      EV3_MODEL="${model:-<first catalogue model>}"
      return 0
    fi
    [[ $rc -eq 0 ]] || return 1
    if [[ -n $model ]]; then
      EV3_RECORD=$(jq -c --arg m "$model" 'map(select(.id == $m))[0] // empty' "$EV3_CATALOGUE_FILE")
      [[ -n $EV3_RECORD ]] || { ev3_error "Model '$model' is absent from the '$provider' catalogue."; return 1; }
    else
      EV3_RECORD=$(jq -c "[.[] | select($selector)][0] // empty" "$EV3_CATALOGUE_FILE")
      [[ -n $EV3_RECORD ]] || { ev3_error "No suitable model in the '$provider' catalogue."; return 1; }
      model=$(jq -r '.id' <<< "$EV3_RECORD")
    fi
  fi

  [[ -n $model ]] || { ev3_error "No model for '$provider': set a default, a catalogue, or pass --model."; return 1; }
  EV3_MODEL="$model"
}

# ev3_apply_variant — merges block.variants[<key>] into EV3_BLOCK, where the key
# is "listed"/"unlisted" or the value of block.variants_by in the model record.
ev3_apply_variant() {
  local by key

  by=$(ev3_field variants_by)
  [[ -n $by ]] || return 0
  if [[ $by == listed ]]; then
    if ev3_field_has models "$EV3_MODEL"; then key=listed; else key=unlisted; fi
  elif [[ -n $EV3_RECORD ]]; then
    key=$(jq -r --arg f "$by" 'getpath($f | split(".")) // empty' <<< "$EV3_RECORD")
  else
    key=''
  fi

  if [[ -n $key ]] && jq -e --arg k "$key" '.variants | has($k)' <<< "$EV3_BLOCK" >/dev/null 2>&1; then
    EV3_BLOCK=$(jq -c --arg k "$key" '(. + .variants[$k]) | del(.variants, .variants_by)' <<< "$EV3_BLOCK")
  elif [[ $by != listed ]]; then
    if [[ ${EV3_DRY_RUN:-false} == true ]]; then
      EV3_BLOCK=$(jq -c 'del(.variants, .variants_by)' <<< "$EV3_BLOCK")
      return 0
    fi
    ev3_error "Model '$EV3_MODEL' matches no variant (${by}: '${key:-none}')."
    return 1
  else
    EV3_BLOCK=$(jq -c 'del(.variants, .variants_by)' <<< "$EV3_BLOCK")
  fi
  return 0
}

# ── Media ────────────────────────────────────────────────────────────────────

# ev3_workdir <family> — private directory under DATA_STORE/<family>.
ev3_workdir() {
  local family="$1"
  local dir

  [[ -n ${DATA_STORE:-} ]] || return 1
  mkdir -p "$DATA_STORE/$family" || return 1
  dir=$(mktemp -d "$DATA_STORE/$family/$(date +%Y%m%d-%H%M%S).XXXXXX") || return 1
  printf '%s' "$dir"
}

# ev3_publish <work> <file> <extension> — moves the artefact next to <work>.
ev3_publish() {
  local work="$1"
  local file="$2"
  local extension="$3"
  local destination

  [[ -n $work && -n $extension && -f $file && ! -L $file ]] || return 1
  destination="${work%/*}/${work##*/}.$extension"
  mv "$file" "$destination" || return 1
  printf '%s' "$destination"
}

# ev3_le <value> <bytes> — little-endian printf escapes (\xHH...).
ev3_le() {
  local value="$1"
  local bytes="$2"
  local out='' i

  for ((i = 0; i < bytes; i++)); do
    out+=$(printf '\\x%02x' $(( (value >> (8 * i)) & 255 )))
  done
  printf '%s' "$out"
}

# ev3_wav_header <sample_rate> <channels> <bits> <data_bytes> — 44-byte RIFF header.
ev3_wav_header() {
  local rate="$1"
  local channels="$2"
  local bits="$3"
  local size="$4"
  local block=$(( channels * bits / 8 ))
  local byte_rate=$(( rate * block ))
  local format

  format="RIFF$(ev3_le $(( size + 36 )) 4)WAVEfmt $(ev3_le 16 4)$(ev3_le 1 2)$(ev3_le "$channels" 2)"
  format+="$(ev3_le "$rate" 4)$(ev3_le "$byte_rate" 4)$(ev3_le "$block" 2)$(ev3_le "$bits" 2)data$(ev3_le "$size" 4)"
  # shellcheck disable=SC2059
  printf "$format"
}

# ev3_wrap_pcm <pcm file> <wav file> — uses block.pcm {sample_rate, channels, bits}.
ev3_wrap_pcm() {
  local pcm="$1"
  local wav="$2"
  local rate channels bits size

  rate=$(ev3_field pcm.sample_rate)
  channels=$(ev3_field pcm.channels)
  bits=$(ev3_field pcm.bits)
  [[ $rate =~ ^[0-9]+$ && $channels =~ ^[0-9]+$ && $bits =~ ^[0-9]+$ ]] || {
    ev3_error "Headerless PCM needs block.pcm {sample_rate, channels, bits}."
    return 1
  }
  size=$(wc -c < "$pcm" | tr -d ' ')
  { ev3_wav_header "$rate" "$channels" "$bits" "$size" ; cat -- "$pcm" ; } > "$wav"
}

ev3_audio_valid() {
  [[ -s $1 ]] || return 1
  grep -qx audio < <(ffprobe -v error -select_streams a:0 \
    -show_entries stream=codec_type -of csv=p=0 "$1" 2>/dev/null)
}

ev3_audio_ext() {
  local format

  format=$(ffprobe -v error -show_entries format=format_name -of csv=p=0 "$1" 2>/dev/null) || return 1
  case "$format" in
    *mp3*) printf 'mp3' ;;
    *wav*) printf 'wav' ;;
    *flac*) printf 'flac' ;;
    *ogg*|*opus*) printf 'ogg' ;;
    *aac*) printf 'aac' ;;
    *ipod*|*m4a*|*mov*|*mp4*) printf 'm4a' ;;
    *) return 1 ;;
  esac
  return 0
}

ev3_strip_audio() {
  ffmpeg -nostdin -hide_banner -loglevel error -y -i "$1" \
    -map 0:a -map_metadata -1 -map_chapters -1 -c:a copy "$2"
}

# ── Language (shared by voice and speech) ────────────────────────────────────

ev3_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# ev3_language [explicit] — ISO-639-1 code or 'auto'.
#   explicit > AUDIO_LANG > state.json .lang > LANG; 'auto' means "keep looking".
ev3_language() {
  local candidate locale

  for candidate in "$(ev3_lower "${1:-}")" "$(ev3_lower "${AUDIO_LANG:-}")"; do
    [[ -n $candidate && $candidate != auto ]] || continue
    [[ $candidate =~ ^[a-z]{2}$ ]] || {
      ev3_error "Language must be an ISO-639-1 code (two letters, e.g. fr) or 'auto', not '$candidate'."
      return 1
    }
    printf '%s' "$candidate"
    return 0
  done

  if [[ -r ${STATE_FILE:-} ]]; then
    candidate=$(ev3_lower "$(jq -r '.lang // empty' "$STATE_FILE" 2>/dev/null)")
    if [[ $candidate =~ ^[a-z]{2}$ ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  fi

  locale="${LC_ALL:-${LANG:-}}"
  locale=${locale%%[._@]*}
  locale=$(ev3_lower "${locale%%_*}")
  if [[ $locale =~ ^[a-z]{2}$ ]]; then
    printf '%s' "$locale"
    return 0
  fi
  printf '%s' auto
}
