#!/usr/bin/env bash
# shellcheck disable=SC2016  # jq programs and bash -c scripts in single quotes
# ==============================================================================
# tests/providers/vercel_free.sh — offline check of the vercel_free model list
# ==============================================================================
# The models the monthly free credit covers come from
# config/vercel-free-models.json, refreshed by tools/vercel-free-update.sh
# (the Vercel catalogue does not tell them apart). Checks:
#   1. config: every vercel_free media block narrows by that list;
#   2. core: get_provider_models keeps only the listed models, and without a
#      list refuses before any request;
#   3. engines: ev3_catalogue resolves "values_file"; the STT block keeps only
#      the recorded-audio models among the listed ones;
#   4. tools/vercel-free-update.sh: writes a good list and keeps the current
#      one on every refused result (fake browser driver).
# Sandbox roots with private config/, data/ and keys/; fake catalogue and fake
# driver. Nothing leaves the machine; no key is used.
#
# Usage: bash tests/providers/vercel_free.sh     (exit 0 = all OK)
# ==============================================================================

[[ -e $HOME/.debug ]] && set -x

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vfree-tests.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
ROOT="$WORK/root"           # parts 2-3: repo symlinks, private config/data/keys
UROOT="$WORK/uroot"         # part 4: fake driver in tools/, private config/
FX="$WORK/fx"

pass=0 fail=0
check() {
  if [[ $2 == "$3" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$3" "$2"
  fi
}

# ---- sandboxes and fixtures --------------------------------------------------
mkdir -p "$ROOT/data" "$ROOT/keys" "$UROOT/tools" "$UROOT/config" "$FX" "$WORK/tmp" || exit 1
for entry in "$REPO"/* "$REPO"/.[!.]*; do
  case ${entry##*/} in data|keys|config|.git) continue ;; esac
  [[ -e $entry ]] && ln -s "$entry" "$ROOT/${entry##*/}"
done
cp -R "$REPO/config" "$ROOT/config" || exit 1

cat > "$FX/catalogue.json" <<'EOF'
{"object": "list", "data": [
  {"id": "free/img", "type": "image", "tags": ["image-generation"]},
  {"id": "paid/img", "type": "image", "tags": ["image-generation"]},
  {"id": "free/chat", "type": "language", "tags": []},
  {"id": "paid/chat", "type": "language", "tags": []},
  {"id": "free/video", "type": "video", "video_capabilities": {"supported_operations": ["text-to-video", "image-to-video"]}},
  {"id": "paid/video", "type": "video", "video_capabilities": {"supported_operations": ["text-to-video", "image-to-video"]}},
  {"id": "free/voice", "type": "speech"},
  {"id": "paid/voice", "type": "speech"},
  {"id": "openai/whisper-1", "type": "transcription", "tags": ["open-weights"]},
  {"id": "spacexai/grok-stt", "type": "transcription", "tags": ["websocket-transcription"]},
  {"id": "paid/stt", "type": "transcription"}
]}
EOF
LIST='{"models": ["free/img", "free/chat", "free/video", "free/voice", "openai/whisper-1", "spacexai/grok-stt"]}'
printf '%s\n' "$LIST" > "$ROOT/config/vercel-free-models.json"

# ---- 1. config (repository, read only) ---------------------------------------
for block in image.t2i video.t2v video.i2v voice.tts voice.stt; do
  got=$(jq -r --arg b "$block" '
    .vercel_free | getpath($b | split(".")) | .catalogue.filters // []
    | any(.values_file == "vercel-free-models.json")' "$REPO/config/providers.v3.json" 2>/dev/null)
  check "config: vercel_free $block narrows by the free list" "$got" "true"
done
got=$(jq -r '(.models | type) == "array" and (.models | length) > 0' "$REPO/config/vercel-free-models.json" 2>/dev/null)
check "config: config/vercel-free-models.json holds a model list" "$got" "true"
got=$(jq -r --slurpfile l "$REPO/config/vercel-free-models.json" '
  [.vercel_free | (.image, .video, .voice) // {} | .[] | .default // empty
   | select(. as $d | $l[0].models | index($d) | not)] | join(" ")' "$REPO/config/providers.v3.json" 2>/dev/null)
check "config: every vercel_free block default is in the free list" "$got" ""

# ---- 2. core: get_provider_models --------------------------------------------
core_models() {   # <provider> -> "rc:<rc> called:<yes|no> ids:<sorted ids>"
  AIDE_ROOT="$ROOT" TMPDIR="$WORK/tmp" FX="$FX" bash -c '
    cd "$AIDE_ROOT" || exit 1
    # shellcheck source=/dev/null
    source core.sh >/dev/null 2>&1
    set +x
    curl_wrapper() { : > "$FX/called"; cat "$FX/catalogue.json"; }
    BACKEND=external
    USE_TOR=false
    rm -f "$FX/called"
    out=$(get_provider_models "$1" 2>/dev/null)
    rc=$?
    called=no
    [[ -e $FX/called ]] && called=yes
    printf "rc:%s called:%s ids:%s" "$rc" "$called" "$(jq -r "[.data[].id] | sort | join(\" \")" <<< "$out" 2>/dev/null)"
  ' _ "$1"
}
check "core: vercel_free keeps the listed models only" "$(core_models vercel_free)" \
  "rc:0 called:yes ids:free/chat free/img free/video free/voice openai/whisper-1 spacexai/grok-stt"
check "core: vercel (paid) is not narrowed" "$(core_models vercel | cut -d' ' -f1-2)" "rc:0 called:yes"
check "core: vercel (paid) keeps the whole catalogue" "$(core_models vercel | sed 's/.*ids://' | wc -w | tr -d ' ')" "11"
printf '{"models": []}\n' > "$ROOT/config/vercel-free-models.json"
check "core: an empty list is refused" "$(core_models vercel_free | cut -d' ' -f1)" "rc:1"
rm -f "$ROOT/config/vercel-free-models.json"
check "core: no list, no models and no request" "$(core_models vercel_free)" "rc:1 called:no ids:"
printf '%s\n' "$LIST" > "$ROOT/config/vercel-free-models.json"

# ---- 3. engines: ev3_catalogue with values_file ------------------------------
engine_models() {   # <block path> -> "rc:<rc> ids:<ids in catalogue order>"
  mkdir -p "$WORK/ev3"
  PROVIDERS_CONFIG="$ROOT/config/providers.v3.json" EV3_WORK="$WORK/ev3" FX="$FX" bash -c '
    # shellcheck source=/dev/null
    source "$2/engines/common.v3.sh"
    set +x
    ev3_http() { cp "$FX/catalogue.json" "$3"; }
    EV3_BLOCK=$(jq -c --arg b "$1" ".vercel_free | getpath(\$b | split(\".\"))" "$PROVIDERS_CONFIG")
    ev3_catalogue vercel_free 2>"$EV3_WORK/err"
    rc=$?
    printf "rc:%s ids:%s" "$rc" "$(jq -r "map(.id) | join(\" \")" "$EV3_CATALOGUE_FILE" 2>/dev/null)"
  ' _ "$1" "$REPO"
}
check "engines: t2i, free image models only"  "$(engine_models image.t2i)" "rc:0 ids:free/img"
check "engines: t2v, free video models only"  "$(engine_models video.t2v)" "rc:0 ids:free/video"
check "engines: i2v, free video models only"  "$(engine_models video.i2v)" "rc:0 ids:free/video"
check "engines: tts, free speech models only" "$(engine_models voice.tts)" "rc:0 ids:free/voice"
check "engines: stt, free AND recorded-audio" "$(engine_models voice.stt)" "rc:0 ids:openai/whisper-1"
rm -f "$ROOT/config/vercel-free-models.json"
check "engines: no list, refused" "$(engine_models image.t2i | cut -d' ' -f1)" "rc:1"
check "engines: no list, clear message" \
  "$(grep -c 'Unreadable or empty model list' "$WORK/ev3/err")" "1"
printf '%s\n' "$LIST" > "$ROOT/config/vercel-free-models.json"

# ---- 4. tools/vercel-free-update.sh with a fake driver -----------------------
# The fake driver prints the report in $FAKE_REPORT the way web-browse.sh
# prints its result, or fails to start like it does (error JSON on stderr).
cat > "$UROOT/tools/web-browse.sh" <<'EOF'
#!/usr/bin/env bash
[[ $1 == --shutdown ]] && exit 0
if [[ $FAKE_SCENARIO == start-fail ]]; then
  echo '{"success":false,"error":"Failed to initialize remote debugger connection on port 9222"}' >&2
  exit 1
fi
jq -c --rawfile r "$FAKE_REPORT" '{success: true, error: null, evaluateResults: [{index: 0, result: ($r | rtrimstr("\n"))}]}' -n
EOF
LISTF="$UROOT/config/vercel-free-models.json"

report() {   # <filter> <bottom> <unmarked json> <ids...>
  local filter="$1" bottom="$2" unmarked="$3"
  shift 3
  jq -cn --argjson f "$filter" --argjson b "$bottom" --argjson u "$unmarked" \
    '{filter: $f, column: 10, bottom: $b, models: ($ARGS.positional | sort), unmarked: $u}' \
    --args "$@" > "$FX/report.json"
}
update() {   # [options] -> "rc:<rc>" ; output in $FX/update.out
  AIDE_ROOT="$UROOT" TMPDIR="$WORK/tmp" FAKE_REPORT="$FX/report.json" \
    bash "$REPO/tools/vercel-free-update.sh" "$@" > "$FX/update.out" 2>&1
  printf 'rc:%s' "$?"
}
list_ids() { jq -r '.models | join(" ")' "$LISTF" 2>/dev/null; }

report true true '[]' a/1 a/2 a/3 a/4
check "update: a good page writes the list" "$(update) $(list_ids)" "rc:0 a/1 a/2 a/3 a/4"
check "update: the list records its source" "$(jq -r '.filter' "$LISTF")" "Free Credit: Yes"
report false true '[]' a/1 a/2 a/3 a/4 a/5
check "update: filter not applied, refused" "$(update) $(list_ids)" "rc:1 a/1 a/2 a/3 a/4"
report true true '["p/x"]' a/1 a/2 a/3 a/4 a/5
check "update: unmarked row, refused" "$(update) $(list_ids)" "rc:1 a/1 a/2 a/3 a/4"
report true false '[]' a/1 a/2 a/3 a/4 a/5
check "update: page not read to the end, refused" "$(update) $(list_ids)" "rc:1 a/1 a/2 a/3 a/4"
report true true '[]'
check "update: no model, refused" "$(update) $(list_ids)" "rc:1 a/1 a/2 a/3 a/4"
report true true '[]' a/1
check "update: less than half, refused" "$(update) $(list_ids)" "rc:1 a/1 a/2 a/3 a/4"
check "update: less than half with --force" "$(update --force) $(list_ids)" "rc:0 a/1"
report true true '[]' a/1 a/5
check "update: --dry-run writes nothing" "$(update --dry-run) $(list_ids)" "rc:0 a/1"
check "update: --dry-run reports the changes" "$(grep -c '^  + a/5$' "$FX/update.out")" "1"
check "update: changes are reported" "$(update) $(grep -c '^  + a/5$' "$FX/update.out") $(list_ids)" "rc:0 1 a/1 a/5"
check "update: driver start failure, refused" \
  "$(FAKE_SCENARIO=start-fail update) $(grep -c 'Failed to initialize remote debugger' "$FX/update.out") $(list_ids)" "rc:1 1 a/1 a/5"
check "update: no work folder left behind" "$(find "$WORK/tmp" -maxdepth 1 -name 'vercel-free.*' | wc -l | tr -d ' ')" "0"

printf '%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
