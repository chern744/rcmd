#!/usr/bin/env bash
# rcmd — run a command on the laptop from Termux.
#
# Usage:   rcmd [options] <command> [args...]
#          rcmd-token <security-token>
#
# Options: -C, --cwd <dir>       change the laptop working directory first (persists)
#          -t, --timeout <sec>   timeout for this command (0 = no timeout, default 120)
#          -s, --session <id>    separate working dir / env state (default "default")
#          -d, --detach          keep the process running if you Ctrl-C
#          -P, --no-prompt       don't print the working directory line
#          --send <text>         write a line to the process running in the session
#          -h, --help
#
# Output is streamed live, so long-running processes (dev servers, watchers,
# builds) reply as they run.
#
# Examples: rcmd node -v
#           rcmd npm -v
#           rcmd cd D:/projects/myapp
#           rcmd -t 0 npm run dev
#           rcmd --send "rs"            # poke the running process (e.g. nodemon)
#
set -uo pipefail

CONFIG_DIR="$HOME/.config/rcmd"
CONFIG_FILE="$CONFIG_DIR/config.json"
BASE_URL="https://rcmd.proksycloud.stream"

die() { echo "rcmd: error: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
rcmd — run a command on the laptop (output streams live)

Usage:  rcmd [options] <command> [args...]
        rcmd-token <security-token>

Options:
  -C, --cwd <dir>       change laptop working directory first (persists)
  -t, --timeout <sec>   per-command timeout; 0 = no limit (default 120, max 600)
  -s, --session <id>    separate cwd/env session (default "default")
  -d, --detach          keep the process running on the laptop if you Ctrl-C
  -P, --no-prompt       don't print the working directory prompt line
      --send <text>     write a line to stdin of the process running in the session
  -h, --help

The working directory of each call is printed first as a prompt, e.g.  D:\proj>
Builtins on the laptop: cd, pwd, export, unset, set (state persists per session).
Examples:
  rcmd node -v
  rcmd npm -v
  rcmd cd D:/projects/myapp
  rcmd -C D:/projects/myapp npm run build
  rcmd -t 0 npm run dev          # streams until you Ctrl-C
  rcmd --send "rs"               # send a line to the running process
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
CWD=""; TIMEOUT=""; SESSION=""; SEND=""; HAS_SEND=0
DETACH=0; SHOW_PROMPT=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    -C|--cwd)     [[ -n "${2:-}" ]] || die "$1 needs a directory"; CWD="$2"; shift 2 ;;
    -t|--timeout) [[ -n "${2:-}" ]] || die "$1 needs seconds";      TIMEOUT="$2"; shift 2 ;;
    -s|--session) [[ -n "${2:-}" ]] || die "$1 needs an id";        SESSION="$2"; shift 2 ;;
    --send)       [[ -n "${2:-}" ]] || die "--send needs text";      SEND="$2"; HAS_SEND=1; shift 2 ;;
    -d|--detach)  DETACH=1; shift ;;
    -P|--no-prompt) SHOW_PROMPT=0; shift ;;
    -h|--help)    usage; exit 0 ;;
    --)           shift; break ;;
    *)            break ;;
  esac
done

[[ "$TIMEOUT" =~ ^[0-9]+$ || -z "$TIMEOUT" ]] || die "--timeout must be a number of seconds (0 = no limit)"

# Dependencies + config -----------------------------------------------------
command -v curl   >/dev/null 2>&1 || die "curl not found. Install: pkg install curl"
command -v jq     >/dev/null 2>&1 || die "jq not found. Install: pkg install jq"
command -v base64 >/dev/null 2>&1 || die "base64 not found. Install: pkg install coreutils"

[[ -f "$CONFIG_FILE" ]] || die "no token configured. Run: rcmd-token <your-security-token>"
TOKEN="$(jq -r '.token // empty' "$CONFIG_FILE")"
[[ -n "$TOKEN" ]] || die "config at $CONFIG_FILE has no token field"

auth_headers=(-H "Content-Type: application/json" -H "X-RCMD-TOKEN: $TOKEN")
[[ -n "$SESSION" ]] && auth_headers+=(-H "X-RCMD-SESSION: $SESSION")

# Decode $1 to stdout/stderr without command substitution (which would strip newlines).
b64out() { printf '%s' "$1" | base64 -d 2>/dev/null || true; }
b64val() { printf '%s' "$1" | base64 -d 2>/dev/null || true; }

# --send: write a line to the running process's stdin -----------------------
if [[ $HAS_SEND -eq 1 ]]; then
  payload="$(jq -n -c --arg data "$SEND" --arg session "$SESSION" \
    '{data: ($data + "\n")} + (if $session != "" then {session: $session} else {} end)')"
  response="$(curl -sS -X POST "$BASE_URL/stdin" "${auth_headers[@]}" --data-binary "$payload")" \
    || die "request to $BASE_URL failed"
  if [[ "$(printf '%s' "$response" | jq -r '.ok // false')" == "true" ]]; then
    exit 0
  fi
  printf '%s\n' "$response" | jq -r '.error // "unknown error"' >&2
  exit 1
fi

[[ $# -gt 0 ]] || { usage; exit 1; }

# Request -------------------------------------------------------------------
args_json="$(printf '%s\0' "$@" | tr '\0' '\n' | jq -R -s -c 'split("\n") | map(select(length > 0))')"

payload="$(jq -n -c \
  --argjson args "$args_json" \
  --arg cwd "$CWD" \
  --arg timeout "$TIMEOUT" \
  --argjson detach "$DETACH" \
  '{args: $args, detach: ($detach == 1)}
   + (if $cwd != "" then {cwd: $cwd} else {} end)
   + (if $timeout != "" then {timeout: ($timeout | tonumber)} else {} end)')"

statusfile="$(mktemp 2>/dev/null || echo "/tmp/rcmd-status.$$")"
trap 'rm -f "$statusfile"' EXIT

# Stream: one jq process turns NDJSON events into TSV  type <TAB> base64(data) <TAB> code
code=0
ended=0
printed=0

while IFS=$'\t' read -r etype edata ecode; do
  case "$etype" in
    start)
      if [[ $SHOW_PROMPT -eq 1 ]]; then
        cwd_now="$(b64val "$edata")"
        [[ -n "$cwd_now" ]] && printf '%s> ' "$cwd_now" >&2
      fi
      ;;
    stdout) b64out "$edata"; printed=1 ;;
    stderr) b64out "$edata" >&2; printed=1 ;;
    error)  b64out "$edata" >&2; printf '\n' >&2; code=1; printed=1 ;;
    end)    code="${ecode:-0}"; ended=1 ;;
    ping)   : ;;
  esac
done < <(
  curl -sS -N -X POST "$BASE_URL/run" "${auth_headers[@]}" \
       --no-buffer --data-binary "$payload" |
  jq -r --unbuffered '[
      (.type // "?"),
      ((.data // .error // .cwd // "") | @base64),
      ((.code // 0) | tostring)
    ] | @tsv' 2>/dev/null
  printf '%s' "${PIPESTATUS[0]}" > "$statusfile"
)

curl_status="$(cat "$statusfile" 2>/dev/null || echo 1)"

if [[ $ended -eq 0 ]]; then
  echo >&2
  if [[ "$curl_status" != "0" ]]; then
    die "stream interrupted (curl exit $curl_status)"
  fi
  die "no end-of-command event received"
fi

# A prompt with no output would leave the cursor mid-line; close the line.
if [[ $SHOW_PROMPT -eq 1 && $printed -eq 0 ]]; then
  printf '\n' >&2
fi

exit "$code"