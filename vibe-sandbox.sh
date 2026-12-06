#!/usr/bin/env bash
#
# vibe-sandbox.sh — run Mistral vibe inside a bubblewrap sandbox.
#
# Policy is driven by the whitelist files next to this script:
#   allowed-dirs.txt    "ro <path>" / "rw <path>" lines (~ expands to $HOME)
#   allowed-env.txt     env var names to pass through (values never logged)
#   allowed-domains.txt egress domain allowlist, enforced by the proxy in AGENT.md
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BWRAP="${BWRAP:-/usr/bin/bwrap}"

# Guard: $PWD is bound read-write inside the sandbox, so refuse to launch
# from a sensitive directory. Override with VIBE_SANDBOX_ALLOW_PWD=1.
case "$PWD" in
    "$HOME"|"$HOME/.ssh"|"$HOME/.gnupg"|"/")
        if [ "${VIBE_SANDBOX_ALLOW_PWD:-}" != "1" ]; then
            echo "vibe-sandbox: refusing to launch from sensitive directory: $PWD" >&2
            echo "vibe-sandbox: \$PWD is bound read-write inside the sandbox." >&2
            echo "vibe-sandbox: cd into a project repo first, or set VIBE_SANDBOX_ALLOW_PWD=1 to override." >&2
            exit 1
        fi
        ;;
esac

args=(
    # system runtime, read-only
    --ro-bind /lib /lib
    --ro-bind /lib64 /lib64
    --ro-bind /usr/bin /usr/bin
    --ro-bind /usr/lib /usr/lib
    --ro-bind /usr/lib64 /usr/lib64
    --ro-bind /bin /bin
    --ro-bind /sbin /sbin
    --dev-bind /dev/null /dev/null
    # vibe and its uv-managed python environment
    --ro-bind "$HOME/.local/bin" "$HOME/.local/bin"
    --ro-bind "$HOME/.local/share/uv" "$HOME/.local/share/uv"
    # DNS and TLS
    --ro-bind /etc/resolv.conf /etc/resolv.conf
    --ro-bind /etc/hosts /etc/hosts
    --ro-bind /etc/nsswitch.conf /etc/nsswitch.conf
    --ro-bind /etc/ssl/certs /etc/ssl/certs
    --ro-bind /etc/localtime /etc/localtime
    --ro-bind /usr/share/zoneinfo /usr/share/zoneinfo
    # Unshare every namespace, but keep the host network namespace so the
    # egress proxy (see AGENT.md) can enforce the domain allowlist.
    --unshare-all
    --share-net
    --hostname vibe-sandbox
    --die-with-parent
    --proc /proc
    --tmpfs "$SCRIPT_DIR/tmp"
    # Clean environment; re-add only what is whitelisted below.
    --clearenv
    --setenv PATH "$PATH"
    --setenv HOME "$HOME"
    --setenv EDITOR "${EDITOR:-}"
    --setenv XDG_SESSION_DESKTOP "${XDG_SESSION_DESKTOP:-}"
    --setenv XDG_SESSION_TYPE "${XDG_SESSION_TYPE:-}"
    --setenv TERM "${TERM:-xterm-256color}"
    --setenv LANG "${LANG:-C.UTF-8}"
    --setenv GDM_LANG "${GDM_LANG:-}"
    --setenv SSL_CERT_FILE "/etc/ssl/certs/ca-certificates.crt"
    --setenv SSL_CERT_DIR "/etc/ssl/certs"
    --setenv VIBE_ENABLE_TELEMETRY "0"
    --bind "$SCRIPT_DIR/config" "$SCRIPT_DIR/config"
    --setenv VIBE_HOME "$SCRIPT_DIR/config/"
)

# Filesystem whitelist (extra paths on top of the system dirs above).
while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    mode="${line%% *}"
    path="${line#* }"
    path="${path/#\~/$HOME}"
    case "$mode" in
        ro) args+=(--ro-bind "$path" "$path") ;;
        rw) args+=(--bind "$path" "$path") ;;
        *) echo "vibe-sandbox: bad line in allowed-dirs.txt: $line" >&2; exit 1 ;;
    esac
done < "$SCRIPT_DIR/allowed-dirs.txt"

# The directory you launch from is always writable.
args+=(--bind "$PWD" "$PWD")

# Read-only on top of the rw binds above (bwrap lets later mounts win):
# the launcher and policy files must not be modifiable from inside the
# sandbox, even when $PWD is this directory, and the API key file is only
# ever read by vibe.
args+=(--ro-bind "$SCRIPT_DIR/vibe-sandbox.sh" "$SCRIPT_DIR/vibe-sandbox.sh")
args+=(--ro-bind "$SCRIPT_DIR/allowed-dirs.txt" "$SCRIPT_DIR/allowed-dirs.txt")
args+=(--ro-bind "$SCRIPT_DIR/allowed-env.txt" "$SCRIPT_DIR/allowed-env.txt")
args+=(--ro-bind "$SCRIPT_DIR/allowed-domains.txt" "$SCRIPT_DIR/allowed-domains.txt")
args+=(--ro-bind "$SCRIPT_DIR/config/.env" "$SCRIPT_DIR/config/.env")

# Env passthrough, by name only.
while IFS= read -r name || [ -n "$name" ]; do
    case "$name" in ''|'#'*) continue ;; esac
    if [ -n "${!name:-}" ]; then
        args+=(--setenv "$name" "${!name}")
    fi
done < "$SCRIPT_DIR/allowed-env.txt"

# Debug: print the exact bwrap invocation with --setenv values redacted.
# (Never use plain `bash -x` here — it would print forwarded secrets.)
if [ "${VIBE_SANDBOX_DEBUG:-}" = "1" ]; then
    debug_args=("${args[@]}")
    for i in "${!debug_args[@]}"; do
        if [ "${debug_args[$i]}" = "--setenv" ]; then
            debug_args[$((i + 2))]="<redacted>"
        fi
    done
    printf '%s ' "$BWRAP" >&2
    printf '%q ' "${debug_args[@]}" >&2
    printf 'vibe\n' >&2
fi

exec "$BWRAP" "${args[@]}" vibe --smart-approve "$@"
