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
VERIFY_TIMEOUT="${VERIFY_HOOK_TIMEOUT:-300}"           # seconds; portable watchdog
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

# --- Discover the per-project verify entrypoint (language-agnostic) --------
#   1. executable  PROJECT/.claude/verify
#   2. `make verify` IF a 'verify' target exists in a Makefile
#   3. none -> at most one soft, non-blocking reminder per session, then allow.
VERIFY_KIND=""          # "script" | "make" | ""
VERIFY_SCRIPT="$PROJECT_DIR/.claude/verify"
if [ -f "$VERIFY_SCRIPT" ] && [ -x "$VERIFY_SCRIPT" ]; then
    VERIFY_KIND="script"
elif [ -f "$PROJECT_DIR/Makefile" ] || [ -f "$PROJECT_DIR/makefile" ] || [ -f "$PROJECT_DIR/GNUmakefile" ]; then
    # -n = dry run: detects a 'verify' target without executing its recipe.
    if make -n verify >/dev/null 2>&1; then
        VERIFY_KIND="make"
    fi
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
RUN_OUT_FILE="$STATE_DIR/out_${SAFE_SESSION}_${SAFE_PROJECT}.$$"

# Sticky give-up: once the gate was released this session+project, stay released
# so a permanently-red tree blocks at most MAX_VERIFY_ATTEMPTS times total.
if [ -f "$GAVEUP_FILE" ]; then
    allow
fi

# --- No entrypoint: at most one non-blocking reminder per session, then allow.
if [ -z "$VERIFY_KIND" ]; then
    if [ -f "$REMINDER_FILE" ]; then
        allow
    fi
    : > "$REMINDER_FILE" 2>/dev/null || true
    allow_with_context "verify-before-done: code changed but no verify entrypoint was found (expected an executable .claude/verify script or a 'make verify' target). Skipping verification for this project. Add one so changes are auto-verified."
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

# --- Run the verify entrypoint under the portable watchdog -----------------
if [ "$VERIFY_KIND" = "script" ]; then
    run_with_timeout "$VERIFY_TIMEOUT" "$VERIFY_SCRIPT"
    RC=$?
else
    run_with_timeout "$VERIFY_TIMEOUT" make verify
    RC=$?
fi

VERIFY_OUT="$(cat "$RUN_OUT_FILE" 2>/dev/null)"
rm -f "$RUN_OUT_FILE" 2>/dev/null || true

if [ "$RC" -eq 0 ]; then
    rm -f "$ATTEMPT_FILE" 2>/dev/null || true
    allow
fi

# --- Failure: increment counter (fail open if it can't persist), then block.
ATTEMPTS=$((ATTEMPTS + 1))
if ! printf '%s' "$ATTEMPTS" > "$ATTEMPT_FILE" 2>/dev/null; then
    allow_with_context "verify-before-done: verification failed but the attempt counter could not be persisted to $STATE_DIR (read-only/full?). Releasing the Stop gate to avoid an infinite block loop; verify manually."
fi

VERIFY_TAIL="$(printf '%s' "$VERIFY_OUT" | tail -n 100)"

if [ "$RC" -eq 124 ]; then
    block "verify-before-done: the project verify command TIMED OUT after ${VERIFY_TIMEOUT}s (attempt $ATTEMPTS/$MAX_VERIFY_ATTEMPTS). Investigate why it hangs, then finish again to re-verify.

--- verify output (last 100 lines) ---
$VERIFY_TAIL
--- end verify output ---"
fi

block "verify-before-done: verification FAILED (exit $RC, attempt $ATTEMPTS/$MAX_VERIFY_ATTEMPTS). Fix the issues below, then finish again to re-verify.

--- verify output (last 100 lines) ---
$VERIFY_TAIL
--- end verify output ---"
