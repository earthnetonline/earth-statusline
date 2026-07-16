#!/bin/bash
# verify.sh — Project verification gate
#
# Called by ~/.claude/hooks/stop-verify.sh before Claude can end a session
# that touched files in this project. Must exit 0 if everything is green.
#
# This is a statusline: its failure mode is printing NOTHING and giving the
# user no error to search for. So the bar here is "never dies, never lies" —
# every case below is one that previously produced a blank line or bad data.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO_ROOT=$(pwd)
ADAPTER="$REPO_ROOT/adapters/claude.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { printf '  \033[32m✔\033[0m %s\n' "$1"; pass=$((pass + 1)); }
ko() { printf '  \033[31m✘\033[0m %s\n      got: %s\n' "$1" "$2"; fail=$((fail + 1)); }

# Strip ANSI so assertions match on text, not color bytes.
strip() { sed $'s/\033\[[0-9;]*m//g'; }

# Build a throwaway git repo. Args: path, branch
mkrepo() {
    local path=$1 branch=${2:-main}
    mkdir -p "$path"
    git -C "$path" init -q
    git -C "$path" symbolic-ref HEAD "refs/heads/$branch"
    printf 'seed\n' > "$path/file.txt"
    git -C "$path" add -A
    git -C "$path" -c user.email=t@t -c user.name=t commit -qm init
}

json_dir() { printf '{"workspace":{"current_dir":"%s"},"model":{"display_name":"M"}}' "$1"; }

echo "earth-statusline verify"

# ── 1. Path resolution ────────────────────────────────────────────────
# The bug that started this: a *relative* symlink resolved against $PWD
# instead of the link's own dir, so the adapter died before printing.
echo "path resolution"

mkrepo "$TMP/work" main

ln -s "$ADAPTER" "$TMP/abs-link.sh"
mkdir -p "$TMP/nest"
ln -s "../$(basename "$REPO_ROOT")/adapters/claude.sh" "$TMP/nest/rel-link.sh" 2>/dev/null || true
# A relative link that genuinely needs resolving against its own directory:
mkdir -p "$TMP/linkdir"
ln -s "$ADAPTER" "$TMP/linkdir/direct.sh"
ln -s "direct.sh" "$TMP/linkdir/chained.sh"

for entry in "$ADAPTER" "$TMP/abs-link.sh" "$TMP/linkdir/direct.sh" "$TMP/linkdir/chained.sh"; do
    label=$(basename "$entry")
    for from in "$REPO_ROOT" "$TMP" "/tmp" "$HOME"; do
        out=$(cd "$from" && json_dir "$TMP/work" | "$entry" 2>&1 | strip)
        if [ -n "$out" ] && [[ "$out" != *"No such file"* ]]; then
            :
        else
            ko "$label runs from $from" "$out"
            continue 2
        fi
    done
    ok "$label resolves from any cwd (incl. chained + relative hops)"
done

# ── 2. Malformed input must degrade, not crash ────────────────────────
echo "input boundary"

for case_name in "empty stdin::" "malformed::not json at all" "empty object::{}" "null fields::{\"workspace\":null,\"model\":null}"; do
    name=${case_name%%::*}
    payload=${case_name#*::}
    out=$(printf '%s' "$payload" | "$ADAPTER" 2>&1)
    code=$?
    plain=$(printf '%s' "$out" | strip)
    if [ $code -ne 0 ]; then
        ko "$name exits 0" "exit=$code $plain"
    elif printf '%s' "$plain" | grep -qiE 'unbound variable|division by 0|integer expression|parse error|No such file|command not found'; then
        ko "$name emits no shell errors" "$plain"
    else
        ok "$name degrades cleanly"
    fi
done

# ── 3. No repo leakage ────────────────────────────────────────────────
# `cd ""` succeeds and stays put, so a missing current_dir used to report
# whatever repo the *caller* happened to be sitting in.
echo "workspace isolation"

mkrepo "$TMP/leaky" leaky-branch-name
out=$(cd "$TMP/leaky" && printf '{}' | "$ADAPTER" 2>&1 | strip)
if printf '%s' "$out" | grep -q 'leaky-branch-name'; then
    ko "blank current_dir must not report the caller's repo" "$out"
else
    ok "blank current_dir reports no git info"
fi

out=$(cd "$TMP/leaky" && json_dir "/no/such/path/anywhere" | "$ADAPTER" 2>&1 | strip)
if printf '%s' "$out" | grep -q 'leaky-branch-name'; then
    ko "nonexistent current_dir must not report the caller's repo" "$out"
else
    ok "nonexistent current_dir reports no git info"
fi

# ── 4. Branch names are free-form ─────────────────────────────────────
# '|' is legal in a git ref and used to be the field delimiter.
echo "git parsing"

mkrepo "$TMP/piped" 'feat|weird'
out=$(json_dir "$TMP/piped" | "$ADAPTER" 2>&1 | strip)
if printf '%s' "$out" | grep -qF 'feat|weird'; then
    ok "branch containing '|' survives field split"
else
    ko "branch containing '|' survives field split" "$out"
fi

mkrepo "$TMP/detached" main
sha=$(git -C "$TMP/detached" rev-parse --short HEAD)
git -C "$TMP/detached" checkout -q --detach HEAD
out=$(json_dir "$TMP/detached" | "$ADAPTER" 2>&1 | strip)
if printf '%s' "$out" | grep -qF "$sha"; then
    ok "detached HEAD falls back to short SHA"
else
    ko "detached HEAD falls back to short SHA" "$out"
fi

out=$(json_dir "$TMP" | "$ADAPTER" 2>&1 | strip)
if [ -n "$out" ]; then
    ok "non-repo directory renders without git segment"
else
    ko "non-repo directory renders without git segment" "(empty)"
fi

# ── 5. Context math must never print nonsense ─────────────────────────
echo "context window"

ctx_json() { printf '{"workspace":{"current_dir":"%s"},"model":{"display_name":"M"},"context_window":{"context_window_size":%s,"current_usage":{"input_tokens":%s}}}' "$TMP" "$1" "$2"; }

for spec in "100 150::over-budget" "0 5::zero-size" "200000 80000::normal"; do
    args=${spec%%::*}
    label=${spec#*::}
    # shellcheck disable=SC2086
    out=$(ctx_json $args | "$ADAPTER" 2>&1 | strip)
    if printf '%s' "$out" | grep -qE -- '-[0-9]+%'; then
        ko "$label never renders a negative percent" "$out"
    else
        ok "$label renders a sane percent"
    fi
done

out=$(ctx_json 200000 80000 | "$ADAPTER" 2>&1 | strip)
if printf '%s' "$out" | grep -q '60%'; then
    ok "context percent is arithmetically correct (80k/200k → 60%)"
else
    ko "context percent is arithmetically correct" "$out"
fi

# ── 6. Token formatting ───────────────────────────────────────────────
echo "utils"

# shellcheck source=/dev/null
source "$REPO_ROOT/core/utils.sh"
check_fmt() {
    local got
    got=$(format_tokens "$1")
    [ "$got" = "$2" ] && ok "format_tokens($1) = $2" || ko "format_tokens($1) = $2" "$got"
}
check_fmt 0 "0"
check_fmt 999 "999"
check_fmt 1500 "1.5k"
check_fmt 1543210 "1.5M"
check_fmt "garbage" "0"

check_int() {
    local v=$1
    ensure_int v 0
    [ "$v" = "$2" ] && ok "ensure_int($1) = $2" || ko "ensure_int($1) = $2" "$v"
}
check_int 42 42
check_int "" 0
check_int "abc" 0
check_int "12abc" 0
check_int "-" 0

# ── 7. Installer ──────────────────────────────────────────────────────
# install.sh is the one script every user runs. Exercise it against a local
# clone (no network) in a throwaway HOME.
echo "installer"

ORIGIN="$TMP/origin.git"
git clone -q --bare "$REPO_ROOT" "$ORIGIN" 2>/dev/null

run_install() {
    local home=$1; shift
    mkdir -p "$home"
    env HOME="$home" \
        EARTH_STATUSLINE_REPO="$ORIGIN" \
        EARTH_STATUSLINE_DIR="$home/.earth-statusline" \
        CLAUDE_CONFIG_DIR="$home/.claude" \
        bash "$REPO_ROOT/install.sh" "$@" 2>&1
}

H="$TMP/home-fresh"
if out=$(run_install "$H"); then
    if [ -L "$H/.claude/statusline-command.sh" ] &&
       printf '%s' "$out" | grep -q 'smoke test passed' &&
       [ "$(jq -r '.statusLine.type' "$H/.claude/settings.json" 2>/dev/null)" = "command" ]; then
        ok "fresh install links, smoke-tests, and configures settings.json"
    else
        ko "fresh install links, smoke-tests, and configures settings.json" "$out"
    fi
else
    ko "fresh install succeeds" "$out"
fi

if out=$(run_install "$H"); then
    ok "re-running the installer is idempotent"
else
    ko "re-running the installer is idempotent" "$out"
fi

H="$TMP/home-existing-statusline"
mkdir -p "$H/.claude"
printf '{"statusLine":{"type":"command","command":"/my/own.sh"},"model":"opus"}' > "$H/.claude/settings.json"
out=$(run_install "$H" || true)
if [ "$(jq -r '.statusLine.command' "$H/.claude/settings.json")" = "/my/own.sh" ] &&
   [ "$(jq -r '.model' "$H/.claude/settings.json")" = "opus" ]; then
    ok "existing statusLine is never overwritten"
else
    ko "existing statusLine is never overwritten" "$(cat "$H/.claude/settings.json")"
fi

H="$TMP/home-other-keys"
mkdir -p "$H/.claude"
printf '{"model":"opus","permissions":{"allow":["Bash(ls)"]}}' > "$H/.claude/settings.json"
out=$(run_install "$H" || true)
if [ "$(jq -r '.model' "$H/.claude/settings.json")" = "opus" ] &&
   [ "$(jq -r '.permissions.allow[0]' "$H/.claude/settings.json")" = "Bash(ls)" ] &&
   [ "$(jq -r '.statusLine.type' "$H/.claude/settings.json")" = "command" ]; then
    ok "merging into settings.json preserves existing keys"
else
    ko "merging into settings.json preserves existing keys" "$(cat "$H/.claude/settings.json")"
fi

H="$TMP/home-bad-json"
mkdir -p "$H/.claude"
printf '{ this is not json' > "$H/.claude/settings.json"
out=$(run_install "$H" || true)
if [ "$(cat "$H/.claude/settings.json")" = '{ this is not json' ]; then
    ok "invalid settings.json is left untouched"
else
    ko "invalid settings.json is left untouched" "$(cat "$H/.claude/settings.json")"
fi

H="$TMP/home-foreign"
mkdir -p "$H/.earth-statusline"
git -C "$H/.earth-statusline" init -q
git -C "$H/.earth-statusline" remote add origin https://github.com/someone/else.git
if run_install "$H" >/dev/null 2>&1; then
    ko "refuses to pull over an unrelated checkout" "installer succeeded"
else
    ok "refuses to pull over an unrelated checkout"
fi

H="$TMP/home-no-settings"
out=$(run_install "$H" --no-settings || true)
if [ ! -e "$H/.claude/settings.json" ] && printf '%s' "$out" | grep -q 'statusLine'; then
    ok "--no-settings prints the snippet instead of writing"
else
    ko "--no-settings prints the snippet instead of writing" "$out"
fi

# ── 8. Static analysis ────────────────────────────────────────────────
echo "static analysis"

# bash -n needs no dependencies, so it always runs.
for f in adapters/claude.sh core/colors.sh core/git.sh core/utils.sh install.sh; do
    if err=$(bash -n "$f" 2>&1); then
        ok "$f parses"
    else
        ko "$f parses" "$err"
    fi
done

if command -v shellcheck >/dev/null 2>&1; then
    if err=$(shellcheck -S warning adapters/claude.sh core/*.sh install.sh 2>&1); then
        ok "shellcheck clean"
    else
        ko "shellcheck clean" "$err"
    fi
else
    printf '  \033[33m–\033[0m shellcheck not installed, skipping (brew install shellcheck)\n'
fi

# ── Result ────────────────────────────────────────────────────────────
echo
if [ "$fail" -gt 0 ]; then
    printf '\033[31mFAIL\033[0m  %d passed, %d failed\n' "$pass" "$fail"
    exit 1
fi
printf '\033[32mPASS\033[0m  %d checks\n' "$pass"
