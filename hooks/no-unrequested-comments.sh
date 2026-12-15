#!/bin/sh
set -u

ALLOW_FLAG="$HOME/.claude/.allow-comments"
ALLOW_TTL_SECONDS="${COMMENT_GUARD_ALLOW_TTL:-1800}"

case "$ALLOW_TTL_SECONDS" in
  ''|*[!0-9]*) ALLOW_TTL_SECONDS=1800 ;;
esac

if [ -f "$ALLOW_FLAG" ]; then
  flag_mtime=$(stat -f %m "$ALLOW_FLAG" 2>/dev/null || stat -c %Y "$ALLOW_FLAG" 2>/dev/null || echo 0)
  case "$flag_mtime" in
    ''|*[!0-9]*) flag_mtime=0 ;;
  esac
  if [ "$(( $(date +%s) - flag_mtime ))" -lt "$ALLOW_TTL_SECONDS" ]; then
    exit 0
  fi
  rm -f "$ALLOW_FLAG"
fi

command -v jq >/dev/null 2>&1 || exit 0

payload=$(cat)

file_path=$(printf '%s' "$payload" | jq -r '.tool_input.file_path // ""')
[ -n "$file_path" ] || exit 0

case "$file_path" in
  *.ts|*.tsx|*.js|*.jsx|*.mjs|*.cjs) comment_style=clike ;;
  *.sh|*.bash|*.zsh|*.py) comment_style=hash ;;
  *) exit 0 ;;
esac

tmp=$(mktemp -d "${TMPDIR:-/tmp}/claude-comment-guard.XXXXXX") || exit 0
trap 'rm -rf "$tmp"' EXIT

tool_name=$(printf '%s' "$payload" | jq -r '.tool_name // ""')
printf '%s' "$payload" | jq -r '.tool_input.new_string // .tool_input.content // ""' > "$tmp/added"

if [ "$tool_name" = "Write" ]; then
  if [ -f "$file_path" ]; then
    cat "$file_path" > "$tmp/removed"
  else
    : > "$tmp/removed"
  fi
else
  printf '%s' "$payload" | jq -r '.tool_input.old_string // ""' > "$tmp/removed"
fi

if [ "$comment_style" = clike ]; then
  comment_pattern='^[[:space:]]*(//|/\*|\*)'
else
  comment_pattern='^[[:space:]]*#'
fi

grep -E "$comment_pattern" "$tmp/added" 2>/dev/null | grep -vE '^[[:space:]]*#!' > "$tmp/candidates"
[ -s "$tmp/candidates" ] || exit 0

trim='{ gsub(/^[[:space:]]+/, ""); gsub(/[[:space:]]+$/, ""); print }'
awk "$trim" "$tmp/removed" | sort -u > "$tmp/removed_trimmed"
awk "$trim" "$tmp/candidates" | sort -u > "$tmp/candidates_trimmed"
comm -23 "$tmp/candidates_trimmed" "$tmp/removed_trimmed" > "$tmp/new_comments"
[ -s "$tmp/new_comments" ] || exit 0

{
  echo "BLOCKED: this edit adds comments to $file_path"
  echo
  echo "Standing rule: never add comments (JSDoc, inline, shell #) unless the user"
  echo "explicitly asked for them in this conversation."
  echo
  echo "Comment lines this edit would add:"
  sed 's/^/  /' "$tmp/new_comments"
  echo
  echo "If the user did NOT ask for comments: drop them and retry the edit."
  echo "If the user DID ask: run  touch $ALLOW_FLAG  then retry, and remove that"
  echo "flag with  rm $ALLOW_FLAG  once the requested comments are written."
  echo "The flag expires by itself ${ALLOW_TTL_SECONDS}s after its last touch."
  echo "Never create the flag on your own judgement."
} >&2
exit 2
