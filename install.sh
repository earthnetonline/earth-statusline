#!/bin/bash
# earth-statusline installer
#
# Usage:  curl -fsSL https://raw.githubusercontent.com/earthnetonline/earth-statusline/main/install.sh | bash
#
# Flags (pass with:  ... | bash -s -- --no-settings)
#   --no-settings   don't touch settings.json; print the snippet instead
#   --dir PATH      install somewhere other than ~/.earth-statusline

set -euo pipefail

# Overridable so the test suite can install from a local clone without network.
REPO_URL="${EARTH_STATUSLINE_REPO:-https://github.com/earthnetonline/earth-statusline.git}"
INSTALL_DIR="${EARTH_STATUSLINE_DIR:-$HOME/.earth-statusline}"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
CONFIGURE_SETTINGS=1

while [ $# -gt 0 ]; do
    case "$1" in
        --no-settings) CONFIGURE_SETTINGS=0; shift ;;
        --dir) INSTALL_DIR="${2:?--dir needs a path}"; shift 2 ;;
        -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
        *) echo "unknown flag: $1" >&2; exit 2 ;;
    esac
done

STATUSLINE_LINK="$CLAUDE_DIR/statusline-command.sh"
SETTINGS="$CLAUDE_DIR/settings.json"

die()  { printf '\nerror: %s\n\n' "$1" >&2; exit 1; }
warn() { printf 'warning: %s\n' "$1" >&2; }

echo "installing earth-statusline..."

# ── dependencies ──────────────────────────────────────────────────────
missing=''
for tool in jq git; do
    command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
if [ -n "$missing" ]; then
    printf '\nrequired but not installed:%s\n\n' "$missing" >&2
    printf 'install first:\n' >&2
    printf '  macos:   brew install%s\n' "$missing" >&2
    printf '  linux:   sudo apt-get install%s\n\n' "$missing" >&2
    exit 1
fi

# ── clone or update ───────────────────────────────────────────────────
# Never `git pull` blind: the directory may be someone else's checkout, or
# carry local edits worth more than this update.
if [ -d "$INSTALL_DIR/.git" ]; then
    # Identify the checkout by its contents, not its remote URL: forks, SSH
    # vs HTTPS remotes, mirrors and local clones are all legitimately ours,
    # and a URL substring would also match an unrelated repo living at a path
    # that happens to contain the project name.
    if [ ! -f "$INSTALL_DIR/adapters/claude.sh" ] || [ ! -d "$INSTALL_DIR/core" ]; then
        die "$INSTALL_DIR is a git checkout, but not earth-statusline.
       move it aside, or install elsewhere with --dir PATH"
    fi

    if ! git -C "$INSTALL_DIR" diff --quiet 2>/dev/null ||
       ! git -C "$INSTALL_DIR" diff --staged --quiet 2>/dev/null; then
        warn "local changes in $INSTALL_DIR — leaving the checkout alone"
    elif git -C "$INSTALL_DIR" pull --ff-only -q 2>/dev/null; then
        echo "updated existing installation"
    else
        warn "couldn't fast-forward $INSTALL_DIR — leaving it as-is"
    fi
elif [ -e "$INSTALL_DIR" ]; then
    die "$INSTALL_DIR exists but is not a git checkout. move it aside, or use --dir PATH"
else
    echo "cloning to $INSTALL_DIR..."
    git clone -q "$REPO_URL" "$INSTALL_DIR" || die "clone failed"
fi

[ -x "$INSTALL_DIR/adapters/claude.sh" ] || die "adapter missing from $INSTALL_DIR — bad checkout?"

# ── symlink ───────────────────────────────────────────────────────────
mkdir -p "$CLAUDE_DIR"
if [ -L "$STATUSLINE_LINK" ]; then
    rm "$STATUSLINE_LINK"
elif [ -e "$STATUSLINE_LINK" ]; then
    backup="$STATUSLINE_LINK.backup.$(date +%s)"
    mv "$STATUSLINE_LINK" "$backup"
    warn "existing $STATUSLINE_LINK moved to $backup"
fi
# Absolute on purpose: a relative link is resolved by the adapter, but an
# absolute one keeps the link readable in `ls` and independent of $CLAUDE_DIR.
ln -s "$INSTALL_DIR/adapters/claude.sh" "$STATUSLINE_LINK"
echo "linked to $STATUSLINE_LINK"

# ── smoke test ────────────────────────────────────────────────────────
# Catch a broken install here, where there's an error to read. A statusline
# that fails inside Claude Code just renders nothing.
smoke=$(printf '{"workspace":{"current_dir":"%s"},"model":{"display_name":"test"}}' "$HOME" \
        | "$STATUSLINE_LINK" 2>&1) || die "the statusline failed to run:
$smoke"
[ -n "$smoke" ] || die "the statusline ran but printed nothing"
echo "smoke test passed"

# ── settings.json ─────────────────────────────────────────────────────
snippet='  {
    "statusLine": {
      "type": "command",
      "command": "~/.claude/statusline-command.sh"
    }
  }'

configured=0
if [ "$CONFIGURE_SETTINGS" -eq 1 ]; then
    if [ ! -e "$SETTINGS" ]; then
        printf '{\n  "statusLine": {\n    "type": "command",\n    "command": "~/.claude/statusline-command.sh"\n  }\n}\n' > "$SETTINGS"
        echo "wrote $SETTINGS"
        configured=1
    elif ! jq -e . "$SETTINGS" >/dev/null 2>&1; then
        warn "$SETTINGS isn't valid JSON — not touching it"
    elif jq -e '.statusLine' "$SETTINGS" >/dev/null 2>&1; then
        warn "$SETTINGS already defines a statusLine — not overwriting it"
    else
        backup="$SETTINGS.backup.$(date +%s)"
        cp "$SETTINGS" "$backup"
        tmp=$(mktemp)
        if jq '.statusLine = {"type":"command","command":"~/.claude/statusline-command.sh"}' \
             "$SETTINGS" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
            mv "$tmp" "$SETTINGS"
            echo "added statusLine to $SETTINGS (backup: $backup)"
            configured=1
        else
            rm -f "$tmp"
            warn "couldn't update $SETTINGS"
        fi
    fi
fi

echo ""
if [ "$configured" -eq 1 ]; then
    echo "done — restart claude code. (°ω°)"
else
    echo "almost done. add this to $SETTINGS:"
    echo ""
    echo "$snippet"
    echo ""
    echo "then restart claude code. (°ω°)"
fi
echo ""
