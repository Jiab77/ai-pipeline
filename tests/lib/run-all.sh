#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tests/lib/run-all.sh — offline checks of the lib/ primitives
# ==============================================================================
# Sections: base64 (against coreutils), sha256 (against known vectors),
# nightmare (round trips, binary/NUL safety, refusal of bad hex), timeout
# (status, deadline, stdin, and the no-GNU-timeout fallback).
# No network, no key, nothing outside a private temp dir is written.
#
# Usage: bash tests/lib/run-all.sh
# Exit: 0 = all assertions passed, 1 = at least one failed, 2 = setup error.
# ==============================================================================

set -o pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${ROOT}/lib"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/lib-tests.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT INT TERM

for lib in base64 sha256 nightmare timeout; do
  # shellcheck source=/dev/null
  source "${LIB}/${lib}.sh" || { printf 'FATAL: cannot source lib/%s.sh\n' "$lib" >&2; exit 2; }
done

PASS=0
FAIL=0
pass() { printf 'PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL  %s\n' "$1"; FAIL=$((FAIL + 1)); }
check() { if [[ $1 == "$2" ]]; then pass "$3"; else fail "$3 (got '${1:0:40}', expected '${2:0:40}')"; fi; }
section() { printf '\n-- %s --\n' "$1"; }

# Binary fixture with NUL bytes, high bytes and newlines
printf 'a\000b\377\nc\001\r\n' > "${WORK}/bin.dat"
head -c 4096 /dev/urandom >> "${WORK}/bin.dat"

section "base64"
for s in "" "f" "fo" "foo" "foobar" "line1
line2"; do
  check "$(printf '%s' "$s" | b64e)" "$(printf '%s' "$s" | base64 | tr -d '\n')" "b64e matches coreutils for '${s//$'\n'/\\n}'"
done
enc=$(b64e < "${WORK}/bin.dat")
if [[ $enc != *$'\n'* ]]; then pass "b64e output is a single line (4 KB input)"; else fail "b64e output is a single line"; fi
if cmp -s "${WORK}/bin.dat" <(printf '%s' "$enc" | b64d); then pass "b64e | b64d round-trips binary with NUL bytes"; else fail "binary round trip"; fi

section "sha256"
check "$(printf '' | _sha256sum)" "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" "empty input vector"
check "$(printf 'abc' | _sha256sum)" "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" "'abc' vector"
# Reference: openssl, present wherever core.sh runs (the keyring needs it)
ref=$(openssl dgst -sha256 < "${WORK}/bin.dat" | sed 's/^.*= *//')
check "$(_sha256sum < "${WORK}/bin.dat")" "$ref" "binary input matches openssl dgst"
out=$(printf 'abc' | _sha256sum)
if [[ $out =~ ^[0-9a-f]{64}$ ]]; then pass "output is one normalized 64-char hex line"; else fail "normalized output"; fi

section "nightmare"
for s in "hello" "Jarvis 2026 !?" "line1
line2" "ÀÉÎõü — ✓"; do
  check "$(nm_decode "$(nm_encode "$s")")" "$s" "string round trip '${s//$'\n'/\\n}'"
done
if cmp -s "${WORK}/bin.dat" <(nm_enc_stream < "${WORK}/bin.dat" | nm_dec_stream); then pass "stream round trip of binary with NUL bytes"; else fail "binary stream round trip"; fi
if [[ $(nm_encode "hello") != "hello" && $(nm_encode "hello") != "$(printf 'hello' | b64e)" ]]; then pass "output differs from plain text and plain base64"; else fail "output is obfuscated"; fi

# Regression (lib/nightmare.sh): non-hex input used to "decode" with status 0
if printf 'zz' | nm_hex_dec_stream >/dev/null 2>&1; then fail "non-hex input is refused"; else pass "non-hex input is refused"; fi
if printf 'abc' | nm_hex_dec_stream >/dev/null 2>&1; then fail "odd-length hex is refused"; else pass "odd-length hex is refused"; fi
check "$(printf '4a 61\n72' | nm_hex_dec_stream)" "Jar" "whitespace inside hex is ignored"
# A legacy master key is plain base64: it must NOT decode as Nightmare
legacy=$(head -c 32 /dev/urandom | b64e)
if nm_decode "$legacy" >/dev/null 2>&1; then
  # Possible only if its ROT13/ROT5 unwrapping happens to give valid hex
  hex=$(printf '%s' "$legacy" | b82_dec_stream 2>/dev/null)
  if [[ -n $hex && $hex != *[!0-9a-fA-F]* && $(( ${#hex} % 2 )) -eq 0 ]]; then pass "legacy base64 key is refused (valid hex by chance)"; else fail "legacy base64 key is refused"; fi
else
  pass "legacy base64 key is refused"
fi

section "timeout"
_timeout 5 true; check "$?" "0" "returns 0 for a fast command"
_timeout 5 sh -c 'exit 7'; check "$?" "7" "preserves the command status"
_timeout 1 sleep 5; check "$?" "124" "returns 124 on deadline"
check "$(printf 'piped' | _timeout 5 cat)" "piped" "forwards stdin"

# Fallback path: a PATH without GNU timeout forces the Bash watchdog
mkdir -p "${WORK}/nobin"
for tool in mktemp sleep rm cat sh; do
  ln -s "$(command -v "$tool")" "${WORK}/nobin/${tool}"
done
fallback() (
  # shellcheck disable=SC2123  # deliberate: a PATH without GNU timeout
  PATH="${WORK}/nobin"
  command -v timeout >/dev/null 2>&1 && exit 99
  "$@"
)
fallback _timeout 5 sh -c 'exit 3'; rc=$?
if [[ $rc == 99 ]]; then
  fail "fallback: GNU timeout still reachable"
else
  check "$rc" "3" "fallback preserves the command status"
  start=$SECONDS
  fallback _timeout 1 sleep 5; rc=$?
  check "$rc" "124" "fallback returns 124 on deadline"
  if (( SECONDS - start <= 3 )); then pass "fallback kills the command on time"; else fail "fallback kills the command on time"; fi
  check "$(printf 'piped' | fallback _timeout 5 cat)" "piped" "fallback forwards stdin"
  leftovers=$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'aide-timeout.*' -newer "${WORK}/bin.dat" 2>/dev/null | wc -l)
  check "${leftovers// /}" "0" "fallback removes its marker files"
fi

printf '\n-- %s passed, %s failed --\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
