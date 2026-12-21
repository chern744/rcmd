# rcmd

Run commands on your laptop from Termux, over a Cloudflare tunnel.

## Install (Termux)

```bash
pkg update
pkg install git curl jq
git clone https://github.com/chern744/rcmd ~/rcmd
cd ~/rcmd
bash install.sh
```

## One-time setup

Get the security token from your laptop (it's in the `rcmd` folder there,
in `secret.json`), then:

```bash
rcmd-token <your-security-token>
```

## Usage

```bash
rcmd node -v
rcmd ls -la
rcmd python3 --version
```

Output and exit code come back from the laptop.

## Notes

- Commands run directly on the laptop (no shell wrappers like `cmd /c` are allowed).
- Output is capped at ~1 MB and a 120 s timeout is enforced per command.
- The tunnel URL is fixed: `https://rcmd.proksycloud.stream`