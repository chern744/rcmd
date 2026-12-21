# rcmd

Run commands on your laptop from Termux over a Cloudflare tunnel.

```
Termux:  rcmd npm -v   ->  https://rcmd.proksycloud.stream  ->  laptop runs `npm -v`
```

## Install (Termux)

```bash
pkg update
pkg install git curl jq coreutils
git clone https://github.com/chern744/rcmd ~/rcmd
cd ~/rcmd
bash install.sh
```

`install.sh` symlinks `rcmd` and `rcmd-token` in `$PREFIX/bin` to the clone,
so **`git pull` updates the installed command automatically**.

### Updating

```bash
cd ~/rcmd && git pull          # symlinked install: nothing else to do
rcmd --version                 # shows client + server version/protocol
```

If you installed an older copy before the symlink change, run `bash install.sh`
once more to switch over.

## One-time setup: security token

On the laptop, open `secret.json` in the `rcmd` folder and copy the `token`
value, then in Termux:

```bash
rcmd-token <your-security-token>
```

Stored at `~/.config/rcmd/config.json` (mode 600). Run `rcmd-token` again to
change it.

## Usage

```
rcmd [options] <command> [args...]
```

| Option | Meaning |
|---|---|
| `-C, --cwd <dir>` | change the laptop working directory first (persists) |
| `-t, --timeout <sec>` | after N seconds send Ctrl+C and keep waiting (default: **no timeout at all**) |
| `-s, --session <id>` | separate cwd/env state (default `default`; a busy session auto-spills to `<id>-2`, …) |
| `-i, --interactive` | open an interactive console (PowerShell) in a real pseudo-terminal |
| `-d, --detach` | on disconnect, don't even send Ctrl+C — leave the process untouched |
| `-P, --no-prompt` | don't print the working-directory prompt line |
| `--color` / `--no-color` | force ANSI colour on/off (default: on in a terminal) |
| `--no-color-map` | keep Termux's own palette instead of the Windows (Campbell) colours |
| `--send <text>` | write a line to the stdin of the process running in the session |
| `--interrupt` | send Ctrl+C to the process in the session (soft: cleanup can run) |
| `--kill` | stop the process running in the session now (whole process tree) |
| `--ps` | list what is running in the sessions |
| `-V, --version` | client + server version and protocol |
| `-h, --help` | usage |

Set `RCMD_URL=https://other.host` to point at a different bridge.

### Working directory is shown on every call

Each call prints the laptop directory it ran in, as a prompt, on **stderr**
(so stdout stays clean for piping):

```console
$ rcmd node -v
D:\airl\rcmd> v26.12.1

$ rcmd cd D:/projects/myapp
D:\airl\rcmd> D:\projects\myapp

$ rcmd pwd
D:\projects\myapp> D:\projects\myapp
```

`-P` hides the prompt when you want raw output.

### Output streams live

Responses are streamed (NDJSON), so long-running processes report as they go
instead of hanging until they exit:

```bash
rcmd -t 0 npm run dev        # streams until you press Ctrl-C
```

* `-t 0` removes the 120 s default timeout.
* A `{"type":"ping"}` event is sent every 15 s to keep the tunnel connection
  alive during quiet periods.

### Interactive console (PowerShell)

`rcmd -i` gives you a real terminal on the laptop — PowerShell inside a Windows
pseudo-console (ConPTY). Your keystrokes go to it, so everything that needs a
TTY works:

```bash
rcmd -i                     # PowerShell, starting in the session's directory
rcmd -i cmd                 # or any other program: cmd, bash, node, python, ...
rcmd -i -s dev              # its own session (separate cwd/env)
```

| Key | Effect |
|---|---|
| `Ctrl+C` | cancels the running command; PowerShell prompt returns — the session stays alive |
| `Ctrl+]` | closes the console and leaves (stops it on the laptop) |
| `exit` | same as `Ctrl+]` |
| arrows, Tab, F7, PgUp, resize | all work normally |

Colours come through as ANSI (PowerShell's own red/yellow/cyan, PSReadLine
syntax highlighting, `ls` colours), and the console follows the size of your
Termux window — resize the phone and the remote console is resized too.

How it works and what it needs:

* Laptop: `python` with **pywinpty** (`python -m pip install pywinpty`) — it
  already runs here. The bridge spawns `pty_host.py`, which owns the ConPTY.
* Termux: `openssl` (from `pkg install openssl-tool`) is used to keep one TLS
  connection for keystrokes, so a key batch costs one round trip instead of a
  fresh handshake. Without it, the client falls back to a small request per
  key batch — still works, just slower.
* Output streams as before (NDJSON over the tunnel), so it works through
  Cloudflare without WebSockets.

The other features keep working in the same session: `rcmd --send "text"`
writes to the console's stdin, `rcmd --kill` stops it from another tab, and
`rcmd -s <id>` sessions are independent.

### No timeout, and stopping without breaking cleanup

**There is no timeout by default.** A command runs until it finishes, however
long that takes (a 10-minute build simply takes 10 minutes). `-t N` adds a
*soft* timeout: after N seconds Ctrl+C is sent and the bridge **keeps
waiting** — nothing is killed.

Stopping is designed so a script can still run its cleanup — and ask you
questions while doing it:

| What you do | What happens |
|---|---|
| `Ctrl+C` in `rcmd some-script` | a real **SIGINT** reaches the script, so its cleanup handler runs; rcmd **keeps streaming**. Type a line + Enter and it goes to the script's stdin, so you can answer `Remove artifacts? [y/N]`. The command ends with the script's own exit code. |
| `Ctrl+C` a second time | force stop: the whole process tree is killed (`--kill` does the same from another tab) |
| connection drops / you close Termux | the process is **left running** (never killed) — use `rcmd --ps` to see it, `rcmd --kill` to stop it |
| `rcmd --interrupt` (other tab) | soft Ctrl+C, like pressing Ctrl+C there |
| `rcmd --kill` | hard stop, whole tree (`cmd.exe` → `npm.cmd` → `node`) |
| `-t 3` timeout reached | Ctrl+C is sent, then it keeps waiting for the process to finish |

That works for **both** modes:

* `rcmd <cmd>` — output stays a *pipe* (batch semantics: no pagers, no
  wrapping, no progress-bar TTY changes), but the child is started inside
  `console_host.py`, which gives it a **hidden console**. That console is what
  lets the bridge deliver Ctrl+C (`CTRL_C_EVENT` → Node/Python SIGINT) to an
  ordinary command. `process.stdout.isTTY` is still false.
* `rcmd -i` — a real pseudo-console (ConPTY), where Ctrl+C, prompts,
  arrows and full-screen programs work like a local terminal.

```bash
rcmd npm run build              # runs until done — no 120 s cut-off
rcmd -t 600 npm run build       # optional: Ctrl+C at 10 min, waits for cleanup
rcmd -i                         # console: full TTY semantics
rcmd --ps                       # what is running right now
rcmd --kill                     # stop it (whole tree)
```

A script with no SIGINT handler simply exits on Ctrl+C, as it would locally
(Node exits with 130); a script that *does* handle it can prompt and wait for
your answer.

rcmd adds no chatter of its own around this: pressing Ctrl+C shows only what
the script itself prints (its cleanup prompt, for example) and exits with the
script's code. An `rcmd:` line appears only if Ctrl+C genuinely could not be
delivered. `rcmd -i` sessions close silently too.

### Colour (ANSI) in Termux — Windows console palette

The remote program's stdout is a pipe, so tools normally disable colour.
The bridge turns it back on, and Termux renders the escape codes directly:

```bash
rcmd npm run build         # coloured, like in a local terminal
rcmd git status            # coloured
rcmd --no-color npm run build   # plain (also automatic when piping)
```

ANSI only carries palette *indices* (e.g. "red" = 31), so a terminal renders
them with its own colours. To make Termux look like the Windows console, the
bridge rewrites those codes into the Windows 10/11 console (**Campbell**)
palette as truecolour RGB — so `git status` red here is `#C50F1F`, not Termux's
default red:

| ANSI | Windows console | ANSI | Windows console |
|---|---|---|---|
| black | `#0C0C0C` | bright black | `#767676` |
| red | `#C50F1F` | bright red | `#E74856` |
| green | `#13A10E` | bright green | `#16C60C` |
| yellow | `#C19C00` | bright yellow | `#F9F1A5` |
| blue | `#0037DA` | bright blue | `#3B78FF` |
| magenta | `#881798` | bright magenta | `#B4009E` |
| cyan | `#3A96DD` | bright cyan | `#61D6D6` |
| white | `#CCCCCC` | bright white | `#F2F2F2` |

* Foreground (`30–37`, `90–97`), background (`40–47`, `100–107`) and the low
  256-colour indices (`38;5;0–15`, `48;5;0–15`) are mapped. Higher
  256-colour / truecolour values are passed through unchanged.
* Bold, underline, cursor movement, resize and window-title sequences are left
  alone — only colour parameters are rewritten.
* `--no-color-map` keeps the terminal's own palette (raw ANSI, e.g. if you
  prefer Termux's theme); `RCMD_COLOR_MAP` isn't needed — it's a per-command flag.
* "Default" foreground/background (`39`/`49`, reset) still means *your*
  terminal default, so the Termux background stays as you configured it.
* When colour is off (`--no-color`, or piped output) the escape sequences are
  **stripped**, so redirected files never contain ANSI junk.
* An escape sequence split across two output chunks is handled (the bridge
  holds the incomplete tail until the rest arrives).

Variables set for the remote process when colour is on:

| Variable | Covers |
|---|---|
| `TERM=xterm-256color`, `COLORTERM=truecolor` | 256-colour and truecolour capability |
| `FORCE_COLOR=1`, `CLICOLOR_FORCE=1`, `CLICOLOR=1` | chalk/ora/jest/mocha and most node + python tools |
| `NPM_CONFIG_COLOR=always` | npm / npx (npm uses its own `color` config) |
| `PY_COLORS=1` | pytest, rich |
| `GIT_CONFIG_*` (`color.ui=always`) | git, without changing your config |

Colour is on by default when stdout is a terminal and off when you pipe or
redirect (`rcmd dir /b > out.txt`), so escape codes never end up in files.
`--color` / `--no-color` override that, and `NO_COLOR=1` in the session
(`rcmd export NO_COLOR=1`) always wins.

Native Windows console colouring (the `cmd` builtin `dir`, `type`, …) uses the
console API rather than ANSI escape codes, so those stay plain.

### Driving a running process

Start something that reads stdin in one session, then talk to it from another
Termux tab:

```bash
# tab 1
rcmd -s dev -t 0 npm run dev

# tab 2
rcmd -s dev --send "rs"        # write a line to its stdin
rcmd --send "..."              # default session
```

### Working directory

`cd` is a builtin on the laptop and **persists between commands**:

```bash
rcmd cd D:/projects/myapp
rcmd pwd            # D:\projects\myapp
rcmd npm run build  # runs inside D:\projects\myapp
rcmd cd ..          # parent dir
rcmd cd             # home
rcmd cd ~/notes     # ~ expands to home
```

`rcmd -C D:/projects/myapp npm -v` does the same in one shot.

### Commands that just work

```bash
rcmd node -v          # executables on PATH (.exe)
rcmd npm -v           # .cmd / .bat shims (npm, npx, tsc, yarn, ...)
rcmd npm run build    # npm scripts, exit code comes back
rcmd python -c "print('hi')"
rcmd git status
rcmd where npm        # cmd builtins: dir, type, echo, mkdir, del, copy,
rcmd dir /b           #   move, ren, where, find, findstr, tree, attrib, ...
rcmd type notes.txt
```

### Environment

```bash
rcmd export NODE_ENV=production   # persists for the session
rcmd export                       # list session vars
rcmd unset NODE_ENV
```

### Shell lines

Pass the whole line as one argument to use cmd syntax (`&&`, pipes,
redirection). Chained commands run in order and stop on the first failure:

```bash
rcmd "dir /b"
rcmd "echo hello > out.txt"
rcmd "mkdir sub && dir /b sub"
rcmd "dir /b | findstr .txt"
```

## Limits

* No timeout by default; `-t N` is a soft timeout (Ctrl+C at N seconds, then it
  keeps waiting). Nothing is killed automatically.
* Processes are never killed when a connection drops — they stay listed in
  `rcmd --ps` until they finish or you `--kill` them.
* ~4 MB of output per stream, after which the process is stopped.
* `cmd` / `powershell` are rejected as the first word by design — call the
  program directly (`rcmd npm -v`, `rcmd dir`).
* Commands run without a shell, so shell syntax only works in the
  single-quoted form shown above.
* One running process per session at a time. If you start another command while
  the session is still busy, it **spills over into a sibling session**
  automatically (`default-2`, `default-3`, …), starting as a copy of the busy
  session's cwd and env — the running process is left untouched. A free
  sibling is reused, so `cd`/`export` there stick; `rcmd --ps` shows them, and
  `rcmd -s default-2 --kill` stops one.

## Protocol (for scripting)

`POST /run` returns `application/x-ndjson`, one JSON object per line:

```json
{"type":"start","cwd":"D:\\airl\\rcmd","session":"default","args":["npm","-v"]}
{"type":"stdout","data":"12.2.1\r\n"}
{"type":"stderr","data":""}
{"type":"end","code":0,"cwd":"D:\\airl\\rcmd","ms":412,"truncated":false}
```

`POST /stdin` with `{"data":"text\n"}` writes to the running process,
`POST /kill` stops it (tree kill), and `GET /info` returns the session's cwd,
version/protocol and what is running.

`POST /run` accepts `"color": true|false` (or omit for auto) alongside `args`,
`cwd`, `timeout`, `detach`, `session` and `v`.

For an interactive console, `POST /run` also takes `"pty": true` plus `cols`
and `rows`; the output stream then carries the console's raw VT output, and
keystrokes are sent to `POST /input` with the raw bytes as the request body
(`Content-Type: application/octet-stream`). `{"type":"stdout"}` chunks may be
printed as-is — they are already terminal output.

A resize is passed the same way as a control frame in the input stream:
`ESC ] 9 ; rcmd-resize ; <cols> ; <rows> BEL`.

### Client/server compatibility

The client sends `"v": 2` with every run request.

* **Old client + new server** — the server notices the missing version and
  answers with the pre-streaming single JSON object, so a stale install keeps
  working (buffered, no streaming) instead of printing `unknown error`.
* **New client + old server** — the client recognises the plain JSON reply,
  prints the output, and warns that the bridge needs restarting.

Run `rcmd --version` to compare the two sides; a mismatch prints a warning.

## Troubleshooting

| What you see | Meaning | Fix |
|---|---|---|
| `the laptop bridge is not responding (Cloudflare HTTP 502)` with `reply: error code: 502` | Cloudflare is up but nothing is listening on the laptop | run `run-tunnel.bat` (or `start-bridge.bat`) on the laptop; log: `rcmd-bridge.log` |
| `the laptop bridge is not responding (no reply from …)` | the tunnel/host cannot be reached at all | check internet, `cloudflared`, and `tunnel-token.txt` |
| `invalid security token` + `Hint: re-run rcmd-token <token>` | token mismatch | copy the token from `secret.json` on the laptop, run `rcmd-token <token>` |
| `config … is not valid JSON` | `~/.config/rcmd/config.json` corrupted | `rcmd-token <token>` again |
| `jq: parse error: Invalid numeric literal at line 1, column 6` | **stale client**: an old `rcmd` trying to parse a non-JSON reply | `cd ~/rcmd && git pull && bash install.sh` |
| `Ctrl+C could not be delivered to this process` | the child was started without the console host (non-Windows, or the host failed to start) | it keeps running; answer its prompts by typing, or use `--kill` |
| `unknown error` repeated | stale pre-streaming client | same as above |
| `warning: the laptop bridge is older than this client` | client newer than the bridge | restart the bridge on the laptop |

`rcmd --version` compares both sides and exits non-zero when the bridge is
unreachable or the token is rejected.

## Laptop side (for reference)

| File | Role |
|---|---|
| `server.js` | the bridge — streams NDJSON, runs commands, `127.0.0.1:8689` |
| `pty_host.py` | ConPTY helper for `rcmd -i` (needs `pywinpty`) |
| `console_host.py` | gives piped commands a hidden console so SIGINT/Ctrl+C reaches them |
| `supervisor.js` | restarts the bridge if it exits (backs off 1→10 s) |
| `start-bridge.bat` | starts the supervised bridge detached, logs to `rcmd-bridge.log` |
| `run-tunnel.bat` | `start-bridge.bat` + `cloudflared tunnel run` |
| `stop-bridge.bat` | stops whatever listens on 8689 and the supervisor |
| `secret.json` | the security token (**never** commit) |
| `tunnel-token.txt` | Cloudflare tunnel token (**never** commit) |

## Security notes

* The tunnel is public (`https://rcmd.proksycloud.stream`), but every request
  must carry `X-RCMD-TOKEN`; the server compares it in constant time and
  rejects anything else with 401.
* No credentials live in this repo. The token is generated on the laptop and
  stored only there (`secret.json`) and in Termux (`~/.config/rcmd/config.json`).
* Keep the token private: it is equivalent to remote command access to the
  laptop.
