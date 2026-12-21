#!/usr/bin/env bash
# rcmd — run a command on the laptop from Termux.
#
# Usage:   rcmd [options] <command> [args...]
#          rcmd-token <security-token>
#
# Options: -C, --cwd <dir>      change the laptop working directory first (persists)
#          -t, --timeout <sec>  timeout for this command (default 120, max 600)
#          -s, --session <id>   separate working dir / env state (default "default")
#          -h, --help
#
# Examples: rcmd node -v
#           rcmd npm -v
#           rcmd cd D:/projects/myapp
#           rcmd -C D:/projects/myapp npm run build
#           rcmd "dir /b"
#
set -euo pipefail

CONFIG_DIR="$HOME/.config/rcmd"
CONFIG_FILE="$CONFIG_DIR/config.json"
BASE_URL="https://rcmd.proksycloud.stream"

die() { echo "rcmd: error: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
rcmd — run a command on the laptop

Usage:  rcmd [options] <command> [args...]
        rcmd-token <security-token>

Options:
  -C, --cwd <dir>       change laptop working directory first (persists)
  -t, --timeout <sec>   per-command timeout (default 120, max 600)
  -s, --session <id>    separate cwd/env session (default "default")
  -h, --help

Builtins on the laptop: cd, pwd, export, unset, set (state persists per session).
Examples:
  rcmd node -v
  rcmd npm -v
  rcmd cd D:/projects/myapp
  rcmd -C D:/projects/myapp npm run build
  rcmd "dir /b"
EOF
}

cmd_name="$(basename "$0")"

# `rcmd-token <secret>` works because install.sh symlinks rcmd-token -> rcmd.
if [[ "$cmd_name" == "rcmd-token" || "${1:-}" == "--token" ]]; then
  [[ "${1:-}" != "--token" ]] || shift
  [[ -n "${1:-}" ]] || die "usage: rcmd-token <security-token>"
  mkdir -p "$CONFIG_DIR"
  printf '{ "token": "%s" }\n' "$1" > "$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE"
  echo "Token saved to $CONFIG_FILE"
  exit 0
fi

# Options -------------------------------------------------------------------
CWD=""; TIMEOUT=""; SESSION=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -C|--cwd)     [[ -n "${2:-}" ]] || die "$1 needs a directory"; CWD="$2"; shift 2 ;;
    -t|--timeout) [[ -n "${2:-}" ]] || die "$1 needs seconds";      TIMEOUT="$2"; shift 2 ;;
    -s|--session) [[ -n "${2:-}" ]] || die "$1 needs an id";        SESSION="$2"; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    --)           shift; break ;;
    *)            break ;;
  esac
done

[[ "$TIMEOUT" =~ ^[0-9]+$ || -z "$TIMEOUT" ]] || die "--timeout must be a number of seconds"

# Dependencies + config -----------------------------------------------------
command -v curl >/dev/null 2>&1 || die "curl not found. Install: pkg install curl"
command -v jq   >/dev/null 2>&1 || die "jq not found. Install: pkg install jq"

[[ $# -gt 0 ]] || { usage; exit 1; }

[[ -f "$CONFIG_FILE" ]] || die "no token configured. Run: rcmd-token <your-security-token>"
TOKEN="$(jq -r '.token // empty' "$CONFIG_FILE")"
[[ -n "$TOKEN" ]] || die "config at $CONFIG_FILE has no token field"

# Request -------------------------------------------------------------------
args_json="$(printf '%s\0' "$@" | tr '\0' '\n' | jq -R -s -c 'split("\n") | map(select(length > 0))')"

payload="$(jq -n -c \
  --argjson args "$args_json" \
  --arg cwd "$CWD" \
  --arg timeout "$TIMEOUT" \
  '{args: $args}
   + (if $cwd != "" then {cwd: $cwd} else {} end)
   + (if $timeout != "" then {timeout: ($timeout | tonumber)} else {} end)')"

curl_args=(-sS -X POST "$BASE_URL/run"
  -H "Content-Type: application/json"
  -H "X-RCMD-TOKEN: $TOKEN")

if [[ -n "$SESSION" ]]; then
  curl_args+=(-H "X-RCMD-SESSION: $SESSION")
fi

response="$(curl "${curl_args[@]}" --data-binary "$payload")" || die "request to $BASE_URL failed"

ok="$(printf '%s' "$response" | jq -r '.ok // false')"
if [[ "$ok" != "true" ]]; then
  printf '%s' "$response" | jq -r '.error // "unknown error"' >&2
  [[ "$response" == *"invalid security token"* ]] && echo "Hint: re-run rcmd-token <token>" >&2
  exit 1
fi

# Output --------------------------------------------------------------------
stdout="$(printf '%s' "$response" | jq -r '.stdout')"
stderr="$(printf '%s' "$response" | jq -r '.stderr')"

[[ -n "$stdout" ]] && printf '%s\n' "$stdout"
[[ -n "$stderr" ]] && printf '%s\n' "$stderr" >&2

code="$(printf '%s' "$response" | jq -r '.code // 0')"
exit "$code"
