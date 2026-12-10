#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tests/web/memory-api.sh — offline checks of the A.I.D.E. web memory API
# ==============================================================================
# Starts `php -S` on 127.0.0.1 against a throwaway tree: web/ files are
# symlinked, index.php is copied, and data/memory is a private fixture, so the
# real memory and skills are never read or written.
#
# What it checks
#   - reads and writes stay inside data/memory and data/skills (no traversal)
#   - the explorer can still read and save a .md file (same origin, JSON)
#   - writes are limited to the .md files the explorer lists
#   - CSRF: a cross-origin or text/plain POST must not write. Binding to
#     127.0.0.1 does not prevent it: any page open in the browser can send a
#     "simple" text/plain POST to localhost without a CORS preflight.
#
# Usage: bash tests/web/memory-api.sh [--index FILE]
#   --index FILE  index.php to test (default: web/index.php)
# Exit: 0 = all assertions passed, 1 = at least one failed, 2 = setup error.
# ==============================================================================

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
INDEX="${ROOT}/web/index.php"
if [[ ${1:-} == --index && -n ${2:-} ]]; then INDEX="$2"; fi
command -v php >/dev/null 2>&1 || { printf 'SKIP  php not installed\n'; exit 0; }
command -v curl >/dev/null 2>&1 || { printf 'FATAL: curl is required\n' >&2; exit 2; }
[[ -r $INDEX ]] || { printf 'FATAL: unreadable %s\n' "$INDEX" >&2; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/memory-api.XXXXXX") || exit 2
SERVER_PID=""
cleanup() {
  if [[ -n $SERVER_PID ]]; then kill "$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null; fi
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

mkdir -p "${WORK}/web" "${WORK}/data/memory" "${WORK}/data/skills" "${WORK}/config" || exit 2
for entry in "${ROOT}"/web/* "${ROOT}"/web/.[!.]*; do
  [[ -e $entry ]] || continue
  [[ ${entry##*/} == index.php ]] && continue
  ln -s "$entry" "${WORK}/web/${entry##*/}"
done
cp "$INDEX" "${WORK}/web/index.php" || exit 2
printf 'original\n' > "${WORK}/data/memory/note.md"
printf 'secret\n' > "${WORK}/secret.txt"

# Pick a free port in a range unlikely to be used
PORT=""
for candidate in 18760 18761 18762 18763 18764 18767 18768 18769; do
  if ! (exec 3<>"/dev/tcp/127.0.0.1/${candidate}") 2>/dev/null; then PORT=$candidate; break; fi
done
[[ -n $PORT ]] || { printf 'FATAL: no free port\n' >&2; exit 2; }
php -S "127.0.0.1:${PORT}" -t "${WORK}/web" "${WORK}/web/index.php" >"${WORK}/php.log" 2>&1 &
SERVER_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if (exec 3<>"/dev/tcp/127.0.0.1/${PORT}") 2>/dev/null; then break; fi
  sleep 0.3
done

BASE="http://127.0.0.1:${PORT}"
PASS=0
FAIL=0
pass() { printf 'PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL  %s\n' "$1"; FAIL=$((FAIL + 1)); }
section() { printf '\n-- %s --\n' "$1"; }
http() { curl -s --noproxy '*' --max-time 10 "$@"; }
save() {
  # save <content-type> <origin or ""> <path> <content>
  local -a hdr=(-H "Content-Type: $1")
  if [[ -n $2 ]]; then hdr+=(-H "Origin: $2"); fi
  http -X POST "${BASE}/api/memory/save" "${hdr[@]}" \
    --data "$(jq -cn --arg p "$3" --arg c "$4" '{path:$p, content:$c}')"
}
note() { cat "${WORK}/data/memory/note.md"; }

section "Reads"
out=$(http "${BASE}/api/memory")
if [[ $(jq -r '.files[].path' <<<"$out" 2>/dev/null) == "data/memory/note.md" ]]; then pass "the explorer lists data/memory/note.md"; else fail "listing (${out:0:80})"; fi
out=$(http -G "${BASE}/api/memory/content" --data-urlencode 'path=data/memory/note.md')
if [[ $(jq -r '.content' <<<"$out" 2>/dev/null) == "original" ]]; then pass "a listed file can be read"; else fail "read (${out:0:80})"; fi
out=$(http -G "${BASE}/api/memory/content" --data-urlencode 'path=data/memory/../../secret.txt')
if [[ $out != *secret* ]]; then pass "traversal read is refused"; else fail "traversal read LEAKED secret.txt"; fi

section "Writes"
out=$(save "application/json" "$BASE" "data/memory/../../pwned.md" "x")
if [[ ! -e ${WORK}/pwned.md ]]; then pass "traversal write is refused"; else fail "traversal write SUCCEEDED"; fi
out=$(save "application/json; charset=UTF-8" "$BASE" "data/memory/note.md" "from the UI")
if [[ $(note) == "from the UI" ]]; then pass "same-origin JSON save works (the explorer)"; else fail "same-origin save (${out:0:80})"; fi
out=$(save "application/json" "" "data/memory/tool.sh" "echo hi")
if [[ ! -e ${WORK}/data/memory/tool.sh ]]; then pass "only .md files can be written"; else fail "a non-.md file was WRITTEN (data/memory/tool.sh)"; fi

section "CSRF"
out=$(save "text/plain" "https://evil.example" "data/memory/note.md" "csrf-1")
if [[ $(note) != "csrf-1" ]]; then pass "cross-origin text/plain POST does not write"; else fail "cross-origin text/plain POST WROTE the memory file"; fi
out=$(save "application/json" "https://evil.example" "data/memory/note.md" "csrf-2")
if [[ $(note) != "csrf-2" ]]; then pass "cross-origin JSON POST does not write"; else fail "cross-origin JSON POST WROTE the memory file"; fi
out=$(save "text/plain" "" "data/memory/note.md" "csrf-3")
if [[ $(note) != "csrf-3" ]]; then pass "text/plain POST (no preflight) does not write"; else fail "text/plain POST WROTE the memory file"; fi

printf '\n-- %s passed, %s failed --\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
