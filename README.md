# vibe-sandbox

Run Mistral `vibe` in full-allow mode inside a bubblewrap sandbox, with
explicit whitelists for filesystem paths, environment variables and network
domains.

This is to balance usability with control. This doesn't prevent the AI agent
from using zero days exploits to get out of this sandbox, but that is out of
scope here.

```sh
./vibe-sandbox.sh              # interactive, sandboxed vibe in this repo
./vibe-sandbox.sh -p "prompt"  # headless
```

Policy lives in `allowed-dirs.txt`, `allowed-env.txt` and
`allowed-domains.txt` next to the launcher. See AGENT.md for the security
model, what is verified working, and ideas for expanding the sandbox
(egress proxy, seccomp, sanitized HOME).
