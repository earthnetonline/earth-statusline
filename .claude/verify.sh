#!/bin/bash
# Shim: the suite lives in test/ so it's discoverable to anyone cloning this.
# This path is what ~/.claude/hooks/stop-verify.sh looks for.
exec "$(dirname "$0")/../test/verify.sh" "$@"
