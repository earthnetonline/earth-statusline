#!/bin/bash
# Earth Status Line - Git Info
# Functions to gather git repository information

# Get git info for a directory
# Sets: branch, lines_added, lines_removed, staged_added, staged_removed
# Never fails: a non-repo, missing dir, or blank dir yields the empty defaults.
gather_git_info() {
    local dir="${1:-}"

    branch=''
    lines_added=0
    lines_removed=0
    staged_added=0
    staged_removed=0

    # `cd ""` succeeds and stays put, which would silently report the calling
    # process's repo as if it were the workspace. Require a real directory.
    [ -n "$dir" ] && [ -d "$dir" ] || return 0

    # Branch names may contain '|', so fields are joined on a unit separator:
    # git forbids control characters in refs, so it cannot appear in the data.
    local us=$'\x1f'

    # Use subshell to avoid changing working directory
    local git_output
    git_output=$(
        cd "$dir" 2>/dev/null || exit 1
        git -c core.useBuiltinFSMonitor=false rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 1

        local b a r sa sr
        b=$(git -c core.useBuiltinFSMonitor=false branch --show-current 2>/dev/null || echo '')
        # Detached HEAD reports no branch; fall back to the short SHA so the
        # line still says where you are. Empty on a repo with no commits yet.
        if [ -z "$b" ]; then
            b=$(git -c core.useBuiltinFSMonitor=false rev-parse --short HEAD 2>/dev/null || echo '')
        fi

        # Unstaged changes
        local diff_stats
        diff_stats=$(git -c core.useBuiltinFSMonitor=false diff --shortstat 2>/dev/null || echo '')
        if [ -n "$diff_stats" ]; then
            a=$(echo "$diff_stats" | sed -n 's/.* \([0-9]*\) insertion.*/\1/p')
            r=$(echo "$diff_stats" | sed -n 's/.* \([0-9]*\) deletion.*/\1/p')
        fi

        # Staged changes
        local staged_stats
        staged_stats=$(git -c core.useBuiltinFSMonitor=false diff --staged --shortstat 2>/dev/null || echo '')
        if [ -n "$staged_stats" ]; then
            sa=$(echo "$staged_stats" | sed -n 's/.* \([0-9]*\) insertion.*/\1/p')
            sr=$(echo "$staged_stats" | sed -n 's/.* \([0-9]*\) deletion.*/\1/p')
        fi

        printf '%s' "${b:-}${us}${a:-0}${us}${r:-0}${us}${sa:-0}${us}${sr:-0}"
    ) || return 0

    if [ -n "$git_output" ]; then
        # Out-params: read by the adapter after it calls this function.
        # shellcheck disable=SC2034
        IFS="$us" read -r branch lines_added lines_removed staged_added staged_removed <<<"$git_output" || true
    fi

    # A branch is free-form text from outside; the counts must stay numeric
    # because callers compare and print them as integers.
    ensure_int lines_added 0
    ensure_int lines_removed 0
    ensure_int staged_added 0
    ensure_int staged_removed 0
}
