#!/bin/bash
# Earth Status Line - Claude Code Adapter
# Statusline for Claude Code CLI
#
# Line 1: Repo/code context
# Line 2: Session/context info

set -euo pipefail

# Resolve paths relative to this script's location (following symlinks).
# Walks the symlink chain handling both absolute and relative targets — the
# previous one-line readlink broke when invoked via a *relative* symlink
# (target resolved against the wrong base directory).
SCRIPT_PATH="${BASH_SOURCE[0]}"
while [ -L "$SCRIPT_PATH" ]; do
  LINK_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
  TARGET="$(readlink "$SCRIPT_PATH")"
  case "$TARGET" in
    /*) SCRIPT_PATH="$TARGET" ;;
    *)  SCRIPT_PATH="$LINK_DIR/$TARGET" ;;
  esac
done
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
CORE_DIR="$(dirname "$SCRIPT_DIR")/core"

# Source core components
# shellcheck source=../core/colors.sh
source "$CORE_DIR/colors.sh"
# shellcheck source=../core/git.sh
source "$CORE_DIR/git.sh"
# shellcheck source=../core/utils.sh
source "$CORE_DIR/utils.sh"

# Claude auto-compacts context around 22% remaining, so we normalize
# the mood indicators against this threshold (treat it as "0%")
AUTOCOMPACT_THRESHOLD=22

# Field separator for the jq pass below. Control characters are the one thing
# neither a path nor a git ref may contain, so they can't corrupt the split.
US=$'\x1f'

# Read JSON from Claude Code. This is a system boundary: anything malformed
# degrades to an empty object rather than killing the line, because a crashed
# statusline prints nothing at all and gives the user nothing to debug.
input=$(cat 2>/dev/null || true)
if [ -z "$input" ] || ! jq -e . >/dev/null 2>&1 <<<"$input"; then
    input='{}'
fi

# Extract every field in a single jq pass. The statusline re-renders constantly,
# so this stays one process rather than one per field.
# current_usage is absent as often as not; -1 means "no context data".
fields=$(jq -r --arg us "$US" '
    [ .workspace.current_dir // ""
    , ( # The two everyday modes show their mode name in place of the model name:
        # Fable is "gangsta", Opus is "sup". Any other model keeps its own name.
        (.model.id // "" | tostring) as $id
        | if   ($id | test("fable")) then "gangsta"
          elif ($id | test("opus"))  then "sup"
          else .model.display_name // .model.id // "unknown" end )
    , .context_window.total_input_tokens // 0
    , .context_window.total_output_tokens // 0
    , ( if .context_window.current_usage == null then -1
        else ( (.context_window.current_usage.input_tokens // 0)
             + (.context_window.current_usage.cache_creation_input_tokens // 0)
             + (.context_window.current_usage.cache_read_input_tokens // 0) )
        end )
    , .context_window.context_window_size // 0
    ] | map(tostring) | join($us)
' <<<"$input" 2>/dev/null || true)

dir=''; model='unknown'; total_input=0; total_output=0; current=-1; size=0
IFS="$US" read -r dir model total_input total_output current size <<<"$fields" || true

# jq can emit a non-numeric value if the payload types are unexpected.
ensure_int total_input 0
ensure_int total_output 0
ensure_int current -1
ensure_int size 0

# basename '' is '', so guard rather than render an empty segment.
dir_name=''
[ -n "$dir" ] && dir_name=$(basename "$dir")

# Get git info. gather_git_info ignores a blank or non-existent dir; without
# that guard `cd ""` silently succeeds and reports the *caller's* repo.
# These are its out-params, declared here so the contract is visible at the
# call site rather than only inside core/git.sh.
branch=''
lines_added=0
lines_removed=0
staged_added=0
staged_removed=0
gather_git_info "$dir"

# Context window calculation
ctx=''
ctx_color=''
kaomoji=''
if [ "$current" -ge 0 ] && [ "$size" -gt 0 ]; then
    remaining=$((100 - (current * 100 / size)))
    # Usage can exceed the window (and size can be a placeholder), so clamp
    # instead of rendering nonsense like "-400%".
    [ "$remaining" -lt 0 ] && remaining=0
    [ "$remaining" -gt 100 ] && remaining=100

    # Normalize remaining % against auto-compact threshold for mood/color
    # This maps [threshold, 100] → [0, 100] so mood reflects proximity to auto-compact
    effective_remaining=$(( (remaining - AUTOCOMPACT_THRESHOLD) * 100 / (100 - AUTOCOMPACT_THRESHOLD) ))
    [ "$effective_remaining" -lt 0 ] && effective_remaining=0

    ctx_color=$(get_context_color "$effective_remaining")
    ctx="${remaining}%"
    kaomoji=$(get_mood_kaomoji "$effective_remaining")
fi

# Format tokens
input_fmt=$(format_tokens "$total_input")
output_fmt=$(format_tokens "$total_output")

# ============================================================
# LINE 1: Repo/Code
# ============================================================
line1=''
if [ -n "$dir_name" ]; then
    line1=$(printf "${C_DIR}%s${C_RESET}" "$dir_name")
fi
if [ -n "$branch" ]; then
    [ -n "$line1" ] && line1="$line1 "
    line1="$line1$(printf "${C_DIM}>${C_RESET} ${C_BRANCH}%s${C_RESET}" "$branch")"
fi
# Show staged changes (if any) then unstaged changes
if [ "$staged_added" != "0" ] || [ "$staged_removed" != "0" ]; then
    line1="$line1 $(printf "${C_DIM}│${C_RESET} ${C_STAGED}✔+%s -%s${C_RESET}" "$staged_added" "$staged_removed")"
fi
if [ "$lines_added" != "0" ] || [ "$lines_removed" != "0" ]; then
    line1="$line1 $(printf "${C_DIM}│${C_RESET} ${C_ADD}+%s${C_RESET} ${C_DEL}-%s${C_RESET}" "$lines_added" "$lines_removed")"
fi

# ============================================================
# LINE 2: Context/Session
# ============================================================
line2=$(printf "${C_MODEL}%s${C_RESET}" "$model")
if [ -n "$ctx" ]; then
    line2="$line2 $(printf "${C_DIM}│${C_RESET} ${ctx_color}%s %s${C_RESET}" "$kaomoji" "$ctx")"
fi
if [ "$total_input" != "0" ] || [ "$total_output" != "0" ]; then
    line2="$line2 $(printf "${C_DIM}│${C_RESET} ${C_TOKENS}↓%s${C_RESET} ${C_DIM}/${C_RESET} ${C_TOKENS}↑%s${C_RESET}" "$input_fmt" "$output_fmt")"
fi

# Output with blank line separator. %s, not %b: the colors are already real
# escape bytes by now, and %b would mangle a backslash in a path or branch.
printf '%s\n\n%s' "$line1" "$line2"
