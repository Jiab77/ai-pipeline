#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tools/vercel-free-update.sh — Refreshes the vercel_free model list
# ==============================================================================
# The Vercel AI Gateway catalogue (/v1/models) does not say which models the
# monthly free credit covers: only the web models page does ("Free Credit"
# filter). This script reads that page through tools/web-browse.sh and writes
# the model ids to config/vercel-free-models.json, read by core.sh
# (get_provider_models) and by the v3 engines (catalogue "values_file").
#
# The current list is kept when the page cannot be read or the result looks
# wrong: filter not applied, a row without the free credit mark, page not read
# to the end, no model at all, or less than half of the current list
# (--force accepts a shorter list).
#
# Usage: tools/vercel-free-update.sh [--no-tor] [--force] [--dry-run]
#
# Author: Jiab77
# Collaborator: Claude
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x
set -o pipefail

# Config
SOURCE_URL="https://vercel.com/ai-gateway/models?freeTier=true&sortField=releaseDate&npt=true"
SCROLL_STEP=300         # Pixels per step: the table keeps about 11 rows in the DOM
SCROLL_STEPS=120        # 36000 px; the page measured 13494 px for 189 models (2026-12-17)

# Self-Discovery Paths (Dynamic Sandbox & Root Mounting)
AIDE_ROOT="${AIDE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CONFIG_DIR="${AIDE_CONF_DIR:-${AIDE_ROOT}/config}"

# Internals
LIST_FILE="${CONFIG_DIR}/vercel-free-models.json"
BROWSER="${AIDE_ROOT}/tools/web-browse.sh"
NO_TOR=false
FORCE=false
DRY_RUN=false
WORK_DIR=""

# Helpers
die() {
  echo -e "[ERROR] $*" >&2
  exit 1
}

usage() {
  echo -e "Usage: ${0##*/} [options]\n"
  echo "Options:"
  echo "  -h, --help    Print this message and exit"
  echo "  --no-tor      Read the page without Tor"
  echo "  --force       Accept a list shorter than half of the current one"
  echo "  --dry-run     Read the page and report, without writing the list"
  exit 0
}

# Stops the browser started for this run and removes its private folder.
cleanup() {
  if [[ -n $WORK_DIR && -d $WORK_DIR ]]; then
    (cd "$WORK_DIR" && TMPDIR="$WORK_DIR" bash "$BROWSER" --shutdown >/dev/null 2>&1)
    rm -rf "$WORK_DIR"
  fi
}

# Functions
parse_args() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      -h|--help) usage ;;
      --no-tor) NO_TOR=true ; shift ;;
      --force) FORCE=true ; shift ;;
      --dry-run) DRY_RUN=true ; shift ;;
      *) die "Unknown option: $1" ;;
    esac
  done
}

check_deps() {
  command -v jq &>/dev/null || die "Missing dependency: jq"
  [[ -r $BROWSER ]] || die "Missing browser driver: $BROWSER"
  [[ -d $CONFIG_DIR ]] || die "Missing config folder: $CONFIG_DIR"
}

# Browser actions: collect the rows while scrolling (the table is virtualized),
# then report what was read. The free credit column is found by its header.
build_actions() {
  local collect final

  collect='(() => {
    const s = window.__vf = window.__vf || {ids: {}, bad: {}, col: -1};
    if (s.col < 0) {
      s.col = [...document.querySelectorAll("table thead th")].findIndex(h => h.textContent.trim() === "Free Credit");
    }
    for (const r of document.querySelectorAll("table tbody tr")) {
      const td = r.querySelectorAll("td");
      const a = td[0] && td[0].querySelector("a");
      const href = a ? (a.getAttribute("href") || "") : "";
      if (!href.startsWith("/ai-gateway/models/")) continue;
      const id = href.replace(/^\/ai-gateway\/models\//, "");
      const cell = s.col >= 0 ? td[s.col] : null;
      const mark = cell ? [...cell.querySelectorAll("[aria-label],[title]")].map(e => e.getAttribute("aria-label") || e.getAttribute("title")).join(",") : "";
      if (mark.indexOf("Free Credit: Yes") >= 0) { s.ids[id] = 1; } else { s.bad[id] = 1; }
    }
    window.scrollBy(0, __STEP__);
    return Object.keys(s.ids).length;
  })()'
  collect="${collect//__STEP__/$SCROLL_STEP}"

  final='(() => {
    const s = window.__vf || {ids: {}, bad: {}, col: -1};
    return JSON.stringify({
      filter: document.querySelector("button[title=\"Remove Free Credit filter\"]") !== null,
      column: s.col,
      bottom: window.scrollY + window.innerHeight >= document.body.scrollHeight - 2,
      models: Object.keys(s.ids).sort(),
      unmarked: Object.keys(s.bad)
    });
  })()'

  jq -n \
    --arg url "$SOURCE_URL" \
    --arg collect "$collect" \
    --arg final "$final" \
    --argjson steps "$SCROLL_STEPS" \
    --argjson no_tor "$NO_TOR" \
    '{
      url: $url,
      headless: true,
      noTor: $no_tor,
      viewport: {width: 1400, height: 1000},
      actions: (
        [{type: "wait", selector: "table tbody tr", timeout: 15000},
         {type: "wait", timeout: 1000},
         {type: "scroll", direction: "top"}]
        + ([range(0; $steps)] | map([{type: "evaluate", expression: $collect}, {type: "wait", timeout: 500}]) | add)
        + [{type: "evaluate", expression: $final}]
      )
    }'
}

# Reads the page; prints the final report (JSON) on success.
read_page() {
  local out err

  build_actions > "$WORK_DIR/actions.json" || die "Unable to build the browser actions."
  out=$(cd "$WORK_DIR" && TMPDIR="$WORK_DIR" bash "$BROWSER" "file://$WORK_DIR/actions.json" 2>"$WORK_DIR/browser.err")
  if [[ $(jq -r '.success' <<< "$out" 2>/dev/null) != true ]]; then
    # The driver reports a failed start on stderr, its result on stdout.
    err=$(jq -r '.error // empty' <<< "$out" 2>/dev/null)
    [[ -n $err ]] || err=$(grep -m1 '^{"success":false' "$WORK_DIR/browser.err" | jq -r '.error // empty' 2>/dev/null)
    die "The models page could not be read: ${err:-no browser output}"
  fi
  jq -r '.evaluateResults[-1].result // empty' <<< "$out" 2>/dev/null
}

# Refuses a result that does not look like the complete free credit list.
check_report() {
  local report="$1"
  local count old_count unmarked

  jq -e . <<< "$report" >/dev/null 2>&1 || die "Unreadable page report."
  [[ $(jq -r '.filter' <<< "$report") == true ]] || die "The free credit filter is not applied on the page."
  jq -e '.column >= 0' <<< "$report" >/dev/null || die "No \"Free Credit\" column on the page."
  unmarked=$(jq -r '.unmarked | join(" ")' <<< "$report")
  [[ -z $unmarked ]] || die "Rows without the free credit mark: $unmarked"
  [[ $(jq -r '.bottom' <<< "$report") == true ]] || die "The page was not read to the end (raise SCROLL_STEPS)."
  count=$(jq -r '.models | length' <<< "$report")
  [[ $count -gt 0 ]] || die "No model found on the page."

  if [[ -r $LIST_FILE ]]; then
    old_count=$(jq -r '.models | length' "$LIST_FILE" 2>/dev/null)
    if [[ $old_count =~ ^[0-9]+$ && $FORCE == false ]] && (( count * 2 < old_count )); then
      die "Only $count models against $old_count in the current list (--force to accept)."
    fi
  fi
}

# Prints the added and removed ids against the current list.
report_changes() {
  local report="$1"

  if [[ -r $LIST_FILE ]]; then
    jq -r --slurpfile old "$LIST_FILE" '
      (.models - $old[0].models) as $added
      | ($old[0].models - .models) as $removed
      | "\(.models | length) models (+\($added | length) -\($removed | length))",
        ($added[] | "  + \(.)"),
        ($removed[] | "  - \(.)")
    ' <<< "$report"
  else
    jq -r '"\(.models | length) models (new list)"' <<< "$report"
  fi
}

write_list() {
  local report="$1"
  local checked ; checked=$(date -u +%F)

  jq \
    --arg source "$SOURCE_URL" \
    --arg checked "$checked" \
    '{
      source: $source,
      filter: "Free Credit: Yes",
      checked: $checked,
      models: .models
    }' <<< "$report" > "${LIST_FILE}.tmp" || die "Unable to write ${LIST_FILE}.tmp"
  mv -f "${LIST_FILE}.tmp" "$LIST_FILE" || die "Unable to replace $LIST_FILE"
}

# Composition root
parse_args "$@"
check_deps
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/vercel-free.XXXXXX") || die "Unable to create a work folder."
trap cleanup EXIT

REPORT=$(read_page) || exit 1
check_report "$REPORT"
report_changes "$REPORT"
if [[ $DRY_RUN == true ]]; then
  echo "Dry run: $LIST_FILE not written."
else
  write_list "$REPORT"
  echo "Written: $LIST_FILE"
fi
