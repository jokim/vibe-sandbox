# AGENT.md — vibe-sandbox

Run Mistral `vibe` inside a bubblewrap sandbox, with an explicit whitelist of
what the AI can see and where it can talk to. The launcher ends with
`exec bwrap ... vibe --smart-approve "$@"` (earlier revisions used
`--auto-approve`).

The purpose is for the user to have control of what the AI agent has access to
and not, and therefore being able to run `vibe` in the otherwise dangerous
auto-approve mode.

## How to run

```sh
cd /home/codemonkey/src/vibe-sandbox
./vibe-sandbox.sh                 # interactive CLI, working dir = this repo
./vibe-sandbox.sh -p "prompt"     # headless mode
./vibe-sandbox.sh --help
```

The directory you launch from is bound read-write inside the sandbox; vibe
runs with its working directory there. Because of that, the launcher refuses
to start from a sensitive directory (`$HOME`, `~/.ssh`, `~/.gnupg`, `/`) —
override with `VIBE_SANDBOX_ALLOW_PWD=1` if you really mean it.

## Files

| File | Purpose |
|---|---|
| `vibe-sandbox.sh` | Launcher. Builds the `bwrap` argument list and `exec`s vibe. |
| `allowed-dirs.txt` | Filesystem whitelist: `ro <path>` / `rw <path>` lines, `~` expands. |
| `allowed-env.txt` | Env vars forwarded into the sandbox, by name only. |
| `allowed-domains.txt` | Egress domain allowlist, consumed by the proxy layer (below). |
| `config/` | Sandboxed vibe home, bound rw and set as `VIBE_HOME`: `.env` (API key), `*.toml`, logs, history, caches. Gitignored — never commit. |
| `AGENT.md` | This document. |

## What is enforced, and where

- **Filesystem** — mount namespace via `bwrap`: system dirs and the uv/vibe
  install are read-only; only paths in `allowed-dirs.txt` plus `$PWD` are
  visible; everything else does not exist inside the sandbox. No capabilities
  (`bwrap` drops them and sets `no_new_privs`). The repo-local `config/` is
  bound rw and used as `VIBE_HOME`, so vibe reads its `.env`, config and
  state from there instead of the real `~/.vibe`. On top of the rw binds,
  the launcher re-binds itself, the three `allowed-*.txt` policy files and
  `config/.env` read-only (bwrap lets later mounts win), so they cannot be
  modified from inside the sandbox even when `$PWD` is this repo.
- **Namespaces** — `--unshare-all` (PID, IPC, UTS, cgroup, user) plus
  `--share-net` (see network below), `--die-with-parent`, hostname set to
  `vibe-sandbox`. `/proc` is mounted, the repo's `tmp/` is a private tmpfs.
- **Environment** — `--clearenv`, then a fixed set is re-added: `PATH`,
  `HOME`, `EDITOR`, `XDG_SESSION_DESKTOP`, `XDG_SESSION_TYPE`, `TERM`, `LANG`,
  `GDM_LANG`, `SSL_CERT_FILE`, `SSL_CERT_DIR`, plus `VIBE_ENABLE_TELEMETRY=0`
  and `VIBE_HOME=<repo>/config/`, plus the names in `allowed-env.txt`
  (currently `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY`, `SSL_CERT_FILE`). The
  API key is no longer forwarded via env — `MISTRAL_API_KEY` is commented out
  in `allowed-env.txt`; it reaches vibe only through `config/.env` inside the
  sandboxed `VIBE_HOME`. No other host secrets leak unless listed. Optional
  vars (`EDITOR`, `XDG_SESSION_DESKTOP`, `XDG_SESSION_TYPE`, `GDM_LANG`) are
  passed as `${VAR:-}` so the script does not fail under `set -u` when they
  are unset in your shell.
- **Network** — bwrap cannot filter domains, so egress control lives one
  layer up: run a local allowlist proxy (e.g. mitmproxy in allowlist mode,
  or squid with `acl` rules) on `127.0.0.1`, generate its allowlist from
  `allowed-domains.txt`, start it before the sandbox, and export
  `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY` (they are in `allowed-env.txt`, so
  the script forwards them). Point `/etc/resolv.conf` inside the sandbox at
  a filtering resolver (dnsmasq with an allowlist) so non-allowlisted
  *hostnames* don't resolve at all; direct-IP connections remain possible
  because the netns is shared — see "stronger network isolation" below.
- **System calls** — bwrap has no seccomp support. Namespaces already remove
  the dangerous ones (no cgroup/user/net creation inside). For a syscall
  allowlist, layer one of the options below on top.

## Verified working (as of this writing)

- `vibe --version`, `vibe --help` inside the sandbox.
- Headless run (`-p`) starts the app-server, loads config, and reaches
  `https://api.mistral.ai` over TLS (verified with a dummy key: got HTTP 401,
  i.e. DNS + TLS + HTTP all work).
- Fixes that made this work: quote `"$@"` (multi-word prompts were being
  split), add `--proc /proc --tmpfs <repo>/tmp` and `--setenv HOME` (without
  them the app-server dies with "app-server closed"), add the `/etc` DNS/TLS
  binds (`resolv.conf`, `hosts`, `nsswitch.conf`, `ssl/certs`, `localtime`,
  `zoneinfo` — without them DNS and certificate verification fail), and set
  `VIBE_HOME` to the repo-local `config/` so the API key comes from
  `config/.env` rather than env passthrough.

## Not yet done / known gaps

- Interactive TTY mode is untested in this environment (headless works;
  bwrap provides `/dev/pts`, but clipboard/notifications have no host
  counterpart inside the sandbox).
- Domain allowlist is *documented* but not enforced until the proxy/DNS
  layer is set up.
- No seccomp/Landlock syscall filtering yet.

## Suggestions: what to expand next

1. **Egress proxy (highest value).** Generate a mitmproxy allowlist config
   from `allowed-domains.txt` (e.g. `mitmproxy --allow-hosts` style or a
   small script emitting `~d` regexes), run it on `127.0.0.1:8080`, and set
   `HTTPS_PROXY=http://127.0.0.1:8080` in your shell before launching. Add a
   dnsmasq instance that only resolves allowlisted names, and bind that as
   the sandbox's `/etc/resolv.conf` instead of the host's.
2. **Stronger network isolation (optional).** Instead of `--share-net`, keep
   the netns unshared and give the sandbox egress through `slirp4netns` with
   a filtering proxy, or create a dedicated netns and apply nftables rules
   inside it from a wrapper before `exec vibe`. This closes the direct-IP
   bypass, at the cost of more moving parts.
3. **Syscall filtering.** Wrap the launcher with
   `systemd-run --scope -p SystemCallFilter=@system-service -p RestrictAddressFamilies=AF_UNIX\ AF_INET\ AF_INET6 ...`
   or use a tiny libseccomp launcher. Landlock is a good fit for
   path-based rules but is already covered by the mount whitelist.
4. **Sanitized HOME — done.** `VIBE_HOME` points at the repo-local `config/`
   (bound rw), so vibe's `.env`, config, logs and history live there; the
   real `~/.vibe` is only visible through the explicit `allowed-dirs.txt`
   entries. Telemetry is off via `VIBE_ENABLE_TELEMETRY=0`. Remaining
   hardening: disable `enable_update_checks`/`enable_auto_update` in the
   config vibe uses, and drop the `~/.vibe/*` lines from `allowed-dirs.txt`
   if nothing needs them.
5. **Resource limits.** bwrap does not set rlimits. Add
   `ulimit -n`/`ulimit -v` via a `bash -c` wrapper inside the sandbox, or use
   `systemd-run -p MemoryMax=4G -p TasksMax=512` as in (3).
6. **Audit logging.** Have the proxy log every CONNECT/host the sandbox
   requests; tee `vibe` output to `~/.vibe/logs` (already bound `rw`) and
   review `vibehistory` after runs.
7. **More binds you may want** (from the original commented-out list):
   `/etc/ssl/openssl.cnf`, `/etc/ld.so.cache`, `/usr/share/terminfo`,
   `/etc/alternatives`, and `/opt/node/...` if vibe spawns Node-based MCP
   servers. Add them to `allowed-dirs.txt` as `ro` lines instead of
   hardcoding them in the script.
8. **MCP servers / connectors.** vibe tries to bootstrap connectors at
   startup; allowlist their endpoints in `allowed-domains.txt` (currently
   `.api.mistral.ai`, `.console.mistral.ai` and the GitHub endpoints used for
   self-update checks) or set `enable_connectors = false` in the sandboxed
   config from (4).

## Operating rules for this repo

- Edit policy in the `allowed-*.txt` files, not in the script — the script
  should stay a dumb, auditable applier of the whitelists.
- Never commit real secrets; `allowed-env.txt` holds names only and the API
  key lives in `config/.env`. The whole `config/` directory is covered by the
  `config/` entry in `.gitignore` (an earlier `.config/.env` entry did not
  match `config/.env` and has been replaced) — keep it that way.
- Comply with the goal of giving the AI agent as little access as possible to
  still let it do its job, and warn the user if you see issues.
- Keep the script's `bwrap` invocation inspectable: run
  `VIBE_SANDBOX_DEBUG=1 ./vibe-sandbox.sh --version`. It prints the exact
  command line with `--setenv` values redacted. Never use plain `bash -x` on
  this script — it prints forwarded secrets (e.g. the API key) to the
  terminal and scrollback.
