#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tests/jarnet-selftest.sh — JARNET 1.1 conformance test harness
# ==============================================================================
# Measures protocol conformance and invariants using either a disposable local
# node or an explicitly selected remote peer.
#
# Author: Jiab77
# Collaborator: Jarvis
# Contract: JARNET.md 1.1, section 13 and related invariants
#
# Usage:
#   bash tests/jarnet-selftest.sh
#   bash tests/jarnet-selftest.sh --url <onion>
#   bash tests/jarnet-selftest.sh --port 18099
#
# Peer writes require JR_PEER_WRITE=1.
# The status/doctor test needs the pipeline Tor ControlPort (config/torrc); it is
# skipped, not failed, when that port is unreachable.
# Real-Tor security tests require JR_TEST_TOR=1.
# Output: PASS/FAIL per test; exit 0 only when all required tests pass.
# ==============================================================================

set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Engine location: 1.x-dev (plugins/jarnet/) or 2.0.0-wip (bash/plugins/); JR_ENGINE forces one.
ENGINE="${JR_ENGINE:-}"
if [[ -z $ENGINE ]]; then
  for ENGINE in "${HERE}/../plugins/jarnet/jarnet.sh" "${HERE}/../bash/plugins/jarnet.sh"; do
    [[ -r $ENGINE ]] && break
  done
fi
PORT="${JR_PORT:-18099}"
URL=""            # remote peer mode
# Tor SOCKS endpoint derived from config/torrc — single source of truth (mirrors load_tor_config).
[[ -r "${HERE}/../config/torrc" ]] || { echo "FATAL: config/torrc not readable" >&2; exit 1; }
SOCKS="${JR_SOCKS:-127.0.0.1:$(grep -v "#" "${HERE}/../config/torrc" | grep -m1 "SOCKSPort" | cut -d' ' -f2)}"
CTRL_PORT="$(grep -v "#" "${HERE}/../config/torrc" | grep -m1 "ControlPort" | cut -d' ' -f2)"
MODE="local"
PEER_WRITE="${JR_PEER_WRITE:-0}"
PIDFILE=""
PASS=0; FAIL=0; SKIP=0
usage() {
  cat <<'EOF'
Usage: bash tests/jarnet-selftest.sh [--url <onion>] [--port <port>]

Run the JARNET 1.1 conformance tests against a disposable local node by default.

Options:
  --url <onion>   Test an explicit remote peer through Tor.
  --port <port>   Select the disposable local listener port.
  -h, --help      Print this help and exit.

Environment:
  JR_ENGINE       JarNet engine path (default: plugins/jarnet/jarnet.sh, else bash/plugins/jarnet.sh).
  JR_PORT         Default local port (18099).
  JR_SOCKS        Tor SOCKS endpoint for peer mode (default: derived from config/torrc).
  JR_PEER_WRITE=1 Enable tests that write to a remote peer.
  JR_TEST_TOR=1   Enable disposable real-Tor security tests.
EOF
}

while (($#)); do
  case $1 in
    --url)  URL="${2:?url}"; URL="${URL#http://}"; URL="${URL%%/*}"; MODE="peer"; shift 2 ;;
    --port) PORT="${2:?port}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

command -v curl >/dev/null 2>&1 || { echo "curl missing" >&2; exit 2; }
command -v jq   >/dev/null 2>&1 || { echo "jq missing"   >&2; exit 2; }
[[ -r $ENGINE ]] || { echo "engine not found: $ENGINE" >&2; exit 2; }

# -- disposable node (§ 11.1: conformance is measured on a node identified as
#    disposable, never by swapping the engine of a node in service) ---------
JN_DIR=""
OWN_ADDR="${URL%%.onion}"
OTHER_ADDR=$(printf 'b%.0s' $(seq 56))    # well-formed, someone else's
if [[ $MODE == "local" ]]; then
  command -v socat >/dev/null 2>&1 || { echo "socat missing (local mode)" >&2; exit 2; }
  JN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/jarnet-conformance.XXXXXX")"
  export JARNET_DIR="$JN_DIR" JR_LPORT="$PORT"
  export JR_READ_TMO="${JR_READ_TMO:-3}"
  printf 'selftest' > "${JN_DIR}/.alias"
  mkdir -p "${JN_DIR}/keys"
  OWN_ADDR=$(printf 'a%.0s' $(seq 56))      # well-formed v3 name, this node's own
  printf '%s\n' "$OWN_ADDR" > "${JN_DIR}/keys/selftest.addr"
  if curl -s --max-time 1 "http://127.0.0.1:${PORT}/ping" >/dev/null 2>&1; then
    echo "port ${PORT} already in use -- pick another one (--port)" >&2; exit 2
  fi
  socat "TCP-LISTEN:${PORT},bind=127.0.0.1,reuseaddr,fork" "EXEC:bash ${ENGINE} serve" >/dev/null 2>&1 &
  PIDFILE=$!
  trap 'kill "$PIDFILE" 2>/dev/null; [[ -n ${JN_DIR:-} ]] && rm -rf "$JN_DIR"' EXIT
  sleep 0.6
  BASE="http://127.0.0.1:${PORT}"
  CURL=(curl -s --max-time 30)
else
  [[ $OWN_ADDR =~ ^[a-z2-7]{56}$ ]] || { echo "invalid peer onion (56 base32 expected)" >&2; exit 2; }
  BASE="http://${URL}"
  CURL=(curl -s --max-time 60 --proxy "socks5h://${SOCKS}")
  PREFLIGHT_CURL=(curl -s --max-time 10 --proxy "socks5h://${SOCKS}")
fi

t()    { printf "%-56s" "$1"; }
ok()   { printf 'PASS\n'; PASS=$((PASS+1)); }
ko()   { printf 'FAIL  %s\n' "${1:-}"; FAIL=$((FAIL+1)); }
skip() { printf 'SKIP  %s\n' "${1:-}"; SKIP=$((SKIP+1)); }

# http <path> -> "code<TAB>body"
http() {
  local out
  out=$("${CURL[@]}" -w '\n%{http_code}' "${BASE}${1}" 2>/dev/null) || true
  printf '%s\t%s' "$(printf '%s' "${out##*$'\n'}" | tr -dc '0-9')" "${out%$'\n'*}"
}

b64url() { printf '%s' "$1" | base64 | tr -d '\n=' | tr '/+' '_-'; }

env_of() {  # <type> [sid] [extra-json]
  jq -cn --arg t "$1" --arg s "${2:-selftest-sid}" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson x "${3:-{\}}" \
    '{v:1, type:$t, from:"selftest", ts:$ts, sid:$s, mid:("st-" + ($ts|gsub("[^0-9]";""))), re:"", body:"hello"} + $x'
}

# R2: a freshly REGISTERED onion may not be REACHABLE yet. Preflight is a
# bounded wait, never a conformance verdict; its timeout exits WITHOUT judging.
if [[ $MODE == "peer" ]]; then
  reach_for="${JR_REACH_WAIT:-60}"
  [[ $reach_for =~ ^[0-9]+$ ]] || reach_for=60
  deadline=$(( $(date +%s) + reach_for ))
  TEST_CURL=("${CURL[@]}")
  CURL=("${PREFLIGHT_CURL[@]}")
  reach_ok=0
  while (( $(date +%s) <= deadline )); do
    IFS=$'\t' read -r pc pb < <(http "/ping")
    if [[ $pc == 200 ]] && jq -e '.ok==true' <<< "$pb" >/dev/null 2>&1; then
      reach_ok=1
      break
    fi
    sleep 2
  done
  CURL=("${TEST_CURL[@]}")
  if (( reach_ok == 0 )); then
    echo "UNREACHABLE during ${reach_for}s preflight — no conformance verdict (R2)."
    exit 2
  fi
fi

echo "-- JARNET CONFORMANCE · engine: $(basename "$ENGINE") · target: ${BASE} --"
echo

# -- § 13 (a) -- the ping route answers, and it declares its `engine` --------
t "§13 (a)  /ping -> 200 + ok:true + engine"
IFS=$'\t' read -r c b < <(http "/ping")
if [[ $c == 200 ]] && jq -e '.ok == true' <<< "$b" >/dev/null 2>&1; then
  if jq -e 'has("engine")' <<< "$b" >/dev/null 2>&1; then ok; else ko "engine missing (§5)"; fi
else ko "code=$c body=${b:0:80}"; fi

# -- § 3 / § 5 -- ping is a first-class command, with input validation -------
t "§3       ping <peer>: invalid address refused before network"
ping_bad=$(bash "$ENGINE" ping "notanaddress" 2>/dev/null); ping_rc=$?
if (( ping_rc == 3 )) && jq -e '.ok==false and .issue=="refused" and .error=="invalid or unknown peer: not in your peers, nor a 56-character address"'      <<< "$ping_bad" >/dev/null 2>&1; then ok
else ko "rc=$ping_rc out=${ping_bad:0:100}"; fi

# -- § 13 (b) -- a type outside the closed list is refused, not ignored ------
t "§13 (b)  unknown type -> unknown_type"
IFS=$'\t' read -r c b < <(http "/say/$(b64url "$(env_of "xyz")")")
if [[ $c == 200 ]] && jq -e '.ok==false and .error=="unknown_type"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- UTF-8 -- Content-Length is octets, not characters ---------------------
t "§4       UTF-8 refusal -> complete body, octet Content-Length"
utf_sid='sîd-é'
IFS=$'\t' read -r c b < <(http "/say/$(b64url "$(env_of "xyz" "$utf_sid")")")
if [[ $c == 200 ]] && jq -e --arg s "$utf_sid"      '.ok==false and .error=="unknown_type" and .sid==$s' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:100}"; fi

# -- § 13 (c) -- the ceiling is measured on the RAW path --------------------
t "§13 (c)  path > 16 384 -> too_large"
bigrc=$(head -c 17000 /dev/zero | tr '\0' 'A')
IFS=$'\t' read -r c b < <(http "/say/${bigrc}")
if [[ $c == 200 ]] && jq -e '.ok==false and .error=="too_large"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- § 13 (d) -- invalid JSON after decoding -------------------------------
t "§13 (d)  invalid JSON -> invalid_envelope"
IFS=$'\t' read -r c b < <(http "/say/$(b64url '{"v":1,"type":')")
if [[ $c == 200 ]] && jq -e '.ok==false and .error=="invalid_envelope"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- § 7.4 -- no success ack unless the buffer write really happened -------
t "§7.4     inbox append failure -> storage_error, never ok:true"
if [[ $MODE == "peer" ]]; then skip "requires a disposable unwritable inbox"
else
  mkdir "${JN_DIR}/inbox.jsonl" 2>/dev/null   # a directory: append must fail
  E_STORE=$(env_of "msg" "st-store")
  IFS=$'\t' read -r c b < <(http "/say/$(b64url "$E_STORE")")
  if [[ $c == 200 ]] && jq -e '.ok==false and .error=="storage_error"' <<< "$b" >/dev/null 2>&1; then ok
  else ko "code=$c body=${b:0:100}"; fi
  rmdir "${JN_DIR}/inbox.jsonl" 2>/dev/null
fi

# -- § 8.2 / 1.1 -- an ack is FIVE fields: four plus the verdict -----------
t "§8.2     ack = 5 fields, not one more"
E1=$(env_of "msg" "st-ack")
if [[ $MODE == "peer" && $PEER_WRITE != 1 ]]; then skip "writes one message into the live peer (JR_PEER_WRITE=1 to opt in)"
else
  IFS=$'\t' read -r c b < <(http "/say/$(b64url "$E1")")
  keys=$(jq -r 'if type=="object" then (keys|sort|join(",")) else "" end' <<< "$b" 2>/dev/null)
  if [[ $c == 200 ]] && [[ $keys == "ack_ts,ok,re,rx_ts,sid" ]]; then ok
  else ko "code=$c keys=$keys"; fi
fi

# -- § 9.1 / 1.1 -- duplicate: recorded content, fresh timestamps ----------
t "§9.1     duplicate -> same re/sid, fresh ack_ts"
if [[ $MODE == "peer" ]]; then skip "destructive on a live peer"
else
  sleep 2   # separate the two receptions by more than a second: without it a
            # replayed ack and a fresh ack are indistinguishable
  before=$(wc -l < "${JN_DIR}/inbox.jsonl" 2>/dev/null || echo 0)
  IFS=$'\t' read -r c b2 < <(http "/say/$(b64url "$E1")")
  after=$(wc -l < "${JN_DIR}/inbox.jsonl" 2>/dev/null || echo 0)
  same_re=$(jq -r --argjson a "$b" '.re == $a.re and .sid == $a.sid' <<< "$b2" 2>/dev/null)
  fresh=$(jq -r --argjson a "$b" '.ack_ts > $a.ack_ts' <<< "$b2" 2>/dev/null)
  if [[ $same_re == true && $fresh == true && $before == "$after" ]]; then ok
  else ko "re/sid=$same_re fresh_ack_ts=$fresh buffer_delta=$((after-before))"; fi
fi

# -- § 9.1 -- concurrent duplicates: lookup + append is atomic -------------
t "§9.1     concurrent duplicate -> exactly one inbox entry"
if [[ $MODE == "peer" ]]; then skip "concurrent writes into a live buffer"
else
  E_CONC=$(env_of "msg" "st-concurrent")
  P_CONC="/say/$(b64url "$E_CONC")"
  conc_dir="${JN_DIR}/concurrent"
  mkdir -p "$conc_dir"
  conc_pids=()
  for i in 1 2 3 4 5 6; do
    http "$P_CONC" > "${conc_dir}/${i}" & conc_pids+=("$!")
  done
  wait "${conc_pids[@]}"
  conc_ok=1
  for i in 1 2 3 4 5 6; do
    IFS=$'\t' read -r cc cb < "${conc_dir}/${i}" || true
    [[ $cc == 200 ]] && jq -e '.ok==true' <<< "$cb" >/dev/null 2>&1 || conc_ok=0
  done
  entries=$(jq -sc --arg sid "st-concurrent"     '[.[] | select(.k=="received" and .envelope.sid==$sid)] | length' "${JN_DIR}/inbox.jsonl")
  rm -rf "$conc_dir"
  if (( conc_ok == 1 && entries == 1 )); then ok
  else ko "acks_ok=$conc_ok inbox_entries=$entries"; fi
fi

# -- § 8.3 / 1.1 -- the 408 is the only case with no body ------------------
t "§8.3     408 (nothing read) -> empty body, no ack"
if [[ $MODE == "peer" ]]; then skip "not triggerable cleanly from a distance"
else
  resp=$( { sleep 0.4; } | socat - "TCP:127.0.0.1:${PORT}" 2>/dev/null )
  head_line=$(printf '%s' "$resp" | head -n1 | tr -d '\r')
  body=$(printf '%s' "$resp" | sed -n '/^\r$/,$p' | tail -n +2)
  if [[ $head_line == *" 408 "* && -z $body ]]; then ok
  else ko "status='${head_line}' body='${body:0:40}'"; fi
fi

# -- § 5 -- 404 reserved for an absent route -------------------------------
t "§5       unknown route -> 404"
IFS=$'\t' read -r c b < <(http "/nope")
if [[ $c == 404 ]]; then ok; else ko "code=$c"; fi

# -- § 6 / § 12 (a) -- invalid reply_to refused AT ENTRY -------------------
t "§12 (a)  invalid reply_to -> refused at entry"
IFS=$'\t' read -r c b < <(http "/say/$(b64url "$(env_of "msg" "st-rto" '{"reply_to":"not-an-onion"}')")")
if [[ $c == 200 ]] && jq -e '.ok==false and .error=="invalid_envelope"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- § 12 (a) -- the wire is strict: the suffix is human-CLI sugar only ----
t "§12 (a)  reply_to with .onion suffix -> invalid_envelope"
suffix_extra=$(jq -cn --arg rto "${OTHER_ADDR}.onion" '{reply_to:$rto}')
IFS=$'\t' read -r c b < <(http "/say/$(b64url "$(env_of "msg" "st-rto-suffix" "$suffix_extra")")")
if [[ $c == 200 ]] && jq -e '.ok==false and .error=="invalid_envelope"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- § 5 -- order of controls is normative: too_large BEFORE the rest ------
t "§5       long path + invalid reply_to -> too_large"
big_body=$(head -c 13000 /dev/zero | tr '\0' 'B')
big_extra=$(jq -cn --arg body "$big_body" '{reply_to:"not-an-onion",body:$body}')
big_rto=$(b64url "$(env_of "msg" "st-large-rto" "$big_extra")")
IFS=$'\t' read -r c b < <(http "/say/${big_rto}")
if [[ $c == 200 ]] && jq -e '.error=="too_large"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- § 12 (c) -- reply_to pointing at my own address: a loop, at entry ------
t "§12 (c)  reply_to = own address -> invalid_envelope"
IFS=$'\t' read -r c b < <(http "/say/$(b64url "$(env_of "msg" "st-loop" "{\"reply_to\":\"${OWN_ADDR}\"}")")")
if [[ $c == 200 ]] && jq -e '.ok==false and .error=="invalid_envelope"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- § 12 (a) control -- a well-formed reply_to passes entry ----------------
t "§12 (a)+ well-formed reply_to passes entry"
if [[ $MODE == "peer" ]]; then skip "would write into a live buffer"
else
  IFS=$'\t' read -r c b < <(http "/say/$(b64url "$(env_of "msg" "st-rto-ok" "{\"reply_to\":\"${OTHER_ADDR}\"}")")")
  if [[ $c == 200 ]] && jq -e '.ok==true' <<< "$b" >/dev/null 2>&1; then ok
  else ko "code=$c body=${b:0:80}"; fi
fi

# -- § 6 -- sid is required, eta included ------------------------------------
t "§6       eta without sid -> invalid_envelope"
IFS=$'\t' read -r c b < <(http "/say/$(b64url "$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{v:1,type:"eta",from:"selftest",ts:$ts,re:$ts,body:"late"}')")")
if [[ $c == 200 ]] && jq -e '.ok==false and .error=="invalid_envelope"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- § 8.3 -- an empty decoded payload has its own code ----------------------
t "§8.3     /say/ empty payload -> unreadable_payload"
IFS=$'\t' read -r c b < <(http "/say/")
if [[ $c == 200 ]] && jq -e '.ok==false and .error=="unreadable_payload"' <<< "$b" >/dev/null 2>&1; then ok
else ko "code=$c body=${b:0:80}"; fi

# -- § 7.4 / § 12 -- the reply path (local buffer business, dry-run) --------
TGT_R=$(printf 'c%.0s' $(seq 56))
SID_R="st-reply"; M1="2026-01-01T00:00:01Z"; M2="2026-01-01T00:00:02Z"

t "§7.4     reply: sid = session, re = ts of the LAST message"
if [[ $MODE == "peer" ]]; then skip "local-buffer business"
else
  jq -cn --arg ts "$M1" --arg sid "$SID_R" \
    '{k:"received",rx_ts:$ts,envelope:{v:1,type:"msg",from:"peerX",ts:$ts,sid:$sid,mid:"m1",body:"one"}}' \
    >> "${JN_DIR}/inbox.jsonl"
  jq -cn --arg ts "$M2" --arg sid "$SID_R" \
    '{k:"received",rx_ts:$ts,envelope:{v:1,type:"msg",from:"peerX",ts:$ts,sid:$sid,mid:"m2",body:"two"}}' \
    >> "${JN_DIR}/inbox.jsonl"
  out=$(JR_DRY=1 bash "$ENGINE" reply "$SID_R" "$TGT_R" "answer" 2>/dev/null)
  if jq -e --arg s "$SID_R" --arg re "$M2" \
       '.ok==true and .envelope.sid==$s and .envelope.re==$re' <<< "$out" >/dev/null 2>&1; then ok
  else ko "out=${out:0:100}"; fi
fi

t "§12 (b)  second reply to the SAME message -> refused"
if [[ $MODE == "peer" ]]; then skip "local-buffer business"
else
  out=$(JR_DRY=1 bash "$ENGINE" reply "$SID_R" "$TGT_R" "answer again" 2>/dev/null)
  if jq -e '.ok==false and .issue=="refused"' <<< "$out" >/dev/null 2>&1; then ok
  else ko "out=${out:0:100}"; fi
fi

t "§12 (b)+ an older message of the session stays answerable (ts)"
if [[ $MODE == "peer" ]]; then skip "local-buffer business"
else
  out=$(JR_DRY=1 bash "$ENGINE" reply "$SID_R" "$TGT_R" "late answer" "$M1" 2>/dev/null)
  if jq -e --arg re "$M1" '.ok==true and .envelope.re==$re' <<< "$out" >/dev/null 2>&1; then ok
  else ko "out=${out:0:100}"; fi
fi

# -- § 12 (b) -- the single-use bound is atomic across concurrent CLI -----
t "§12 (b)  concurrent reply to one message -> exactly one accepted"
if [[ $MODE == "peer" ]]; then skip "local-buffer business"
else
  SID_RC="st-reply-race"; TS_RC="2026-01-01T00:00:03Z"
  jq -cn --arg ts "$TS_RC" --arg sid "$SID_RC"     '{k:"received",rx_ts:$ts,envelope:{v:1,type:"msg",from:"peerX",ts:$ts,sid:$sid,mid:"race",body:"race"}}'     >> "${JN_DIR}/inbox.jsonl"
  rc_dir="${JN_DIR}/reply-race"
  mkdir -p "$rc_dir"
  reply_pids=()
  for i in 1 2; do
    # stderr apart: a debug trace (~/.debug) must not pollute the JSON verdict
    ( JR_DRY=1 bash "$ENGINE" reply "$SID_RC" "$TGT_R" "concurrent" "$TS_RC"         > "${rc_dir}/out${i}" 2> "${rc_dir}/err${i}"; printf '%s\n' "$?" > "${rc_dir}/rc${i}" ) &
    reply_pids+=("$!")
  done
  wait "${reply_pids[@]}"
  r1=$(<"${rc_dir}/rc1"); r2=$(<"${rc_dir}/rc2")
  o1=$(<"${rc_dir}/out1"); o2=$(<"${rc_dir}/out2")
  if (( (r1 == 0 && r2 == 6) || (r1 == 6 && r2 == 0) )); then
    if { jq -e '.ok==true' <<< "$o1" >/dev/null 2>&1 && jq -e '.error=="already answered this message"' <<< "$o2" >/dev/null 2>&1; }        || { jq -e '.ok==true' <<< "$o2" >/dev/null 2>&1 && jq -e '.error=="already answered this message"' <<< "$o1" >/dev/null 2>&1; }; then ok
    else ko "unexpected reply JSON"; fi
  else ko "rc1=$r1 rc2=$r2"; fi
  rm -rf "$rc_dir"
fi

# -- § 4 -- the engine's OWN lifecycle: up -> ping -> down (no orphan) ------
t "§4       up -> the engine's listener serves -> down, no orphan"
if [[ $MODE == "peer" ]]; then skip "lifecycle of a live peer is its owner's business"
else
  LP2=$((PORT+1))
  upout=$(JR_LPORT=$LP2 bash "$ENGINE" up --offline 2>/dev/null)
  pong=$(curl -s --max-time 3 "http://127.0.0.1:${LP2}/ping" 2>/dev/null)
  JR_LPORT=$LP2 bash "$ENGINE" down >/dev/null 2>&1
  left=$(pgrep -f "TCP-LISTEN:${LP2}," 2>/dev/null | head -n1)
  if jq -e '.ok==true' <<< "$upout" >/dev/null 2>&1 \
     && jq -e '.ok==true' <<< "${pong:-\"\"}" >/dev/null 2>&1 \
     && [[ -z $left ]]; then ok
  else ko "up=${upout:0:60} pong=${pong:0:40} left=${left:-none}"; fi
fi


# -- § 4 -- a foreign listener must NEVER validate up -----------------------
t "§4       foreign listener -> up refuses, foreign service untouched"
if [[ $MODE == "peer" ]]; then skip "lifecycle of a live peer is its owner's business"
else
  LP5=$((PORT+4)); F_DIR="${JN_DIR}/foreign"
  fup=$(JARNET_DIR="$F_DIR" JR_LPORT=$LP5 bash "$ENGINE" up --offline 2>/dev/null)
  mainup=$(JARNET_DIR="$JN_DIR" JR_LPORT=$LP5 bash "$ENGINE" up --offline 2>/dev/null); mainrc=$?
  fpong=$(curl -s --max-time 3 "http://127.0.0.1:${LP5}/ping" 2>/dev/null)
  JARNET_DIR="$F_DIR" JR_LPORT=$LP5 bash "$ENGINE" down >/dev/null 2>&1
  left=$(pgrep -f "TCP-LISTEN:${LP5}," 2>/dev/null | head -n1)
  if jq -e '.ok==true' <<< "$fup" >/dev/null 2>&1      && (( mainrc != 0 )) && jq -e '.ok==false' <<< "$mainup" >/dev/null 2>&1      && jq -e '.ok==true and .who=="peer"' <<< "$fpong" >/dev/null 2>&1 && [[ -z $left ]]; then ok
  else ko "foreign ownership check failed (rc=$mainrc, left=${left:-none})"; fi
fi

# ══ ONBOARDING SURFACE (2026-10-25) — callsign, peer add, up share ═════════
# Local-buffer business: skipped against a live peer — EXCEPT the two tests
# on the wordlists themselves, which measure the ENGINE file in every mode.
cs_of() { bash -c 'source "$1" >/dev/null 2>&1; jarn_callsign "$2"' _ "$ENGINE" "$1"; }
pa()    { out=$(bash "$ENGINE" peer add "$@" 2>/dev/null); parc=$?; }
extract_lists() {
  read -r -a ADJ  <<< "$(sed -n '/^JARNET_ADJ=(/,/^)$/p'  "$ENGINE" | sed '1d;$d' | tr -s ' \n' ' ')"
  read -r -a NOUN <<< "$(sed -n '/^JARNET_NOUN=(/,/^)$/p' "$ENGINE" | sed '1d;$d' | tr -s ' \n' ' ')"
}
PA=$(printf 'p%.0s' $(seq 56)); PB=$(printf 'q%.0s' $(seq 56)); PC=$(printf 'r%.0s' $(seq 56))

t "onboarding who exposes the callsign (§17.14: display only)"
if [[ $MODE == "peer" ]]; then skip "a remote peer's callsign is its owner's display"; else
  cs=$(bash "$ENGINE" who 2>/dev/null | jq -r '.callsign // ""')
  if [[ $cs =~ ^[a-z]+-[a-z]+$ ]]; then ok; else ko "callsign='$cs'"; fi
fi

t "onboarding callsign == independent re-computation (indexation)"
if [[ $MODE == "peer" ]]; then skip "local derivation"; else
  extract_lists
  h=$(printf '%s' "$OWN_ADDR" | sha256sum)
  manual="${ADJ[$(( 0x${h:16:2} & 0x7f ))]}-${NOUN[$(( 0x${h:18:2} & 0x7f ))]}"
  mine=$(cs_of "$OWN_ADDR")
  if [[ -n $mine && $mine == "$manual" ]]; then ok; else ko "engine=$mine manual=$manual"; fi
fi

t "onboarding lists: 128+128 words, unique, disjoint"
extract_lists
dups=$(printf '%s\n' "${ADJ[@]}" "${NOUN[@]}" | sort | uniq -d | wc -l)
inter=$(comm -12 <(printf '%s\n' "${ADJ[@]}" | sort -u) <(printf '%s\n' "${NOUN[@]}" | sort -u) | wc -l)
if (( ${#ADJ[@]} == 128 && ${#NOUN[@]} == 128 && dups == 0 && inter == 0 )); then ok
else ko "adj=${#ADJ[@]} noun=${#NOUN[@]} dups=$dups inter=$inter"; fi

# The lists are FROZEN v1 protocol surface (§8.1): this hash moves NEVER.
t "onboarding lists are FROZEN (content hash c240806e…)"
now=$(awk '/^JARNET_ADJ=\(/{f=1} f{print} /^\)$/&&f{c++; if(c==2) exit}' "$ENGINE" | sha256sum | cut -d' ' -f1)
if [[ $now == c240806e37f4691b6b1cc605ab1f8bdf06d2ab6089249c72c27a40995c79493a ]]; then ok
else ko "lists touched — protocol surface (§8.1), got ${now:0:12}…"; fi

t "onboarding peer add: no argument -> rc 2"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa; if (( parc == 2 )) && jq -e '.ok==false' <<< "$out" >/dev/null 2>&1; then ok
  else ko "rc=$parc out=${out:0:60}"; fi
fi

t "onboarding peer add: malformed address -> rc 3"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa "notanaddress"; if (( parc == 3 )); then ok; else ko "rc=$parc out=${out:0:60}"; fi
fi

t "onboarding peer add: callsign mismatch -> rc 4, computed exposed"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa "wrong-name|$PA"
  if (( parc == 4 )) && jq -e --arg c "$(cs_of "$PA")" \
       '.ok==false and .error=="callsign_mismatch" and .computed==$c' <<< "$out" >/dev/null 2>&1; then ok
  else ko "rc=$parc out=${out:0:80}"; fi
fi

t "onboarding peer add: bare address -> alias = computed callsign"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa "$PA"
  if (( parc == 0 )) && jq -e --arg c "$(cs_of "$PA")" \
       '.ok==true and .alias==$c and .verified==true' <<< "$out" >/dev/null 2>&1 \
     && grep -q "^$(cs_of "$PA")|$PA|$" "${JN_DIR}/peers.txt"; then ok
  else ko "rc=$parc out=${out:0:80}"; fi
fi

t "onboarding peer add: duplicate alias -> rc 6 + -2 suggestion"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa "$PA"
  if (( parc == 6 )) && jq -e --arg s "$(cs_of "$PA")-2" \
       '.ok==false and (.hint|contains($s))' <<< "$out" >/dev/null 2>&1; then ok
  else ko "rc=$parc out=${out:0:80}"; fi
fi

t "onboarding peer add: same address under another alias -> rc 7"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa "$PA" --as other-one
  if (( parc == 7 )) && jq -e --arg c "$(cs_of "$PA")" \
       '.ok==false and .known_as==$c' <<< "$out" >/dev/null 2>&1; then ok
  else ko "rc=$parc out=${out:0:80}"; fi
fi

t "onboarding peer add: --as + note + .onion suffix tolerated"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa "$PB.onion" --as carol-gva --note "test note"
  if (( parc == 0 )) && jq -e '.ok==true and .verified==null and .alias=="carol-gva"' <<< "$out" >/dev/null 2>&1 \
     && grep -q "^carol-gva|$PB|test note$" "${JN_DIR}/peers.txt"; then ok
  else ko "rc=$parc out=${out:0:80}"; fi
fi

t "onboarding peer add: too many fields -> rc 2"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa "a|b|c|d"; if (( parc == 2 )); then ok; else ko "rc=$parc out=${out:0:60}"; fi
fi

t "onboarding peer add: malformed alias via --as -> rc 5"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  pa "$PC" --as "BAD!!"; if (( parc == 5 )); then ok; else ko "rc=$parc out=${out:0:60}"; fi
fi

t "onboarding peer add: full string, callsign matches -> rc 0"
if [[ $MODE == "peer" ]]; then skip "writes a local book"; else
  cs=$(cs_of "$PC"); pa "$cs|$PC"
  if (( parc == 0 )) && jq -e --arg c "$cs" \
       '.ok==true and .alias==$c and .verified==true' <<< "$out" >/dev/null 2>&1; then ok
  else ko "rc=$parc out=${out:0:80}"; fi
fi

t "onboarding peers.txt is re-read coherently by who"
if [[ $MODE == "peer" ]]; then skip "local book"; else
  expect="[\"$(cs_of "$PA")\",\"carol-gva\",\"$(cs_of "$PC")\"]"
  got=$(bash "$ENGINE" who 2>/dev/null | jq -c '.peers')
  if [[ $got == "$expect" ]]; then ok; else ko "got=$got"; fi
fi

t "onboarding up exposes callsign + fingerprint + share string"
if [[ $MODE == "peer" ]]; then skip "lifecycle of a live peer is its owner's business"; else
  LP3=$((PORT+2))
  upout=$(JR_LPORT=$LP3 bash "$ENGINE" up --offline 2>/dev/null)
  cs=$(jq -r '.callsign // ""' <<< "$upout")
  share=$(jq -r '.share // ""' <<< "$upout")
  fp=$(jq -r '.fingerprint // ""' <<< "$upout")
  JR_LPORT=$LP3 bash "$ENGINE" down >/dev/null 2>&1
  left=$(pgrep -f "TCP-LISTEN:${LP3}," 2>/dev/null | head -n1)
  expected="$(cs_of "$OWN_ADDR")"
  if [[ $cs == "$expected" && $share == "${expected}|${OWN_ADDR}.onion" \
        && $fp =~ ^[0-9a-f]{4}- && -z $left ]]; then ok
  else ko "cs=$cs share=$share fp=$fp left=${left:-none}"; fi
fi

t "onboarding up --offline: listener only, Tor control never touched"
if [[ $MODE == "peer" ]]; then skip "lifecycle of a live peer is its owner's business"; else
  LP4=$((PORT+3))
  upout=$(JR_LPORT=$LP4 bash "$ENGINE" up --offline 2>/dev/null)
  JR_LPORT=$LP4 bash "$ENGINE" down >/dev/null 2>&1
  if jq -e '.ok==true and .registered==false and .holder_alive==false and .offline==true and (has("published")|not)' <<< "$upout" >/dev/null 2>&1 \
     && [[ ! -e ${JN_DIR}/.holder.pid && ! -e ${JN_DIR}/.holder.resp ]]; then ok
  else ko "holder artefacts or wrong flags in --offline: ${upout:0:80}"; fi
fi

# -- § 3 -- status and doctor share one honest local measurement ------------
t "§3       status + doctor: shared state, HSFETCH boolean"
if [[ $MODE == "peer" ]]; then skip "local snapshot of a disposable node"
# Measured independently of the engine: only a truly absent ControlPort skips.
elif ! bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' _ "$CTRL_PORT" 2>/dev/null; then
  skip "Tor ControlPort 127.0.0.1:${CTRL_PORT} unreachable (start the pipeline Tor)"
else
  LP7=$((PORT+6))
  upout=$(JR_LPORT=$LP7 bash "$ENGINE" up --offline 2>/dev/null)
  statusout=$(JR_LPORT=$LP7 JR_HSFETCH_TMO=1 bash "$ENGINE" status 2>/dev/null)
  doctorout=$(JR_LPORT=$LP7 bash "$ENGINE" doctor 2>/dev/null)
  [[ ! -e ${JN_DIR}/.holder.pid && ! -e ${JN_DIR}/.holder.resp ]] || statusout='{}'
  JR_LPORT=$LP7 bash "$ENGINE" down >/dev/null 2>&1
  if jq -e '.ok==true' <<< "$upout" >/dev/null 2>&1      && jq -e --arg onion "$OWN_ADDR" --argjson port "$LP7"         '.ok==true and .state=="LISTENING" and .onion==$onion and .port==$port
         and (.control|type=="boolean") and .listener_alive==true and .holder_alive==false
         and .received==false and (has("published")|not)
         and (has("registered")|not) and (has("reachable")|not)
         and (has("orphans")|not)' <<< "$statusout" >/dev/null 2>&1      && jq -e --argjson st "$statusout"         '.state==$st.state and .listener_pid==$st.listener_pid and .holder_alive==$st.holder_alive
         and has("orphans") and has("missing")' <<< "$doctorout" >/dev/null 2>&1; then ok
  else ko "status/doctor mismatch or network overclaim"; fi
fi

# -- § 8.4 -- response classification is a verdict, not a guess ------------
t "§8.4     send classifier: invalid HTTP 200 bodies -> unknown"
if [[ $MODE == "peer" ]]; then skip "local client helper"
else
  ci_ok=$(bash -c 'source "$1" >/dev/null 2>&1; jarn_response_issue "$2"' _ "$ENGINE" '{"ok":true}')
  ci_ref=$(bash -c 'source "$1" >/dev/null 2>&1; jarn_response_issue "$2"' _ "$ENGINE" '{"ok":false,"error":"x"}')
  ci_bad=$(bash -c 'source "$1" >/dev/null 2>&1; jarn_response_issue "$2"' _ "$ENGINE" '{"ok":')
  ci_false=$(bash -c 'source "$1" >/dev/null 2>&1; jarn_response_issue "$2"' _ "$ENGINE" '{"ok":false}')
  if [[ $ci_ok == ok && $ci_ref == refused && $ci_bad == unknown && $ci_false == unknown ]]; then ok
  else ko "ok=$ci_ok refused=$ci_ref invalid=$ci_bad bare_false=$ci_false"; fi
fi

# -- Opt-in REAL Tor: disposable identity, never the node in service ---------
t "security   real Tor: key hygiene + ping + HSFETCH"
if [[ $MODE == "peer" ]]; then skip "disposable local node only"
elif [[ ${JR_TEST_TOR:-0} != 1 ]]; then skip "opt-in with JR_TEST_TOR=1 (real Tor, disposable node)"
else
  SEC_DIR="${JN_DIR}/security"; LP6=$((PORT+5)); secgood=1
  secup1=$(JARNET_DIR="$SEC_DIR" JR_LPORT=$LP6 bash "$ENGINE" up 2>/dev/null) || secgood=0
  hp1=$(jq -r '.holder_pid // empty' <<< "$secup1")
  addr1=$(jq -r '.onion // empty' <<< "$secup1")
  jq -e '.ok==true and .registered==true and .holder_alive==true and (has("published")|not)' <<< "$secup1" >/dev/null 2>&1 || secgood=0
  secret=""
  [[ -r ${SEC_DIR}/keys/peer.key ]] && secret=$(head -n1 "${SEC_DIR}/keys/peer.key" | tr -d ' \r\n') || secgood=0
  [[ -n $secret ]] || secgood=0
  [[ $(stat -c '%a' "${SEC_DIR}/keys/peer.key" 2>/dev/null) == 600 ]] || secgood=0
  if [[ $hp1 =~ ^[0-9]+$ && -r /proc/$hp1/cmdline && -n $secret ]]; then
    cmd1=$(tr '\0' ' ' < "/proc/$hp1/cmdline" 2>/dev/null)
    [[ $cmd1 != *"$secret"* ]] || secgood=0
  else secgood=0; fi
  [[ ! -e ${SEC_DIR}/.holder.resp ]] || secgood=0   # first-up transcript removed
  # ping <peer> is one dated measurement; publication may need a few seconds.
  ping_ok=0; pub_ok=0
  if (( secgood == 1 )); then
    printf 'test-peer|%s|\n' "$addr1" > "${SEC_DIR}/peers.txt"
    for _ in 1 2 3; do
      ping1=$(JARNET_DIR="$SEC_DIR" JR_LPORT=$LP6 bash "$ENGINE" ping test-peer 10 2>/dev/null) || true
      if jq -e '.ok==true and .result=="reachable" and .peer=="test-peer" and .who=="peer" and .engine=="1.1" and .http==200'            <<< "$ping1" >/dev/null 2>&1; then
        ping_ok=1
        break
      fi
      sleep 1
    done
  fi
  if (( ping_ok == 1 )); then
    status_sec=$(JARNET_DIR="$SEC_DIR" JR_LPORT=$LP6 JR_HSFETCH_TMO=5 bash "$ENGINE" status 2>/dev/null)
    if jq -e '.received==true and (has("published")|not)' <<< "$status_sec" >/dev/null 2>&1; then pub_ok=1; fi
  fi
  JARNET_DIR="$SEC_DIR" JR_LPORT=$LP6 bash "$ENGINE" down >/dev/null 2>&1

  if (( secgood == 1 )); then
    secup2=$(JARNET_DIR="$SEC_DIR" JR_LPORT=$LP6 bash "$ENGINE" up 2>/dev/null) || secgood=0
    hp2=$(jq -r '.holder_pid // empty' <<< "$secup2")
    addr2=$(jq -r '.onion // empty' <<< "$secup2")
    [[ $addr1 == "$addr2" && $addr2 =~ ^[a-z2-7]{56}$ ]] || secgood=0
    if [[ $hp2 =~ ^[0-9]+$ && -r /proc/$hp2/cmdline ]]; then
      cmd2=$(tr '\0' ' ' < "/proc/$hp2/cmdline" 2>/dev/null)
      [[ $cmd2 != *"$secret"* ]] || secgood=0
    else secgood=0; fi
    [[ $(stat -c '%a' "${SEC_DIR}/.holder.resp" 2>/dev/null) == 600 ]] || secgood=0
    ! grep -q 'PrivateKey=' "${SEC_DIR}/.holder.resp" 2>/dev/null || secgood=0
    JARNET_DIR="$SEC_DIR" JR_LPORT=$LP6 bash "$ENGINE" down >/dev/null 2>&1
    secret=""
  fi
  if (( secgood == 1 && ping_ok == 1 && pub_ok == 1 )); then ok
  elif (( secgood == 1 )); then skip "key hygiene PASS; ping/HSFETCH inconclusive in this window (R2, not a failure)"
  else ko "disposable publication security checks failed"; fi
fi

echo
printf -- '-- %d PASS · %d FAIL · %d SKIP --\n' "$PASS" "$FAIL" "$SKIP"
(( FAIL == 0 )) || { echo "NOT CONFORMANT — a peer failing here does not speak JARNET 1.1."; exit 1; }
echo "CONFORMANT to the § 13 tests (and to the 1.1 invariants observable from outside)."
