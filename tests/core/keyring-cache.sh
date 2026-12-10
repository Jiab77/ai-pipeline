#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034  # globals are read by the sourced core.sh
# ==============================================================================
# tests/core/keyring-cache.sh — offline check of the API key cache and ZDR reset
# ==============================================================================
# Sources core.sh with AIDE_ROOT pointing to a private temp dir, so KEYS_DIR and
# the master key are throwaway and only dummy keys are ever sealed. The human's
# key chest, ~/.creds and config/state.json are never read or written.
#
# What it proves
#   1. load_provider_key decrypts once and marks the cache owner
#   2. per-turn decrypts of the active provider cost zero openssl calls
#   3. another provider is still decrypted from disk
#   4. an analyze_media-style PROVIDER swap never serves the wrong key
#   5. re-sealing the active key invalidates the cache
#   6. /keys on ANOTHER provider keeps the active in-memory key
#   7. /keys on the ACTIVE provider reloads it
#   8. purge clears the cache
#   9. a legacy credentials key is never marked as owned
#  10. ZDR: a provider's own zdr applies only while it is active, and the
#      human's --zdr choice survives every switch
#
# Usage: bash tests/core/keyring-cache.sh
# Exit: 0 = all assertions passed, 1 = at least one failed, 2 = setup error.
# ==============================================================================

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/keyring-cache.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT INT TERM

export AIDE_ROOT="$WORK" AIDE_CONF_DIR="${ROOT}/config"
# core.sh reads $TMPDIR without a default (set_temp_dir)
export TMPDIR="${TMPDIR:-/tmp}"

# shellcheck source=/dev/null
source "${ROOT}/core.sh" >/dev/null 2>&1 || { printf 'FATAL: cannot source core.sh\n' >&2; exit 2; }
# ~/.debug turns xtrace on inside core.sh: keep dummy keys out of any trace anyway
set +x

PASS=0
FAIL=0
CREDENTIALS="${WORK}/no-legacy-creds"
COUNT_FILE="${WORK}/openssl.count"
: > "$COUNT_FILE"

# Count every `openssl enc` call made by core.sh (key derivations are the cost)
openssl() {
  if [[ $1 == enc ]]; then
    printf 'enc\n' >> "$COUNT_FILE"
  fi
  command openssl "$@"
}

enc_calls() {
  local n
  n=$(wc -l < "$COUNT_FILE")
  : > "$COUNT_FILE"
  printf '%s' "${n// /}"
}

check() {
  # check <actual> <expected> <label>
  if [[ $1 == "$2" ]]; then
    printf 'PASS  %s\n' "$3"
    PASS=$((PASS + 1))
  else
    # Dummy values only, but print a prefix rather than the whole value
    printf 'FAIL  %s (got "%s", expected "%s")\n' "$3" "${1:0:24}" "${2:0:24}"
    FAIL=$((FAIL + 1))
  fi
}

section() { printf '\n-- %s --\n' "$1"; }

# --- Fixture: two providers that exist in the active registry -----------------
[[ -r $PROVIDERS_CONFIG ]] || { printf 'FATAL: unreadable registry %s\n' "$PROVIDERS_CONFIG" >&2; exit 2; }
# Remote providers only: set_api_provider requires an https API url
REMOTE='to_entries | map(select((.value.url // "") | startswith("https://")))'
P_ACTIVE=$(jq -r "$REMOTE"' | map(select(.value.default.zdr == false)) | .[0].key // empty' "$PROVIDERS_CONFIG")
P_OTHER=$(jq -r --arg a "$P_ACTIVE" "$REMOTE"' | map(select(.key != $a)) | .[0].key // empty' "$PROVIDERS_CONFIG")
P_ZDR=$(jq -r "$REMOTE"' | map(select(.value.default.zdr == true)) | .[0].key // empty' "$PROVIDERS_CONFIG")
[[ -n $P_ACTIVE && -n $P_OTHER ]] || { printf 'FATAL: registry needs two providers\n' >&2; exit 2; }

PROVIDER="$P_ACTIVE"
init_key_chest >/dev/null 2>&1 || { printf 'FATAL: init_key_chest failed\n' >&2; exit 2; }
encrypt_provider_key "$P_ACTIVE" "dummy-active-AAA"
encrypt_provider_key "$P_OTHER" "dummy-other-BBB"
KEYRING_CIPHER=""
: > "$COUNT_FILE"

section "Key cache (active: ${P_ACTIVE}, other: ${P_OTHER})"

load_provider_key
calls=$(enc_calls)
check "$PROVIDER_API_KEY" "dummy-active-AAA" "1. load_provider_key loads the active key"
check "$PROVIDER_KEY_OWNER" "$P_ACTIVE" "1. cache owner is the active provider"
# 1 probe (one-iteration KDF) + 1 real decrypt; the probe may try up to 3 specs
if (( calls >= 2 && calls <= 4 )); then check ok ok "1. one decrypt + cipher probe (${calls} enc calls)"; else check "$calls" "2..4" "1. enc calls on load"; fi

for _ in 1 2 3 4 5; do key=$(decrypt_provider_key "$P_ACTIVE"); done
check "$key" "dummy-active-AAA" "2. per-turn decrypt returns the cached key"
check "$(enc_calls)" "0" "2. five per-turn decrypts cost zero openssl calls"

key=$(decrypt_provider_key "$P_OTHER")
check "$key" "dummy-other-BBB" "3. another provider is decrypted from disk"
check "$(enc_calls)" "1" "3. exactly one openssl call for it"

saved_provider=$PROVIDER saved_key=$PROVIDER_API_KEY
PROVIDER="$P_OTHER" PROVIDER_API_KEY="dummy-other-BBB"
key=$(decrypt_provider_key "$P_ACTIVE")
check "$key" "dummy-active-AAA" "4. PROVIDER swap never serves the swapped key"
PROVIDER=$saved_provider PROVIDER_API_KEY=$saved_key
: > "$COUNT_FILE"

encrypt_provider_key "$P_ACTIVE" "dummy-active-NEW"
check "$PROVIDER_KEY_OWNER" "" "5. re-sealing the active key invalidates the cache"
check "$(decrypt_provider_key "$P_ACTIVE")" "dummy-active-NEW" "5. the new key is read from disk"

load_provider_key "$P_ACTIVE"
interactive_key_setup "$P_OTHER" <<<'dummy-other-CCC' >/dev/null 2>&1
check "$PROVIDER_API_KEY" "dummy-active-NEW" "6. /keys on another provider keeps the active key"
check "$PROVIDER_KEY_OWNER" "$P_ACTIVE" "6. cache owner is kept"
check "$(decrypt_provider_key "$P_OTHER")" "dummy-other-CCC" "6. the other key is re-sealed"

interactive_key_setup "$P_ACTIVE" <<<'dummy-active-DDD' >/dev/null 2>&1
check "$PROVIDER_API_KEY" "dummy-active-DDD" "7. /keys on the active provider reloads it"
check "$PROVIDER_KEY_OWNER" "$P_ACTIVE" "7. cache owner is set"

purge_all_keys >/dev/null 2>&1
check "$PROVIDER_KEY_OWNER" "" "8. purge clears the cache owner"
check "$(decrypt_provider_key "$P_ACTIVE")" "" "8. no key is served after purge"

printf 'dummy-legacy' > "${WORK}/legacy-creds"
CREDENTIALS="${WORK}/legacy-creds"
load_provider_key "$P_ACTIVE"
check "$PROVIDER_API_KEY" "dummy-legacy" "9. legacy credentials key is loaded"
check "$PROVIDER_KEY_OWNER" "" "9. legacy key is never marked as owned"

section "ZDR reset on provider switch"
if [[ -z $P_ZDR ]]; then
  printf 'SKIP  no provider with default.zdr == true in %s\n' "${PROVIDERS_CONFIG##*/}"
else
  # set_api_provider exits through error() on a bad registry: run each scenario
  # in a subshell so a failure is reported instead of killing the harness.
  # Its return code is not checked: before the fix it ended with `[[ ]] && ...`
  # and returned 1 for every provider without zdr.
  zdr_after() {
    # zdr_after <initial ZDR_ENFORCED> <provider>...  -> ZDR_ENFORCED after each switch
    (
      local p out=""
      ZDR_ENFORCED="$1" ZDR_REQUESTED=""
      shift
      for p in "$@"; do
        set_api_provider "$p" >/dev/null 2>&1
        out+="${ZDR_ENFORCED:-empty} "
      done
      printf '%s' "${out% }"
    )
  }
  check "$(zdr_after false "$P_ACTIVE" "$P_ZDR" "$P_ACTIVE")" "false true false" \
    "10. ${P_ZDR}'s zdr does not stick after switching back to ${P_ACTIVE}"
  check "$(zdr_after true "$P_ACTIVE" "$P_ZDR" "$P_ACTIVE")" "true true true" \
    "10. the human's --zdr survives every switch"
fi

printf '\n-- %s passed, %s failed --\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
