#!/bin/sh
set -u

VERIFY_DIR="${VERIFY_HOOK_COMMANDS_DIR:-$HOME/.claude/verify.d}"
STATE_DIR="${VERIFY_HOOK_STATE_DIR:-${TMPDIR:-/tmp}/claude-verify-hook}"

STDIN_JSON="$(cat 2>/dev/null || true)"
CWD_FIELD=""
if command -v jq >/dev/null 2>&1; then
    CWD_FIELD="$(printf '%s' "$STDIN_JSON" | jq -r '.cwd // empty' 2>/dev/null)"
fi

DIR="${CLAUDE_PROJECT_DIR:-}"
[ -n "$DIR" ] && [ -d "$DIR" ] || DIR="$CWD_FIELD"
[ -n "$DIR" ] && [ -d "$DIR" ] || DIR="$(pwd)"
cd "$DIR" 2>/dev/null || exit 0
command -v git >/dev/null 2>&1 || exit 0
TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
cd "$TOP" 2>/dev/null || exit 0

SERVICE_NAME="$(basename "$TOP")"
PREPARE_FILE="$VERIFY_DIR/$SERVICE_NAME.prepare"
[ -f "$PREPARE_FILE" ] || exit 0

mkdir -p "$STATE_DIR" 2>/dev/null || exit 0
SAFE_PROJECT="$(printf '%s' "$TOP" | tr -c 'A-Za-z0-9._-' '_')"
STAMP="$STATE_DIR/prepared_${SAFE_PROJECT}"
LOG="$STATE_DIR/prepare_${SAFE_PROJECT}.log"

KEY="$(sh "$PREPARE_FILE" --key 2>/dev/null)" || exit 0
FINGERPRINT="$(git rev-parse HEAD 2>/dev/null) $KEY"
[ "$(cat "$STAMP" 2>/dev/null)" = "$FINGERPRINT" ] && exit 0

printf '%s' "$FINGERPRINT" > "$STAMP" 2>/dev/null || exit 0
nohup sh -c 'sh "$1" >"$2" 2>&1 || rm -f "$3"' prepare "$PREPARE_FILE" "$LOG" "$STAMP" </dev/null >/dev/null 2>&1 &
exit 0
