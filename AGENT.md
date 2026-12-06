# AGENT.md — vibe-sandbox

Run Mistral `vibe` in full-allow mode inside a bubblewrap sandbox, with an
explicit whitelist of what the AI can see and where it can talk to.

The purpose is for the user to have control of what the AI agent has access to
and not, and therefore being able to run `vibe` in the otherwise dangerous
full-allow mode.

## How to run

```sh
cd /home/codemonkey/src/vibe-sandbox
./vibe-sandbox.sh                 # interactive CLI, working dir = this repo
./vibe-sandbox.sh -p "prompt"     # headless mode
./vibe-sandbox.sh --help
```

The directory you launch from is bound read-write inside the sandbox; vibe
runs with its working directory there.

## Files

| File | Purpose |
|---|---|
| `vibe-sandbox.sh` | Launcher. Builds the `bwrap` argument list and `exec`s vibe. |
| `allowed-dirs.txt` | Filesystem whitelist: `ro <path>` / `rw <path>` lines, `~` expands. |
| `allowed-env.txt` | Env vars forwarded into the sandbox, by name only. |
| `allowed-domains.txt` | Egress domain allowlist, consumed by the proxy layer (below). |
| `AGENT.md` | This document. |

## What is enforced, and where

- **Filesystem** — mount namespace via `bwrap`: system dirs and the uv/vibe
  install are read-only; only paths in `allowed-dirs.txt` plus `$PWD` are
  visible; everything else does not exist inside the sandbox. No capabilities
  (`bwrap` drops them and sets `no_new_privs`).
- **Namespaces** — `--unshare-all` (PID, IPC, UTS, cgroup, user) plus
  `--share-net` (see network below), `--die-with-parent`, hostname set to
  `vibe-sandbox`. `/proc` mounted, `/tmp` is a private tmpfs.
- **Environment** — `--clearenv`, then only `PATH`, `HOME`, `TERM`, `LANG`
  plus the names in `allowed-env.txt` are re-added. No host secrets leak
  unless listed.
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
  split), add `--proc /proc --tmpfs /tmp` and `--setenv HOME` (without them
  the app-server dies with "app-server closed"), and add the `/etc` DNS/TLS
  binds (without them DNS and certificate verification fail).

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
4. **Sanitized HOME.** Instead of binding pieces of `~/.vibe`, set
   `--setenv HOME` to a repo-local `sandbox-home/` containing a copy of
   `config.toml` with secrets stripped (disable `enable_telemetry`,
   `enable_update_checks`, `enable_auto_update` there) and bind it `rw`.
   Then the real `~/.vibe` — including `.env` — is never visible to the AI.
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
   `*.mistral.ai`) or set `enable_connectors = false` in the sanitized
   config from (4).

## Operating rules for this repo

- Edit policy in the `allowed-*.txt` files, not in the script — the script
  should stay a dumb, auditable applier of the whitelists.
- Never commit real secrets; `allowed-env.txt` holds names only.
- Comply with the goal of giving the AI agent as little access as possible to
  still let it do its job, and warn the user if you see issues.
- Keep the script's `bwrap` invocation inspectable: run
  `VIBE_SANDBOX_DEBUG=1 ./vibe-sandbox.sh --version`. It prints the exact
  command line with `--setenv` values redacted. Never use plain `bash -x` on
  this script — it prints forwarded secrets (e.g. the API key) to the
  terminal and scrollback.
