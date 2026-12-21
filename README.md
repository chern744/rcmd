# rcmd

Run commands on your laptop from Termux over a Cloudflare tunnel.

```
Termux:  rcmd npm -v   ->  https://rcmd.proksycloud.stream  ->  laptop runs `npm -v`
```

## Install (Termux)

```bash
pkg update
pkg install git curl jq
git clone https://github.com/chern744/rcmd ~/rcmd
cd ~/rcmd
bash install.sh
```

`install.sh` puts `rcmd` (and a `rcmd-token` symlink) into `$PREFIX/bin`.

## One-time setup: security token

The laptop side requires a security token on every request. On the laptop,
open `secret.json` in the `rcmd` folder and copy the `token` value, then in
Termux:

```bash
rcmd-token <your-security-token>
```

The token is stored at `~/.config/rcmd/config.json` (mode 600). To change it
later, run `rcmd-token` again.

## Usage

```bash
rcmd [options] <command> [args...]
```

| Option | Meaning |
|---|---|
| `-C, --cwd <dir>` | change the laptop working directory first (persists) |
| `-t, --timeout <sec>` | per-command timeout, default 120, max 600 |
| `-s, --session <id>` | separate cwd/env state (default `default`) |
| `-h, --help` | usage |

### Working directory

`cd` is a builtin on the laptop and **persists between commands**:

```bash
rcmd cd D:/projects/myapp
rcmd pwd            # D:\projects\myapp
rcmd npm run build  # runs inside D:\projects\myapp
rcmd cd ..          # parent dir
rcmd cd             # back to home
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

* 120 s timeout per command by default (`-t` to change, max 600 s); the
  process is killed and you get a `[rcmd] killed` note on stderr.
* Output capped at about 1 MB per stream.
* `cmd` / `powershell` are rejected as the first word by design — call the
  program directly (`rcmd npm -v`, `rcmd dir`) instead of wrapping it.
* Commands run without a shell, so shell syntax only works in the
  single-quoted form shown above.

## Security notes

* The tunnel is public (`https://rcmd.proksycloud.stream`), but every request
  must carry `X-RCMD-TOKEN`; the server compares it in constant time and
  rejects anything else with 401.
* No credentials live in this repo. The token is generated on the laptop and
  stored only there (`secret.json`) and in Termux (`~/.config/rcmd/config.json`).
* Keep the token private: it is equivalent to remote command access to the
  laptop.
