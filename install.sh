#!/usr/bin/env bash
# Install the rcmd client on Termux.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PREFIX="${PREFIX:-$HOME/../usr}"
[ -d "$PREFIX" ] || PREFIX="/data/data/com.termux/files/usr"

command -v curl >/dev/null 2>&1 || { echo "run: pkg install curl"; exit 1; }
command -v jq   >/dev/null 2>&1 || { echo "run: pkg install jq";   exit 1; }

mkdir -p "$PREFIX/bin"
install -m 700 "$SCRIPT_DIR/rcmd.sh" "$PREFIX/bin/rcmd"
ln -sf "$PREFIX/bin/rcmd" "$PREFIX/bin/rcmd-token"

echo "Installed: $PREFIX/bin/rcmd (and symlink rcmd-token)"
echo
echo "Next: get the security token from your laptop (file: secret.json), then run:"
echo "  rcmd-token <your-security-token>"
echo "Test with:"
echo "  rcmd node -v"