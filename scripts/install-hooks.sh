#!/bin/sh
# Install Pulldown's git hooks (run once after cloning).
set -e
root=$(git rev-parse --show-toplevel)
cp "$root/scripts/git-hooks/commit-msg" "$root/.git/hooks/commit-msg"
chmod +x "$root/.git/hooks/commit-msg"
echo "Installed commit-msg hook (sequential commit numbers)."
