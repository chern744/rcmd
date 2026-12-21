# rcmd

Run commands on your laptop from Termux over a Cloudflare tunnel.

```
Termux:  rcmd node -v        ->  https://rcmd.proksycloud.stream  ->  laptop runs `node -v`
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
rcmd node -v
rcmd git --version
rcmd python --version
rcmd node -e "console.log('hello')"
```

* The command runs directly on the laptop (no shell), and Termux receives the
  stdout/stderr and the exit code.
* `rcmd something` exits with the laptop command's exit code.
* No security token / wrong token -> `invalid security token` (HTTP 401).

## Limits

* 120 s timeout per command (the process is killed after that).
* Output capped at about 1 MB per stream; `truncated: true` in the response
  when hit.
* Shell wrappers (`cmd`, `powershell`, `wscript`, `mshta`, `reg`, ...) are
  rejected by the server — pass the program and its arguments directly.

## Security notes

* The tunnel is public (`https://rcmd.proksycloud.stream`), but every request
  must carry `X-RCMD-TOKEN`; the server compares it in constant time and
  rejects anything else with 401.
* No credentials live in this repo. The token is generated on the laptop and
  stored only there (`secret.json`) and in Termux (`~/.config/rcmd/config.json`).
* Keep the token private: it is equivalent to remote command access to the
  laptop.
