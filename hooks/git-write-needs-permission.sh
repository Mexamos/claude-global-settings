#!/bin/sh
set -u

command -v jq >/dev/null 2>&1 || exit 0

ask() {
  jq -n --arg reason "$1" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "ask",
      permissionDecisionReason: $reason
    }
  }'
  exit 0
}

worktree_reason="Second working copy (git worktree). Standing rule: never create a git worktree or another working copy without the user's explicit permission; if the current copy is in the way, stop and say what blocks."

payload=$(cat)
tool_name=$(printf '%s' "$payload" | jq -r '.tool_name // ""')
[ "$tool_name" = "EnterWorktree" ] && ask "$worktree_reason"

command_string=$(printf '%s' "$payload" | jq -r '.tool_input.command // ""')
[ -n "$command_string" ] || exit 0

prefix='((sudo|env|do|then|else|exec|nohup|time)[[:space:]]+|[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
git_flags='([[:space:]]+-{1,2}[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*'
git_write="^[[:space:]]*${prefix}git${git_flags}[[:space:]]+(commit|push)([[:space:]]|\$)"
git_worktree="^[[:space:]]*${prefix}git${git_flags}[[:space:]]+worktree[[:space:]]+add([[:space:]]|\$)"

segments=$(printf '%s' "$command_string" | tr ';&|()\n' '\n\n\n\n\n\n')

matched=$(printf '%s\n' "$segments" | grep -Ec "$git_worktree") || matched=0
[ "$matched" -gt 0 ] && ask "$worktree_reason"

matched=$(printf '%s\n' "$segments" | grep -Ec "$git_write") || matched=0
[ "$matched" -gt 0 ] && ask "Git write (commit or push). Standing rule: this needs your explicit permission for this specific change - permission for an earlier change does not carry over."

exit 0
