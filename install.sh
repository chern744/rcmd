#!/usr/bin/env bash
# Install the rcmd client on Termux.
#
# `rcmd` is installed as a SYMLINK into this clone, so after `git pull` the
# installed command is updated automatically — just re-run this script once
# if the clone moves.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PREFIX="${PREFIX:-$HOME/../usr}"
[ -d "$PREFIX" ] || PREFIX="/data/data/com.termux/files/usr"

command -v curl >/dev/null 2>&1 || { echo "run: pkg install curl"; exit 1; }
command -v jq   >/dev/null 2>&1 || { echo "run: pkg install jq";   exit 1; }
command -v base64 >/dev/null 2>&1 || { echo "run: pkg install coreutils"; exit 1; }

mkdir -p "$PREFIX/bin"
chmod +x "$SCRIPT_DIR/rcmd.sh"
ln -sf "$SCRIPT_DIR/rcmd.sh" "$PREFIX/bin/rcmd"
ln -sf "$SCRIPT_DIR/rcmd.sh" "$PREFIX/bin/rcmd-token"

echo "Installed: $PREFIX/bin/rcmd -> $SCRIPT_DIR/rcmd.sh"
echo "           $PREFIX/bin/rcmd-token -> $SCRIPT_DIR/rcmd.sh"
echo
echo "Because it is a symlink, 'git pull' updates rcmd automatically."
echo
echo "Next: get the security token from your laptop (file: secret.json), then run:"
echo "  rcmd-token <your-security-token>"
echo "Check the client/server match with:  rcmd --version"
echo "Test with:                           rcmd node -v"