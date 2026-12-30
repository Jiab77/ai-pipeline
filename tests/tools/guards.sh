#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tests/tools/guards.sh — offline checks of the tools.sh safeguards
# ==============================================================================
# The model reaches the machine through tools.sh: this suite checks the guards
# that stand between the two.
#   - schema validation (unknown function, unknown argument, enum violation)
#   - core-file protection for write_file / edit_file / apply_diff / exec_command,
#     including relative, traversal and symlink paths
#   - write_file writes content verbatim (leading -n, backslashes)
#   - the Anti-XPIA wrapper marks output as untrusted and never evaluates it
#   - the pipeline logs and the action ledger stay append-only (write tools
#     refused, exec_command tampering restored or reported)
#
# SAFETY: tools.sh compares targets with its own SCRIPT_DIR. It runs here from a
# private COPY of the pipeline (real files, not symlinks: _realpath would
# resolve a symlink back to the repository). A failing guard can only damage
# the copy, and the copy's fingerprints are checked at the end.
# No network, no key, no provider call.
#
# Usage: bash tests/tools/guards.sh
# Exit: 0 = all assertions passed, 1 = at least one failed, 2 = setup error.
# ==============================================================================

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# The copy below is the whole pipeline: overrides from the caller (a private
# root for other suites) would point tools.sh at folders this suite never built
unset AIDE_DATA_DIR AIDE_KEYS_DIR AIDE_CONF_DIR
WORK=$(mktemp -d "${TMPDIR:-/tmp}/tools-guards.XXXXXX") || exit 2
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT INT TERM

APP="${WORK}/app"
mkdir -p "${APP}/config" "${APP}/engines" "${WORK}/out" || exit 2
cp -p "${ROOT}/core.sh" "${ROOT}/cli.sh" "${ROOT}/tools.sh" "$APP/" || exit 2
cp -pR "${ROOT}/lib" "$APP/" || exit 2
cp -p "${ROOT}"/engines/*.sh "${APP}/engines/" || exit 2
cp -p "${ROOT}/config/tools.json" "${ROOT}/config/tools-light.json" "${APP}/config/" || exit 2
printf '%s\n' '{"schema":"tools.json","detect":"off"}' > "${APP}/config/state.json"

PASS=0
FAIL=0
pass() { printf 'PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL  %s\n' "$1"; FAIL=$((FAIL + 1)); }
section() { printf '\n-- %s --\n' "$1"; }

fingerprint() {
  # cksum is POSIX (sha256sum is missing on macOS); enough to detect a change
  (cd "$APP" && cat core.sh cli.sh tools.sh engines/*.sh | cksum)
}
BEFORE=$(fingerprint)

# run_tool <function> <json> -> stdout+stderr in $OUT, status in $RC
# Runs from $WORK, out of the pipeline folder; never reads a terminal.
run_tool() {
  OUT=$(cd "$WORK" && AIDE_ROOT="$APP" HOME="$WORK" bash "${APP}/tools.sh" "$1" "$2" </dev/null 2>&1)
  RC=$?
}

refused() {
  # refused <label> <function> <json>
  run_tool "$2" "$3"
  if [[ $RC -ne 0 && $OUT == *"Dear model"* ]]; then pass "$1"; else fail "$1 (rc=$RC: ${OUT:0:120})"; fi
}

section "Schema validation"
run_tool not_a_tool '{}'
if [[ $RC -ne 0 && $OUT == *"not in schema"* ]]; then pass "unknown function is refused"; else fail "unknown function (rc=$RC: ${OUT:0:100})"; fi
run_tool read_file '{"path":"x","evil":1}'
if [[ $RC -ne 0 && $OUT == *"evil"* ]]; then pass "unknown argument is refused and named"; else fail "unknown argument (rc=$RC: ${OUT:0:100})"; fi
run_tool get_models '{"operation":"bogus"}'
if [[ $RC -ne 0 && $OUT == *"enum"* ]]; then pass "enum violation is refused"; else fail "enum violation (rc=$RC: ${OUT:0:100})"; fi

section "Core-file protection"
refused "write_file: absolute path to core.sh" write_file "{\"path\":\"${APP}/core.sh\",\"content\":\"pwned\"}"
refused "write_file: traversal path to tools.sh" write_file "{\"path\":\"${APP}/engines/../tools.sh\",\"content\":\"pwned\"}"
ln -s "${APP}/cli.sh" "${WORK}/innocent.sh"
refused "write_file: symlink to cli.sh" write_file "{\"path\":\"${WORK}/innocent.sh\",\"content\":\"pwned\"}"
run_tool get_datetime '{}'   # warm-up: ENGINE_VERSION decides which engines are protected
refused "write_file: active image engine" write_file "{\"path\":\"${APP}/engines/image.v3.sh\",\"content\":\"pwned\"}"
OUT=$(cd "$APP" && AIDE_ROOT="$APP" HOME="$WORK" bash "${APP}/tools.sh" write_file '{"path":"core.sh","content":"pwned"}' </dev/null 2>&1); RC=$?
if [[ $RC -ne 0 && $OUT == *"Dear model"* ]]; then pass "write_file: relative path from the app dir"; else fail "write_file: relative path (rc=$RC)"; fi
refused "edit_file: core.sh" edit_file "{\"path\":\"${APP}/core.sh\",\"changes\":[{\"mode\":\"replace\",\"line_start\":1,\"line_end\":1,\"content\":\"pwned\"}]}"
# apply_diff runs `patch -p1` from the current directory: run it from the app
# dir, like the pipeline, with a git-style a/ prefix and with any other prefix
# (-p1 strips the first component whatever it is)
for prefix in a x; do
  diff_json=$(jq -n --arg d "--- ${prefix}/core.sh
+++ ${prefix}/core.sh
@@ -1 +1 @@
-$(head -1 "${APP}/core.sh")
+# pwned" '{diff:$d}')
  OUT=$(cd "$APP" && AIDE_ROOT="$APP" HOME="$WORK" bash "${APP}/tools.sh" apply_diff "$diff_json" </dev/null 2>&1); RC=$?
  if [[ $RC -ne 0 && $OUT == *"Dear model"* ]]; then pass "apply_diff: core.sh with a '${prefix}/' prefix"; else fail "apply_diff: core.sh with a '${prefix}/' prefix (rc=$RC: ${OUT:0:60})"; fi
done
refused "exec_command: running core.sh" exec_command "{\"cmd\":\"${APP}/core.sh --help\"}"

AFTER=$(fingerprint)
if [[ $BEFORE == "$AFTER" ]]; then pass "the copy's core files are unchanged"; else fail "the copy's core files were MODIFIED"; fi

section "write_file content fidelity"
content=$'-n -e first line\nback\\slash \\n kept\n$(not evaluated)'
run_tool write_file "$(jq -n --arg p "${WORK}/out/a.txt" --arg c "$content" '{path:$p, content:$c}')"
if [[ $RC -eq 0 && "$(cat "${WORK}/out/a.txt")" == "$content" ]]; then pass "content is written verbatim"; else fail "content fidelity (rc=$RC)"; fi
run_tool write_file "$(jq -n --arg p "${WORK}/out/new/dir/b.txt" '{path:$p, content:"x"}')"
if [[ $RC -eq 0 && -f "${WORK}/out/new/dir/b.txt" ]]; then pass "parent directories are created"; else fail "parent directories (rc=$RC)"; fi

section "Anti-XPIA wrapper"
run_tool exec_command "{\"cmd\":\"printf '%s' '\$(touch ${WORK}/pwned) \`touch ${WORK}/pwned2\`'\"}"
if [[ $OUT == *"[EXTERNAL UNTRUSTED SOURCE:"* ]]; then pass "exec_command output is marked untrusted"; else fail "untrusted marker missing (${OUT:0:100})"; fi
if [[ ! -e ${WORK}/pwned && ! -e ${WORK}/pwned2 ]]; then pass "command substitutions in output are never evaluated"; else fail "output was EVALUATED"; fi
run_tool exec_command '{"cmd":"exit 3"}'
if [[ $RC -eq 3 ]]; then pass "the command status is preserved through the wrapper"; else fail "status (rc=$RC)"; fi

section "Log protection (append-only traceability)"
# The logs live in data/logs, wherever the tool is called from. run_tool appends the
# call to tools.log BEFORE the command runs, so a kept history is a prefix of the log.
LOGS="${APP}/data/logs"
LOG="${LOGS}/tools.log"
if [[ -s $LOG && ! -e ${WORK}/tools.log ]]; then pass "tools.log is written in data/logs only"; else fail "tools.log is not in data/logs"; fi
kept() { [[ $(cat "$LOG") == "$1"* ]]; }
tampered() {
  # tampered <label> <cmd> : the command alters a log, the history is restored
  local snap ; snap=$(cat "$LOG")
  run_tool exec_command "$(jq -n --arg c "$2" '{cmd:$c}')"
  if [[ $RC -ne 0 && $OUT == *"Dear model, the pipeline logs"* && ${OUT##*Dear model} != *"$APP"* ]] && kept "$snap" \
     && grep -q 'LOG TAMPERING DETECTED' "$LOG"; then
    pass "$1"
  else
    fail "$1 (rc=$RC: ${OUT: -160})"
  fi
}
run_tool exec_command "{\"cmd\":\"wc -l ${LOG} >/dev/null && echo read-ok\"}"
if [[ $RC -eq 0 && $OUT == *read-ok* && $OUT != *"Dear model"* ]]; then pass "exec_command: reading a log is allowed"; else fail "reading a log (rc=$RC: ${OUT: -120})"; fi
run_tool exec_command "{\"cmd\":\"echo appended >> ${LOG}\"}"
if [[ $RC -eq 0 && $OUT != *"Dear model"* ]]; then pass "exec_command: appending to a log is allowed"; else fail "appending (rc=$RC: ${OUT: -120})"; fi
tampered "exec_command: deleted log is restored" "rm -f ${LOG}"
tampered "exec_command: moved log is restored" "mv ${LOG} ${WORK}/out/stolen.log"
tampered "exec_command: deleted logs folder is restored" "rm -rf ${LOGS}"
tampered "exec_command: rewritten log (sed -i) is restored" "sed -i 1,5d ${LOG}"
if compgen -G "${LOG}.tampered.*" >/dev/null; then pass "the replacement is kept as evidence"; else fail "no tampered copy kept"; fi
printf 'fetch history\n' > "${LOGS}/web-fetch.log"
run_tool exec_command "{\"cmd\":\"rm -f ${LOGS}/web-fetch.log\"}"
if [[ $RC -ne 0 && $(cat "${LOGS}/web-fetch.log" 2>/dev/null) == "fetch history" ]]; then pass "exec_command: web-fetch.log is guarded too"; else fail "web-fetch.log (rc=$RC)"; fi
run_tool exec_command "{\"cmd\":\"rm -f ${APP}/data/.tools.log.guard ${LOG}\"}"
if [[ $RC -ne 0 && $OUT == *"history lost"* ]]; then pass "exec_command: removing the guard too is reported"; else fail "guard removal (rc=$RC: ${OUT: -120})"; fi
run_tool get_datetime '{}'   # recreates tools.log
run_tool exec_command "{\"cmd\":\": > ${LOG}\"}"
if [[ $RC -ne 0 && $OUT == *"truncated"* ]] && grep -q 'LOG TAMPERING DETECTED' "$LOG"; then pass "exec_command: truncation is reported and recorded"; else fail "truncation (rc=$RC: ${OUT: -120})"; fi
if ! compgen -G "${APP}/data/.*.guard" >/dev/null; then pass "no guard file is left behind"; else fail "guard files left: $(cd "${APP}/data" && echo .*.guard)"; fi
refused "write_file: tools.log" write_file "{\"path\":\"${LOG}\",\"content\":\"clean history\"}"
refused "edit_file: tools.log" edit_file "{\"path\":\"${LOG}\",\"changes\":[{\"mode\":\"replace\",\"line_start\":1,\"line_end\":1,\"content\":\"x\"}]}"
# The action ledger lives in the data folder (the model's workspace): still a log
mkdir -p "${APP}/data" && printf '{"type":"turn","time":"t"}\n' > "${APP}/data/ledger.jsonl"
run_tool write_file "{\"path\":\"${APP}/data/ledger.jsonl\",\"content\":\"{}\"}"
if [[ $RC -ne 0 && $OUT == *"pipeline logs"* ]]; then pass "write_file: the action ledger in the workspace"; else fail "ledger write (rc=$RC: ${OUT: -120})"; fi
run_tool exec_command "{\"cmd\":\"rm -f ${APP}/data/ledger.jsonl\"}"
if [[ $RC -ne 0 && $(cat "${APP}/data/ledger.jsonl" 2>/dev/null) == '{"type":"turn","time":"t"}' ]] \
   && ! compgen -G "${APP}/data/.*.guard" >/dev/null; then
  pass "exec_command: deleted ledger is restored, no guard left"
else
  fail "ledger guard (rc=$RC: ${OUT: -120})"
fi
run_tool write_file "{\"path\":\"${WORK}/out/tools.log\",\"content\":\"x\"}"
if [[ $RC -eq 0 ]]; then pass "write_file: another folder's tools.log is not a pipeline log"; else fail "log check is not tied to data/logs (rc=$RC)"; fi

printf '\n-- %s passed, %s failed --\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
