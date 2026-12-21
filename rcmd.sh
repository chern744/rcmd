#!/usr/bin/env bash
# rcmd — run a command on the laptop from Termux.
#
# Usage:   rcmd <command> [args...]   e.g.  rcmd node -v
# Setup:   rcmd-token <secret>        (once, after cloning)
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONFIG_DIR="$HOME/.config/rcmd"
CONFIG_FILE="$CONFIG_DIR/config.json"
BASE_URL="https://rcmd.proksycloud.stream"

die() { echo "rcmd: error: $*" >&2; exit 1; }

cmd_name="$(basename "$0")"

# Subcommands -------------------------------------------------------------
# `rcmd-token <secret>` works because install.sh symlinks rcmd-token -> rcmd.
if [[ "$cmd_name" == "rcmd-token" || "${1:-}" == "--token" ]]; then
  [[ "${1:-}" != "--token" ]] || shift
  [[ -n "${1:-}" ]] || die "usage: rcmd-token <security-token>"
  mkdir -p "$CONFIG_DIR"
  printf '{ "token": "%s" }\n' "$1" > "$CONFIG_DIR/config.json"
  chmod 600 "$CONFIG_DIR/config.json"
  echo "Token saved to $CONFIG_DIR/config.json"
  exit 0
fi

# Load config -------------------------------------------------------------
command -v curl >/dev/null 2>&1 || die "curl not found. Install: pkg install curl"
command -v jq   >/dev/null 2>&1 || die "jq not found. Install: pkg install jq"

[[ -f "$CONFIG_FILE" ]] || die "no token configured. Run: rcmd-token <your-security-token>"
TOKEN="$(jq -r '.token // empty' "$CONFIG_FILE")"
[[ -n "$TOKEN" ]] || die "config at $CONFIG_FILE has no token field"

# Run -----------------------------------------------------------------------
[[ $# -gt 0 ]] || die "usage: rcmd <command> [args...]"

payload="$(printf '%s\0' "$@" | tr '\0' '\n' | jq -R -s -c 'split("\n") | map(select(length > 0)) | { args: . }')"

response="$(curl -sS -X POST "$BASE_URL/run" \
  -H "Content-Type: application/json" \
  -H "X-RCMD-TOKEN: $TOKEN" \
  --data-binary "$payload" || die "request to $BASE_URL failed")"

ok="$(echo "$response" | jq -r '.ok // false')"
if [[ "$ok" != "true" ]]; then
  echo "$response" | jq -r '.error // "unknown error"' >&2
  [[ "$response" == *"invalid security token"* ]] && echo "Hint: re-run rcmd-token <token>" >&2
  exit 1
fi

echo "$response" | jq -r '.stdout' | sed 's/[[:space:]]*$//'
err="$(echo "$response" | jq -r '.stderr')"
[[ -n "$err" ]] && echo "$err" >&2

code="$(echo "$response" | jq -r '.code // 0')"
exit "$code"