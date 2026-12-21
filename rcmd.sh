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
#          --color/--no-color    force ANSI colour on/off (default: on in a terminal)
#          --send <text>         write a line to the process running in the session
#          --kill                stop the process running in the session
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
BASE_URL="${RCMD_URL:-https://rcmd.proksycloud.stream}"
CLIENT_VERSION="3.5.0"
CLIENT_PROTOCOL=2

die() { echo "rcmd: error: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
rcmd — run a command on the laptop (output streams live)

Usage:  rcmd [options] <command> [args...]
        rcmd-token <security-token>

Options:
  -C, --cwd <dir>       change laptop working directory first (persists)
  -t, --timeout <sec>   after N seconds send Ctrl+C and keep waiting for the
                        process to finish (default: no limit at all)
  -s, --session <id>    separate cwd/env session (default "default")
  -d, --detach          keep the process running on the laptop if you Ctrl-C
  -P, --no-prompt       don't print the working directory prompt line
  -i, --interactive     open an interactive console (PowerShell) in a real
                        pseudo-terminal: keys, Ctrl+C, arrows, resize, colours
      --color           force ANSI colour on (default: on when stdout is a terminal)
      --no-color        force ANSI colour off (e.g. when piping to a file)
      --no-color-map    keep the terminal's own palette instead of mapping the
                        Windows console colours (Campbell) onto it
      --send <text>     write a line to stdin of the process running in the session
      --interrupt       send Ctrl+C to the process in the session (soft: cleanup can run)
      --kill            stop the process running in the session now (whole process tree)
      --ps              list what is running in the sessions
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
DETACH=0; SHOW_PROMPT=1; SHOW_VERSION=0; DO_KILL=0; DO_INTERRUPT=0; DO_PS=0
COLOR=""; COLOR_MAP=1; INTERACTIVE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -C|--cwd)     [[ -n "${2:-}" ]] || die "$1 needs a directory"; CWD="$2"; shift 2 ;;
    -t|--timeout) [[ -n "${2:-}" ]] || die "$1 needs seconds";      TIMEOUT="$2"; shift 2 ;;
    -s|--session) [[ -n "${2:-}" ]] || die "$1 needs an id";        SESSION="$2"; shift 2 ;;
    --send)       [[ -n "${2:-}" ]] || die "--send needs text";      SEND="$2"; HAS_SEND=1; shift 2 ;;
    -d|--detach)  DETACH=1; shift ;;
    -P|--no-prompt) SHOW_PROMPT=0; shift ;;
    --color)      COLOR=1; shift ;;
    --no-color)   COLOR=0; shift ;;
    --no-color-map) COLOR_MAP=0; shift ;;
    -i|--interactive) INTERACTIVE=1; shift ;;
    --kill)       DO_KILL=1; shift ;;
    --interrupt)  DO_INTERRUPT=1; shift ;;
    --ps)         DO_PS=1; shift ;;
    -V|--version) SHOW_VERSION=1; shift ;;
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
if ! TOKEN="$(jq -r '.token // empty' "$CONFIG_FILE" 2>/dev/null)"; then
  die "$CONFIG_FILE is not valid JSON — re-run: rcmd-token <your-security-token>"
fi
[[ -n "$TOKEN" ]] || die "config at $CONFIG_FILE has no token field"

# Explain a non-JSON reply (bridge down -> Cloudflare 502 page, tunnel 404, ...)
# instead of letting jq print "parse error".
bridge_down_msg() {
  local http="${1:-}" body="${2:-}" code="" first=""
  if [[ "$body" =~ ^error\ code:\ ([0-9]{3}) ]]; then code="${BASH_REMATCH[1]}"; fi
  [[ -z "$code" ]] && code="$http"
  first="$(printf '%s' "$body" | tr -d '\r' | head -n 3 | tr '\n' ' ' | cut -c1-200)"
  if [[ -z "$code" || "$code" == "000" ]]; then
    echo "rcmd: the laptop bridge is not responding (no reply from $BASE_URL)" >&2
  else
    echo "rcmd: the laptop bridge is not responding (Cloudflare HTTP ${code})" >&2
  fi
  [[ -n "$first" ]] && echo "  reply: $first" >&2
  echo "  hint: start it on the laptop with run-tunnel.bat; log in rcmd-bridge.log" >&2
}

auth_headers=(-H "Content-Type: application/json" -H "X-RCMD-TOKEN: $TOKEN")
[[ -n "$SESSION" ]] && auth_headers+=(-H "X-RCMD-SESSION: $SESSION")

# Colour: force in a terminal, off when piping, unless told otherwise.
if [[ -z "$COLOR" ]]; then
  if [[ -t 1 ]]; then COLOR=1; else COLOR=0; fi
fi

# --kill: stop the process running in the session (whole process tree) ------
if [[ $DO_KILL -eq 1 ]]; then
  payload="$(jq -n -c --arg session "$SESSION" '{session: $session}')"
  tmpf="$(mktemp 2>/dev/null || echo "/tmp/rcmd-kill.$$")"
  http="$(curl -s -o "$tmpf" -w '%{http_code}' -X POST "$BASE_URL/kill" "${auth_headers[@]}" \
    --data-binary "$payload" 2>/dev/null || true)"
  http="${http: -3}"; [[ -z "$http" ]] && http="000"
  if ! jq -e . "$tmpf" >/dev/null 2>&1; then
    bridge_down_msg "$http" "$(cat "$tmpf" 2>/dev/null)"
    rm -f "$tmpf"; exit 1
  fi
  if [[ "$(jq -r '.ok // false' "$tmpf")" == "true" ]]; then
    printf 'stopped: %s (session %s)\n' "$(jq -r '.killed | join(" ")' "$tmpf")" \
      "$(jq -r '.session // "default"' "$tmpf")" >&2
    rm -f "$tmpf"; exit 0
  fi
  msg="$(jq -r '.error // "unknown error"' "$tmpf")"
  rm -f "$tmpf"
  printf '%s\n' "$msg" >&2
  exit 1
fi

# --interrupt: soft stop — Ctrl+C into the console, cleanup can still run ----
if [[ $DO_INTERRUPT -eq 1 ]]; then
  payload="$(jq -n -c --arg session "$SESSION" '{session: $session}')"
  tmpf="$(mktemp 2>/dev/null || echo "/tmp/rcmd-intf.$$")"
  http="$(curl -s -o "$tmpf" -w '%{http_code}' -X POST "$BASE_URL/interrupt" "${auth_headers[@]}" \
    --data-binary "$payload" 2>/dev/null || true)"
  http="${http: -3}"; [[ -z "$http" ]] && http="000"
  if ! jq -e . "$tmpf" >/dev/null 2>&1; then
    bridge_down_msg "$http" "$(cat "$tmpf" 2>/dev/null)"
    rm -f "$tmpf"; exit 1
  fi
  if [[ "$(jq -r '.ok // false' "$tmpf")" == "true" ]]; then
    printf 'sent Ctrl+C to: %s (session %s)\n' "$(jq -r '.args | join(" ")' "$tmpf")" \
      "$(jq -r '.session // "default"' "$tmpf")" >&2
    rm -f "$tmpf"; exit 0
  fi
  jq -r '.error // "unknown error"' "$tmpf" >&2
  jq -r '.hint // empty' "$tmpf" | sed 's/^/  hint: /' >&2
  rm -f "$tmpf"; exit 1
fi

# --ps: what is running in the sessions -------------------------------------
if [[ $DO_PS -eq 1 ]]; then
  tmpf="$(mktemp 2>/dev/null || echo "/tmp/rcmd-psf.$$")"
  http="$(curl -s -o "$tmpf" -w '%{http_code}' "$BASE_URL/sessions" -H "X-RCMD-TOKEN: $TOKEN" 2>/dev/null || true)"
  http="${http: -3}"; [[ -z "$http" ]] && http="000"
  if ! jq -e '.ok == true' "$tmpf" >/dev/null 2>&1; then
    bridge_down_msg "$http" "$(cat "$tmpf" 2>/dev/null)"
    rm -f "$tmpf"; exit 1
  fi
  if [[ "$(jq -r '.sessions | length' "$tmpf")" == "0" ]]; then
    echo "nothing is running on the laptop"
  else
    jq -r '.sessions[] | "\(.session)\t\(if .pty then "console" else "piped" end)\t\(.args | join(" "))"' "$tmpf" |
      while IFS=$'\t' read -r s kind cmd; do printf '%-10s %-8s %s\n' "$s" "$kind" "$cmd"; done
  fi
  rm -f "$tmpf"; exit 0
fi

# Decode $1 to stdout/stderr without command substitution (which would strip newlines).
b64out() { printf '%s' "$1" | base64 -d 2>/dev/null || true; }
b64val() { printf '%s' "$1" | base64 -d 2>/dev/null || true; }

# --version: compare this client with the bridge on the laptop --------------
if [[ $SHOW_VERSION -eq 1 ]]; then
  echo "rcmd client $CLIENT_VERSION (protocol $CLIENT_PROTOCOL)"
  tmpf="$(mktemp 2>/dev/null || echo "/tmp/rcmd-info.$$")"
  http="$(curl -s -o "$tmpf" -w '%{http_code}' "$BASE_URL/info" -H "X-RCMD-TOKEN: $TOKEN" 2>/dev/null || true)"
  http="${http: -3}"
  [[ -z "$http" ]] && http="000"
  if jq -e '.ok == true' "$tmpf" >/dev/null 2>&1; then
    srv_ver="$(jq -r '.version // "?"' "$tmpf")"
    srv_proto="$(jq -r '.protocol // "?"' "$tmpf")"
    echo "rcmd server $srv_ver (protocol $srv_proto) on $(jq -r '.host // "?"' "$tmpf")"
    echo "  cwd: $(jq -r '.cwd // "?"' "$tmpf")"
    [[ "$srv_proto" == "$CLIENT_PROTOCOL" ]] || \
      echo "WARNING: client protocol $CLIENT_PROTOCOL != server protocol $srv_proto — update the older side" >&2
    rm -f "$tmpf"
    exit 0
  elif [[ "$http" == "401" ]]; then
    echo "rcmd server: token rejected (HTTP 401) — re-run: rcmd-token <token>" >&2
  else
    bridge_down_msg "$http" "$(cat "$tmpf" 2>/dev/null)"
  fi
  rm -f "$tmpf"
  exit 1
fi

# --send: write a line to the running process's stdin -----------------------
if [[ $HAS_SEND -eq 1 ]]; then
  payload="$(jq -n -c --arg data "$SEND" --arg session "$SESSION" \
    '{data: ($data + "\n")} + (if $session != "" then {session: $session} else {} end)')"
  tmpf="$(mktemp 2>/dev/null || echo "/tmp/rcmd-send.$$")"
  http="$(curl -s -o "$tmpf" -w '%{http_code}' -X POST "$BASE_URL/stdin" "${auth_headers[@]}" \
    --data-binary "$payload" 2>/dev/null || true)"
  http="${http: -3}"; [[ -z "$http" ]] && http="000"
  if ! jq -e . "$tmpf" >/dev/null 2>&1; then
    bridge_down_msg "$http" "$(cat "$tmpf" 2>/dev/null)"
    rm -f "$tmpf"
    exit 1
  fi
  if [[ "$(jq -r '.ok // false' "$tmpf")" == "true" ]]; then
    rm -f "$tmpf"; exit 0
  fi
  msg="$(jq -r '.error // "unknown error"' "$tmpf")"
  rm -f "$tmpf"
  printf '%s\n' "$msg" >&2
  [[ "$msg" == *"invalid security token"* ]] && echo "Hint: re-run rcmd-token <token>" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Interactive mode: a real console (ConPTY) on the laptop, raw terminal on
# Termux. Output streams in the foreground; keystrokes go out over a keep-alive
# TLS connection (one request per key batch) so typing feels immediate.
# ---------------------------------------------------------------------------
_rcmd_restore() { [[ -n "${RCMD_SAVED_TTY:-}" ]] && stty "$RCMD_SAVED_TTY" 2>/dev/null || true; }

run_interactive() {
  [[ -t 0 && -t 1 ]] || die "--interactive needs a terminal (run it directly in Termux, not piped)"
  command -v stty >/dev/null 2>&1 || die "stty not found. Install: pkg install coreutils"
  (( $# )) || set -- powershell.exe -NoLogo

  local rows=30 cols=120
  read -r rows cols < <(stty size 2>/dev/null) || true
  [[ "${rows:-}" =~ ^[0-9]+$ && "${cols:-}" =~ ^[0-9]+$ ]] || { rows=30; cols=120; }

  local args_json payload
  args_json="$(printf '%s\0' "$@" | tr '\0' '\n' | jq -R -s -c 'split("\n") | map(select(length > 0))')"
  payload="$(jq -n -c --argjson args "$args_json" --argjson cols "$cols" --argjson rows "$rows" \
    --argjson v "$CLIENT_PROTOCOL" --argjson detach "$DETACH" --arg cwd "$CWD" \
    --argjson colormap "$COLOR_MAP" \
    '{args:$args, pty:true, cols:$cols, rows:$rows, v:$v, detach:($detach == 1), colorMap:($colormap == 1)}
     + (if $cwd != "" then {cwd: $cwd} else {} end)')"

  # Global (not local): the EXIT trap below can fire after this function returns.
  RCMD_SAVED_TTY="$(stty -g)"
  trap _rcmd_restore EXIT

  local run_session="${SESSION:-default}"
  local mark="/tmp/rcmd-closed.$$"

  stty raw -echo

  # ---- input pump (background) ------------------------------------------
  # A background subshell would normally get /dev/null as stdin; keep the
  # terminal on fd 9 and hand that to the reader (bash's async rule applies
  # "before any explicit redirection", so this survives).
  exec 9<&0
  (
    trap '' PIPE INT TERM
    tls_host="${BASE_URL#https://}"; tls_host="${tls_host%%/*}"
    in_pid=""; in_fd=""; use_tls=0
    [[ "$BASE_URL" == https://* ]] && command -v openssl >/dev/null 2>&1 && use_tls=1

    open_channel() {
      (( in_pid )) && kill -0 "$in_pid" 2>/dev/null && return 0
      (( use_tls )) || return 0
      coproc RCMDIN { openssl s_client -quiet -connect "$tls_host:443" -servername "$tls_host" 2>/dev/null | cat >/dev/null; }
      in_pid=$RCMDIN_PID
      in_fd=${RCMDIN[1]:-}
      sleep 0.25
    }

    # Write one HTTP request straight to the keep-alive connection. Built with
    # printf -v (not $(...)) so the trailing CRLF of the header is not stripped.
    send_tls() {
      local body="$1" n="$2"
      printf -v hdr 'POST /input HTTP/1.1\r\nHost: %s\r\nX-RCMD-TOKEN: %s\r\nX-RCMD-SESSION: %s\r\nContent-Type: application/octet-stream\r\nContent-Length: %s\r\nConnection: keep-alive\r\n\r\n' \
        "$tls_host" "$TOKEN" "$run_session" "$n"
      printf '%s' "$hdr" >&"$in_fd" 2>/dev/null || return 1
      printf '%s' "$body" >&"$in_fd" 2>/dev/null || return 1
      return 0
    }

    send_chunk() {
      local body="$1" n
      n="$(LC_ALL=C; printf '%s' "$body" | wc -c | tr -d ' ')"
      if (( use_tls )) && open_channel && [[ -n "$in_fd" ]]; then
        send_tls "$body" "$n" && return 0
        in_pid=""; in_fd=""                     # connection died -> reconnect and retry
        open_channel
        send_tls "$body" "$n" && return 0
      fi
      # fallback: one small request per keystroke batch
      printf '%s' "$body" | curl -s -o /dev/null -m 10 -X POST "$BASE_URL/input" \
        "${auth_headers[@]}" --data-binary @- 2>/dev/null
    }

    resize_frame() {
      local r c sz
      sz="$(stty size 2>/dev/null)" || return 0
      r="${sz%% *}"; c="${sz##* }"
      [[ "$r" =~ ^[0-9]+$ && "$c" =~ ^[0-9]+$ ]] || return 0
      send_chunk "$(printf '\033]9;rcmd-resize;%s;%s\007' "$c" "$r")"
    }
    trap resize_frame WINCH

    # -d '' (NUL delimiter) so that LF is read as a byte instead of ending the
    # read: pasted multi-line text then reaches the console intact.
    while IFS= read -rsn1 -d '' ch; do
      chunk="$ch"
      while IFS= read -rsn1 -d '' -t 0.01 ch2; do chunk+="$ch2"; done
      if [[ "$chunk" == *$'\x1d'* ]]; then        # Ctrl+] : leave and close the console
        # (the terminal may batch it with escape-sequence replies)
        : > "$mark"
        curl -s -o /dev/null -m 5 -X POST "$BASE_URL/kill" "${auth_headers[@]}" \
          --data-binary "$(jq -n -c --arg s "$run_session" '{session:$s}')" 2>/dev/null
        exit 0
      fi
      # Enter is CR in a console; turn pasted LF / CRLF into CR so multi-line
      # pastes execute instead of sitting on the line.
      chunk="${chunk//$'\r\n'/$'\r'}"
      chunk="${chunk//$'\n'/$'\r'}"
      send_chunk "$chunk"
    done
  ) <&9 &
  local in_reader=$!
  exec 9<&-

  # ---- output stream (foreground) ---------------------------------------
  curl -s -N -X POST "$BASE_URL/run" "${auth_headers[@]}" --no-buffer --data-binary "$payload" 2>/dev/null |
    jq -R -r --unbuffered '
      . as $line | ($line | try fromjson catch null) as $o
      | if $o == null then ["raw", ($line | @base64), ""]
        elif $o.type != null then [$o.type, (($o.data // $o.error // $o.cwd // "") | @base64), (($o.code // 0) | tostring)]
        elif $o.ok == false then ["error", (($o.error // "unknown error") | @base64), "1"]
        else ["legacy-out", (($o.stdout // "") | @base64), ""],
             ["legacy-err", (($o.stderr // "") | @base64), (($o.code // 0) | tostring)]
        end | @tsv' 2>/dev/null |
    while IFS=$'\t' read -r etype edata ecode; do
      case "$etype" in
        stdout|stderr|legacy-out|legacy-err) printf '%s' "$edata" | base64 -d ;;
        error)  printf '\nrcmd: %s\n' "$(printf '%s' "$edata" | base64 -d 2>/dev/null)" ;;
        end)    break ;;
      esac
    done

  kill "$in_reader" 2>/dev/null || true
  wait "$in_reader" 2>/dev/null || true
  _rcmd_restore
  if [[ -f "$mark" ]]; then rm -f "$mark"; echo "rcmd: console closed" >&2
  else echo "rcmd: console ended" >&2; fi
  return 0
}

if [[ $INTERACTIVE -eq 1 ]]; then
  run_interactive "$@"
  exit $?
fi

[[ $# -gt 0 ]] || { usage; exit 1; }

# Request -------------------------------------------------------------------
args_json="$(printf '%s\0' "$@" | tr '\0' '\n' | jq -R -s -c 'split("\n") | map(select(length > 0))')"

payload="$(jq -n -c \
  --argjson args "$args_json" \
  --arg cwd "$CWD" \
  --arg timeout "$TIMEOUT" \
  --argjson detach "$DETACH" \
  --argjson v "$CLIENT_PROTOCOL" \
  --argjson color "$COLOR" \
  --argjson colormap "$COLOR_MAP" \
  '{args: $args, detach: ($detach == 1), v: $v, color: ($color == 1), colorMap: ($colormap == 1)}
   + (if $cwd != "" then {cwd: $cwd} else {} end)
   + (if $timeout != "" then {timeout: ($timeout | tonumber)} else {} end)')"

statusfile="$(mktemp 2>/dev/null || echo "/tmp/rcmd-status.$$")"
fifo="$(mktemp -u 2>/dev/null || echo "/tmp/rcmd-fifo.$$")"
reader_pid=""; stdin_fwd=""; interrupt_sent=0

_rcmd_cleanup() {
  [[ -n "${stdin_fwd:-}" ]] && kill "$stdin_fwd" 2>/dev/null
  [[ -n "${reader_pid:-}" ]] && kill "$reader_pid" 2>/dev/null
  rm -f "$statusfile" "$fifo"
}
trap _rcmd_cleanup EXIT

# Forward lines typed after a Ctrl+C to the remote process's stdin, so a
# cleanup prompt ("are you sure? y/N", "press Enter to continue") can be answered.
forward_stdin() {
  local line
  while IFS= read -r line; do
    printf '%s\n' "$line" | jq -Rs -c '{data: .}' |
      curl -s -o /dev/null -m 10 -X POST "$BASE_URL/stdin" "${auth_headers[@]}" \
        --data-binary @- 2>/dev/null
  done
}

# Ctrl+C does what it does in a terminal: it sends Ctrl+C to the process and
# keeps watching, so the script can run its cleanup (which may still ask for
# input). A second Ctrl+C stops it outright.
on_int() {
  if [[ $interrupt_sent -eq 0 ]]; then
    interrupt_sent=1
    local tmpi ok
    tmpi="$(mktemp 2>/dev/null || echo "/tmp/rcmd-int.$$")"
    curl -s -o "$tmpi" -m 10 -X POST "$BASE_URL/interrupt" "${auth_headers[@]}" \
      --data-binary "$(jq -n -c --arg s "$SESSION" '{session: $s}')" 2>/dev/null
    ok="$(jq -r '.ok // false' "$tmpi" 2>/dev/null)"
    echo >&2
    if [[ "$ok" == "true" ]]; then
      echo "rcmd: Ctrl+C sent — the process is still running so its cleanup can finish." >&2
    else
      printf 'rcmd: %s\n' "$(jq -r '.error // "could not reach the bridge"' "$tmpi" 2>/dev/null)" >&2
      echo "rcmd: the process is still running." >&2
    fi
    rm -f "$tmpi"
    echo "rcmd: type a line + Enter to answer its stdin prompt; Ctrl+C again stops it now." >&2
    if [[ -t 0 && -z "$stdin_fwd" ]]; then
      # background jobs get /dev/null as stdin: hand over the terminal on fd 9
      exec 9<&0
      forward_stdin <&9 &
      stdin_fwd=$!
      exec 9<&-
    fi
    return 0
  fi
  curl -s -m 5 -X POST "$BASE_URL/kill" "${auth_headers[@]}" \
    --data-binary "$(jq -n -c --arg s "$SESSION" '{session: $s}')" >/dev/null 2>&1
  printf '\nrcmd: stopped the process on the laptop\n' >&2
  exit 130
}
# TERM (e.g. `timeout`, closing the terminal): stop watching but leave the
# process alone, so cleanup can still finish.
on_term() {
  printf '\nrcmd: left the process running on the laptop (stop it with: rcmd --kill)\n' >&2
  exit 130
}
trap on_int INT
trap on_term TERM

# Stream: one jq process turns NDJSON events into TSV  type <TAB> base64(data) <TAB> code
code=0
ended=0
printed=0
legacy_warn=0

handle_event() {
  local etype="$1" edata="$2" ecode="$3" err_text raw_text cwd_now
  case "$etype" in
    start)
      if [[ $SHOW_PROMPT -eq 1 ]]; then
        cwd_now="$(b64val "$edata")"
        [[ -n "$cwd_now" ]] && printf '%s> ' "$cwd_now" >&2
      fi
      ;;
    stdout) b64out "$edata"; printed=1 ;;
    stderr) b64out "$edata" >&2; printed=1 ;;
    error)
      err_text="$(b64val "$edata")"
      printf '%s\n' "$err_text" >&2
      if [[ "$err_text" == *"invalid security token"* ]]; then
        echo "Hint: re-run rcmd-token <token>" >&2
      fi
      code=1; ended=1; printed=1 ;;
    end)    code="${ecode:-0}"; ended=1 ;;
    ping)   : ;;
    legacy-out) b64out "$edata"; printed=1 ;;
    legacy-err) b64out "$edata" >&2; printed=1; code="${ecode:-0}"; ended=1
                legacy_warn=1 ;;
    raw)
      # Non-JSON reply: bridge down / Cloudflare error / tunnel 404.
      raw_text="$(b64val "$edata")"
      case "$raw_text" in
        "error code:"*|*"<html"*|*"<!DOCTYPE"*|*"Bad Gateway"*|*"Gateway"*)
          bridge_down_msg "" "$raw_text" ;;
        *)
          printf 'rcmd: unexpected non-JSON reply from the bridge: %s\n' \
            "$(printf '%s' "$raw_text" | cut -c1-200)" >&2
          echo "  hint: check the bridge on the laptop (run-tunnel.bat, rcmd.log)" >&2 ;;
      esac
      code=1; ended=1; printed=1 ;;
    '?')    : ;;
  esac
}

stream_tsv() {
  curl -s -N -X POST "$BASE_URL/run" "${auth_headers[@]}" \
       --no-buffer --data-binary "$payload" 2>/dev/null |
  jq -R -r --unbuffered '
    . as $line
    | ($line | try fromjson catch null) as $o
    | if $o == null then
        # not JSON at all: Cloudflare/origin error page, tunnel 404, ...
        [ "raw", ($line | @base64), "" ]
      elif $o.type != null then
        [ $o.type, (($o.data // $o.error // $o.cwd // "") | @base64), (($o.code // 0) | tostring) ]
      elif $o.ok == false then
        # JSON error reply (401 invalid token, 404, 409 no running process, ...)
        [ "error", (($o.error // "unknown error") | @base64), "1" ]
      else
        # legacy server (buffered single JSON reply, no streaming)
        [ "legacy-out", (($o.stdout // "") | @base64), "" ],
        [ "legacy-err", (($o.stderr // "") | @base64), (($o.code // 0) | tostring) ]
      end
    | @tsv' 2>/dev/null
}

# Read the event stream through a fifo so an interrupted `read` does not end
# the loop (a `< <(...)` redirect would lose the rest of the stream on Ctrl-C).
if mkfifo "$fifo" 2>/dev/null; then
  # trap '' INT: curl/jq are in our process group, so Ctrl-C would kill the
  # stream we want to keep reading while the remote cleanup runs.
  ( trap '' INT; stream_tsv; printf '%s' "${PIPESTATUS[0]}" > "$statusfile" ) > "$fifo" &
  reader_pid=$!
  exec 3< "$fifo"
  while :; do
    if IFS=$'\t' read -r -u 3 etype edata ecode; then
      handle_event "$etype" "$edata" "$ecode"
      [[ $ended -eq 1 ]] && break
    else
      kill -0 "$reader_pid" 2>/dev/null || break
      sleep 0.05
    fi
  done
  exec 3<&-
else
  while IFS=$'\t' read -r etype edata ecode; do
    handle_event "$etype" "$edata" "$ecode"
    [[ $ended -eq 1 ]] && break
  done < <( trap '' INT; stream_tsv; printf '%s' "${PIPESTATUS[0]}" > "$statusfile" )
fi

curl_status="$(cat "$statusfile" 2>/dev/null || echo 1)"

# Client newer than the bridge: the server answered with plain JSON so this
# command worked, but streaming is off until the laptop side is restarted.
if [[ $legacy_warn -eq 1 ]]; then
  echo "rcmd: warning: the laptop bridge is older than this client — restart server.js on the laptop (rcmd --version to check)" >&2
fi

if [[ $ended -eq 0 ]]; then
  if [[ "$curl_status" != "0" ]]; then
    if [[ $SHOW_PROMPT -eq 1 ]]; then printf '\n' >&2; fi
    bridge_down_msg "" ""
    exit 1
  fi
  if [[ $SHOW_PROMPT -eq 1 ]]; then printf '\n' >&2; fi
  die "no reply from the bridge — run 'rcmd --version' to compare client and server"
fi

# A prompt with no output would leave the cursor mid-line; close the line.
if [[ $SHOW_PROMPT -eq 1 && $printed -eq 0 ]]; then
  printf '\n' >&2
fi

exit "$code"