#!/bin/sh
# verify-before-done.sh — global Claude Code "Stop" hook.
# Language-agnostic "verify before done" gate. Pure POSIX sh; bash-3.2 safe.
# jq-optional (sed/grep fallback). No timeout/flock/python dependency.
# Safe under paths-with-spaces and outside a git repo.
#
# Contract (Claude Code Stop hook): BLOCK = write reason to stderr + exit 2.
# ALLOW = exit 0 (optionally with non-blocking hookSpecificOutput.additionalContext
# JSON on stdout). The two block methods are never mixed.

set -u

# --- Tunables (override via environment) -----------------------------------
MAX_VERIFY_ATTEMPTS="${VERIFY_HOOK_MAX_ATTEMPTS:-3}"   # bounded re-verify retries
VERIFY_TIMEOUT="${VERIFY_HOOK_TIMEOUT:-300}"           # seconds per command; portable watchdog
PREPARE_TIMEOUT="${VERIFY_HOOK_PREPARE_TIMEOUT:-1800}"
VERIFY_DIR="${VERIFY_HOOK_COMMANDS_DIR:-$HOME/.claude/verify.d}"
STATE_DIR="${VERIFY_HOOK_STATE_DIR:-${TMPDIR:-/tmp}/claude-verify-hook}"

# Sanitize numeric tunables so later integer comparisons never leak a shell
# diagnostic into the agent-visible stderr feedback channel.
case "$MAX_VERIFY_ATTEMPTS" in
    ''|*[!0-9]*) MAX_VERIFY_ATTEMPTS=3 ;;
esac
[ "$MAX_VERIFY_ATTEMPTS" -lt 1 ] 2>/dev/null && MAX_VERIFY_ATTEMPTS=1
case "$VERIFY_TIMEOUT" in
    ''|*[!0-9]*) VERIFY_TIMEOUT=300 ;;
esac
[ "$VERIFY_TIMEOUT" -lt 1 ] 2>/dev/null && VERIFY_TIMEOUT=300
case "$PREPARE_TIMEOUT" in
    ''|*[!0-9]*) PREPARE_TIMEOUT=1800 ;;
esac
[ "$PREPARE_TIMEOUT" -lt 1 ] 2>/dev/null && PREPARE_TIMEOUT=1800

# --- Read the Stop event JSON from stdin -----------------------------------
STDIN_JSON="$(cat 2>/dev/null || true)"

# --- Field extraction: prefer jq, fall back to sed/grep --------------------
JQ_BIN=""
if command -v jq >/dev/null 2>&1; then
    JQ_BIN="$(command -v jq)"
fi

# With neither jq nor grep we cannot reliably parse stop_hook_active. Fail OPEN
# (allow) rather than risk bypassing the loop-prevention guard below.
if [ -z "$JQ_BIN" ] && ! command -v grep >/dev/null 2>&1; then
    exit 0
fi

# extract_string KEY -> echoes the JSON string value of top-level KEY (or empty)
extract_string() {
    _k="$1"
    if [ -n "$JQ_BIN" ]; then
        printf '%s' "$STDIN_JSON" | "$JQ_BIN" -r --arg k "$_k" '.[$k] // empty' 2>/dev/null
        return
    fi
    # grep -o isolates a single "key":"value" token, so the sed .* is bounded.
    printf '%s' "$STDIN_JSON" \
        | tr -d '\n' \
        | grep -o "\"$_k\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" \
        | head -n 1 \
        | sed 's/.*:[[:space:]]*"\(.*\)"$/\1/'
}

# extract_bool KEY -> echoes "true" or "false" (default "false" if absent/garbage)
extract_bool() {
    _k="$1"
    if [ -n "$JQ_BIN" ]; then
        _v="$(printf '%s' "$STDIN_JSON" | "$JQ_BIN" -r --arg k "$_k" '.[$k] // false' 2>/dev/null)"
        case "$_v" in
            true) printf 'true' ;;
            *)    printf 'false' ;;
        esac
        return
    fi
    _v="$(printf '%s' "$STDIN_JSON" \
        | tr -d '\n' \
        | grep -o "\"$_k\"[[:space:]]*:[[:space:]]*\(true\|false\)" \
        | head -n 1 \
        | grep -o '\(true\|false\)$')"
    case "$_v" in
        true) printf 'true' ;;
        *)    printf 'false' ;;
    esac
}

STOP_HOOK_ACTIVE="$(extract_bool stop_hook_active)"
SESSION_ID="$(extract_string session_id)"
CWD_FIELD="$(extract_string cwd)"

# --- The two allowed outcomes (per verified contract) ----------------------
# allow: exit 0, no blocking decision. Stop proceeds, Claude may finish.
allow() {
    exit 0
}

# allow_with_context: non-blocking note surfaced to Claude, then Stop proceeds.
# Never emits a top-level "decision" field, so it does NOT block.
allow_with_context() {
    _msg="$1"
    if [ -n "$JQ_BIN" ]; then
        printf '%s' "$_msg" | "$JQ_BIN" -R -s '{hookSpecificOutput:{hookEventName:"Stop",additionalContext:.}}'
    else
        _esc="$(printf '%s' "$_msg" \
            | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' \
            | awk 'BEGIN{ORS=""} {if(NR>1)printf "\\n"; printf "%s",$0}')"
        printf '{"hookSpecificOutput":{"hookEventName":"Stop","additionalContext":"%s"}}\n' "$_esc"
    fi
    exit 0
}

# block: prevent Stop, feed reason back to Claude (exit 2 + stderr).
block() {
    printf '%s\n' "$1" >&2
    exit 2
}

# Recursively kill a process and all descendants. macOS has no setsid, and a
# backgrounded child shares our process group (so `kill -- -PGID` would suicide
# the hook), so walk the tree with pgrep -P instead.
_kill_tree() {
    _p="$1"; _sig="$2"
    if command -v pgrep >/dev/null 2>&1; then
        for _ch in $(pgrep -P "$_p" 2>/dev/null); do
            _kill_tree "$_ch" "$_sig"
        done
    fi
    kill "-$_sig" "$_p" 2>/dev/null
}

# run_with_timeout SECONDS CMD [ARGS...]
# Portable watchdog (background pid + sleep + kill); no `timeout` binary needed.
# Combined output goes to $RUN_OUT_FILE. Returns the command's exit code, or
# 124 if the watchdog had to kill it.
run_with_timeout() {
    _to="$1"
    shift
    _marker="${RUN_OUT_FILE}.timedout"
    rm -f "$_marker" 2>/dev/null || true
    "$@" >"$RUN_OUT_FILE" 2>&1 &
    _cmd_pid=$!
    (
        _i=0
        while [ "$_i" -lt "$_to" ]; do
            kill -0 "$_cmd_pid" 2>/dev/null || exit 0
            sleep 1
            _i=$((_i + 1))
        done
        : >"$_marker" 2>/dev/null || true
        _kill_tree "$_cmd_pid" TERM
        sleep 2
        _kill_tree "$_cmd_pid" KILL
    ) &
    _watch_pid=$!
    if wait "$_cmd_pid" 2>/dev/null; then
        _rc=0
    else
        _rc=$?
    fi
    kill "$_watch_pid" 2>/dev/null
    wait "$_watch_pid" 2>/dev/null
    if [ -f "$_marker" ]; then
        rm -f "$_marker" 2>/dev/null || true
        _rc=124
    fi
    return "$_rc"
}

state_fingerprint_stream() {
    printf 'env %s\n' "$VERIFY_ENV_KEY"
    shasum -a 256 "$COMMANDS_FILE" "$PREPARE_FILE"
    xargs -0 shasum -a 256 <"$1"
    [ -f "$INPUTS_FILE" ] || return 0
    while IFS= read -r _fp_in || [ -n "$_fp_in" ]; do
        case "$_fp_in" in
            *[![:space:]]*) ;;
            *) continue ;;
        esac
        if [ -f "$_fp_in" ]; then
            shasum -a 256 "$_fp_in"
        else
            printf 'missing %s\n' "$_fp_in"
        fi
    done <"$INPUTS_FILE"
}

state_fingerprint() {
    [ -n "${VERIFY_ENV_KEY:-}" ] || return 0
    command -v shasum >/dev/null 2>&1 || return 0
    _fp_files="$STATE_DIR/fpfiles_${SAFE_SESSION}_${SAFE_PROJECT}.$$"
    if ! git ls-files -z -c -o --exclude-standard >"$_fp_files" 2>/dev/null; then
        rm -f "$_fp_files" 2>/dev/null || true
        return 0
    fi
    _fp="$(state_fingerprint_stream "$_fp_files" 2>/dev/null | shasum -a 256 | cut -c1-64)"
    rm -f "$_fp_files" 2>/dev/null || true
    printf '%s' "$_fp"
}

# --- 1) Loop prevention: if this Stop fired because a previous Stop hook
#        blocked, exit 0 immediately (canonical pattern). ---------------------
if [ "$STOP_HOOK_ACTIVE" = "true" ]; then
    allow
fi

# --- Resolve the project root. Prefer CLAUDE_PROJECT_DIR (stable anchor),
#     then the cwd field from stdin, then the process cwd. -------------------
PROJECT_DIR=""
if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "${CLAUDE_PROJECT_DIR:-}" ]; then
    PROJECT_DIR="$CLAUDE_PROJECT_DIR"
elif [ -n "$CWD_FIELD" ] && [ -d "$CWD_FIELD" ]; then
    PROJECT_DIR="$CWD_FIELD"
else
    PROJECT_DIR="$(pwd)"
fi

cd "$PROJECT_DIR" 2>/dev/null || allow   # can't cd there -> never trap

# --- Need git to tell whether code changed; otherwise allow silently -------
if ! command -v git >/dev/null 2>&1; then
    allow
fi
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    allow
fi

# Anchor on the git top-level (handles the hook firing from a subdir).
GIT_TOP="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -n "$GIT_TOP" ] && [ -d "$GIT_TOP" ]; then
    cd "$GIT_TOP" 2>/dev/null || true
    PROJECT_DIR="$GIT_TOP"
fi

# --- Purely conversational / read-only turn -> allow silently --------------
if [ -z "$(git status --porcelain 2>/dev/null)" ]; then
    allow
fi

# --- Per-service command set: $VERIFY_DIR/<git top-level basename>, one shell
#     command per line, run in order from the repo root. None -> at most one
#     soft, non-blocking reminder per session, then allow.
SERVICE_NAME="$(basename "$PROJECT_DIR")"
COMMANDS_FILE="$VERIFY_DIR/$SERVICE_NAME"
INPUTS_FILE="$VERIFY_DIR/$SERVICE_NAME.inputs"
HAS_COMMANDS=""
if [ -f "$COMMANDS_FILE" ] && grep -q '[^[:space:]]' "$COMMANDS_FILE" 2>/dev/null; then
    HAS_COMMANDS="yes"
fi

# --- Per-session state -----------------------------------------------------
mkdir -p "$STATE_DIR" 2>/dev/null || true
# If the state dir is unusable, bounded retries are impossible -> fail open.
if ! { : > "$STATE_DIR/.wtest.$$"; } 2>/dev/null; then
    allow
fi
rm -f "$STATE_DIR/.wtest.$$" 2>/dev/null || true

SAFE_SESSION="$(printf '%s' "${SESSION_ID:-nosession}" | tr -c 'A-Za-z0-9._-' '_')"
SAFE_PROJECT="$(printf '%s' "$PROJECT_DIR" | tr -c 'A-Za-z0-9._-' '_')"
ATTEMPT_FILE="$STATE_DIR/attempts_${SAFE_SESSION}_${SAFE_PROJECT}"
REMINDER_FILE="$STATE_DIR/reminded_${SAFE_SESSION}_${SAFE_PROJECT}"
GAVEUP_FILE="$STATE_DIR/gaveup_${SAFE_SESSION}_${SAFE_PROJECT}"
VERIFIED_FILE="$STATE_DIR/verified_${SAFE_SESSION}_${SAFE_PROJECT}"
RUN_OUT_FILE="$STATE_DIR/out_${SAFE_SESSION}_${SAFE_PROJECT}.$$"

# Sticky give-up: once the gate was released this session+project, stay released
# so a permanently-red tree blocks at most MAX_VERIFY_ATTEMPTS times total.
if [ -f "$GAVEUP_FILE" ]; then
    allow
fi

# --- No entrypoint: at most one non-blocking reminder per session, then allow.
if [ -z "$HAS_COMMANDS" ]; then
    if [ -f "$REMINDER_FILE" ]; then
        allow
    fi
    : > "$REMINDER_FILE" 2>/dev/null || true
    allow_with_context "verify-before-done: code changed but service '$SERVICE_NAME' has no verify command set ($COMMANDS_FILE, one shell command per line). Skipping verification for this project."
fi

# --- Bounded retries -------------------------------------------------------
ATTEMPTS=0
if [ -f "$ATTEMPT_FILE" ]; then
    ATTEMPTS="$(cat "$ATTEMPT_FILE" 2>/dev/null || echo 0)"
    case "$ATTEMPTS" in
        ''|*[!0-9]*) ATTEMPTS=0 ;;
    esac
fi

if [ "$ATTEMPTS" -ge "$MAX_VERIFY_ATTEMPTS" ]; then
    : > "$GAVEUP_FILE" 2>/dev/null || true
    rm -f "$ATTEMPT_FILE" 2>/dev/null || true
    allow_with_context "verify-before-done WARNING: verification still failing after $ATTEMPTS attempts. Gate released for the rest of this session; changes were NOT verified — please verify manually."
fi

RC=0
FAILED_CMD=""
VERIFY_OUT=""
PREPARE_FILE="$VERIFY_DIR/$SERVICE_NAME.prepare"
unset VERIFY_ENV_KEY
if [ -f "$PREPARE_FILE" ]; then
    VERIFY_ENV_FILE="$STATE_DIR/env_${SAFE_SESSION}_${SAFE_PROJECT}.$$"
    export VERIFY_ENV_FILE
    rm -f "$VERIFY_ENV_FILE" 2>/dev/null || true
    run_with_timeout "$PREPARE_TIMEOUT" sh "$PREPARE_FILE" </dev/null
    RC=$?
    if [ "$RC" -eq 0 ] && [ -f "$VERIFY_ENV_FILE" ]; then
        while IFS= read -r _env_line || [ -n "$_env_line" ]; do
            case "$_env_line" in
                [A-Za-z_]*=*)
                    _env_name="${_env_line%%=*}"
                    case "$_env_name" in
                        *[!A-Za-z0-9_]*) continue ;;
                    esac
                    export "$_env_name=${_env_line#*=}"
                    ;;
            esac
        done < "$VERIFY_ENV_FILE"
    elif [ "$RC" -ne 0 ]; then
        FAILED_CMD="prepare ($PREPARE_FILE)"
        FAILED_TIMEOUT="$PREPARE_TIMEOUT"
        VERIFY_OUT="$(cat "$RUN_OUT_FILE" 2>/dev/null)"
    fi
    rm -f "$VERIFY_ENV_FILE" 2>/dev/null || true
fi

FP_BEFORE=""
if [ "$RC" -eq 0 ]; then
    FP_BEFORE="$(state_fingerprint)"
    if [ -n "$FP_BEFORE" ] && [ "$(cat "$VERIFIED_FILE" 2>/dev/null)" = "$FP_BEFORE" ]; then
        rm -f "$ATTEMPT_FILE" "$RUN_OUT_FILE" 2>/dev/null || true
        allow
    fi
fi

# --- Run the service's commands in order under the watchdog; stop at the
#     first failure. -----------------------------------------------------------
[ "$RC" -eq 0 ] && while IFS= read -r VERIFY_CMD || [ -n "$VERIFY_CMD" ]; do
    case "$VERIFY_CMD" in
        *[![:space:]]*) ;;
        *) continue ;;
    esac
    run_with_timeout "$VERIFY_TIMEOUT" sh -c "$VERIFY_CMD" </dev/null
    RC=$?
    if [ "$RC" -ne 0 ]; then
        FAILED_CMD="$VERIFY_CMD"
        VERIFY_OUT="$(cat "$RUN_OUT_FILE" 2>/dev/null)"
        break
    fi
done < "$COMMANDS_FILE"
rm -f "$RUN_OUT_FILE" 2>/dev/null || true

if [ "$RC" -eq 0 ]; then
    rm -f "$ATTEMPT_FILE" 2>/dev/null || true
    if [ -n "$FP_BEFORE" ] && [ "$(state_fingerprint)" = "$FP_BEFORE" ]; then
        printf '%s' "$FP_BEFORE" > "$VERIFIED_FILE" 2>/dev/null || true
    fi
    allow
fi

# --- Failure: increment counter (fail open if it can't persist), then block.
ATTEMPTS=$((ATTEMPTS + 1))
if ! printf '%s' "$ATTEMPTS" > "$ATTEMPT_FILE" 2>/dev/null; then
    allow_with_context "verify-before-done: verification failed but the attempt counter could not be persisted to $STATE_DIR (read-only/full?). Releasing the Stop gate to avoid an infinite block loop; verify manually."
fi

VERIFY_TAIL="$(printf '%s' "$VERIFY_OUT" | tail -n 100)"

if [ "$RC" -eq 124 ]; then
    block "verify-before-done: '$FAILED_CMD' TIMED OUT after ${FAILED_TIMEOUT:-$VERIFY_TIMEOUT}s (service $SERVICE_NAME, attempt $ATTEMPTS/$MAX_VERIFY_ATTEMPTS). Investigate why it hangs, then finish again to re-verify.

--- verify output (last 100 lines) ---
$VERIFY_TAIL
--- end verify output ---"
fi

block "verify-before-done: '$FAILED_CMD' FAILED (exit $RC, service $SERVICE_NAME, attempt $ATTEMPTS/$MAX_VERIFY_ATTEMPTS). Fix the issues below, then finish again to re-verify.

--- verify output (last 100 lines) ---
$VERIFY_TAIL
--- end verify output ---"
