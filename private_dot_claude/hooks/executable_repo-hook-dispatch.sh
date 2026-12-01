#!/usr/bin/env bash
# ABOUTME: Delegates a Claude Code hook event to a checked-out repo's own .claude/hooks script.
# ABOUTME: Needed because Multica starts sessions with cwd one level above the repo, so the repo's own .claude/settings.json is never loaded as project settings.

set -uo pipefail

relative_hook="${1:?usage: repo-hook-dispatch.sh <path-to-hook-relative-to-repo-root>}"
input=$(cat)

cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] && [ -d "$cwd" ] || exit 0

repo_root=$(cd "$cwd" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -n "$repo_root" ] || exit 0

# When Claude Code's own project root (CLAUDE_PROJECT_DIR, fixed at session
# start) already IS the repo root, the repo's .claude/settings.json is loaded
# natively and fires this hook on its own. Dispatching again here would run
# the same guard twice for one tool call, which breaks the PR-reuse and
# push-comment guards' one-shot audit tokens (first invocation denies and
# writes the token, second invocation reads it back and clears it in the same
# turn, so the next real attempt is denied again with no way through).
#
# A linked worktree has its own toplevel, so compare the shared git directory
# instead: a worktree under the project checkout gets the hook natively too.
common_dir() {
  (cd "$1" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)
}
project_dir="${CLAUDE_PROJECT_DIR:-}"
if [ -n "$project_dir" ] && [ -f "$project_dir/$relative_hook" ]; then
  project_common=$(common_dir "$project_dir")
  if [ -n "$project_common" ] && [ "$project_common" = "$(common_dir "$repo_root")" ]; then
    exit 0
  fi
fi

hook_path="$repo_root/$relative_hook"
[ -f "$hook_path" ] || exit 0

CLAUDE_PROJECT_DIR="$repo_root" bash "$hook_path" <<<"$input"
