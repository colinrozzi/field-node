# A node on your own computer (ticket 0365)

`bin/field-node-local` gets a field node running on a Mac (or a Linux desktop) in one command, with
a viewer to see it in a browser. It's the first step only: the node runs alone, with no peers and
no gate. Connecting it to server2 is next (below).

```sh
curl -fsSL https://raw.githubusercontent.com/colinrozzi/field-node/main/bin/field-node-local | sh
# or, from a clone:
sh bin/field-node-local
```

It prints:

```
field node colins-macbook-pro is running (theater-repl v0.1.92, field-node v0.2.2, field-viewer v0.1.4)
  name        colins-macbook-pro
  door        127.0.0.1:7871
  public key  <64 hex>
  viewer      http://127.0.0.1:7873/ (only as 127.0.0.1 or localhost)
  daemon      127.0.0.1:7870, launchd agent com.colinrozzi.field-node (it starts at login)
  files       ~/.local/share/field-node (log: daemon.log)
```

## What it installs, and where

Everything is under `~/.local/share/field-node` (`FIELD_NODE_HOME`), except the launchd agent:

| path | what |
|---|---|
| `pkg/wisp-<v>/theater-repl-darwin-aarch64` (or `-x86_64`, `linux-x86_64`), linked from `bin/theater-repl` | the Theater runtime: wisp's latest release |
| `pkg/field-node-<v>/` | `field-node.wasm`, its manifest template and `field-node-manifest`: field-node's latest release |
| `pkg/field-viewer-<v>/` | `field-viewer.wasm` and its template: field-view's latest release |
| `node.toml`, `viewer.toml` | the two manifests. The node's is written by the release's `field-node-manifest`: its name, its door on `127.0.0.1:7871`, a reader door on `127.0.0.1:7872` (every scope but `private/`, for the viewer), no `--peer`, no `--gate`. The viewer's reads that reader door and serves on `127.0.0.1:7873`, base `/`, every scope, no login |
| `config.toml` | the daemon's config: filesystem root `root/`, keys `keys/`, no http hosts, and the node and the viewer as its two services (`[[service]]`), which it starts and restarts |
| `root/field-node/` | the node's store (`node/`), as on server2 (README, "Site values") |
| `root/viewer/` | the viewer's state and snapshot, and `hosts`: the Host values it answers (below) |
| `keys/` | the node's key, `<name>.key` (mode 0600, the directory 0700). The node signs its seen chain with it; nothing else reads it |
| `name` | the node's name, chosen on the first run (`--name`, else the hostname, lowercased: a-z, 0-9, `-`) and kept |
| `daemon.log` | the daemon's log |
| `~/Library/LaunchAgents/com.colinrozzi.field-node.plist` | on macOS, the launchd agent that runs the daemon (`theater-repl -p 7870 --config config.toml serve`): started at login, and again if it ends |

Each download's sha256 is checked before it's used: against the release's `.sha256` file where it
has one (theater-repl, the two `.wasm`s), else against the digest GitHub's API gives for the asset
(the templates and the writer). A mismatch installs nothing. `FIELD_NODE_VERSION`,
`VIEWER_VERSION` and `WISP_VERSION` pin a release (`vX.Y.Z`) instead of the latest.

The daemon is its own, on port 7870 (`FIELD_NODE_PORT`; the door, reader door and viewer are the
next three ports). It is not the theater-repl you may run on :7777, and doesn't touch
`~/.config/theater-repl`.

**macOS or not.** On macOS the daemon is a launchd agent, so the node is up whenever you're logged
in. Elsewhere, or with `--no-launchd` (over ssh, where there's no login session for launchd), it's a
background process, which doesn't start again after a reboot: run the command again.

## Who can reach it

**Only this computer, and only you.** Everything listens on 127.0.0.1 alone: the daemon (7870), the
node's door (7871), its reader door (7872) and the viewer (7873). The node has no gate and no peers,
so nothing from outside reaches it.

**The daemon has no login.** As with the theater-repl on :7777 on the desktop, any program running
on this computer can talk to the daemon on 7870: evaluate in its sessions, and so sign with the
node's key. That's fine on a computer only you use. **Don't run this on a shared machine.** (A web
page can't do it: the daemon reads one JSON line per connection, and a browser's request starts
with `GET` or `POST`, which it refuses.)

**The viewer answers only as 127.0.0.1 or localhost.** It has no login and shows every scope but
`private/`. A website can't read it directly (a browser keeps one origin from reading another), but
through DNS rebinding it could: evil.example points its own name at 127.0.0.1, and its page then
fetches `http://evil.example:7873/live/snapshot` as if it were its own. Such a request still says
`Host: evil.example`. So the viewer answers only the Host values in `root/viewer/hosts`
(`127.0.0.1:7873`, `localhost:7873`) and refuses any other with 421 (field-view from v0.1.4, its
`hosts` file; lux, 0365). The command checks this each time it starts the viewer: if the viewer
answers `Host: evil.example`, it stops everything and removes the agent and the config, so nothing
runs it again. **With field-view's release before v0.1.4 it runs no viewer at all**, and says so;
run the command again once v0.1.4 is out.

## Running it again, stopping it, removing it

```sh
sh bin/field-node-local              # again: safe. Same name, same key, same store
sh bin/field-node-local --status     # the daemon's services, the name, door and viewer
sh bin/field-node-local --stop       # stop the node and the viewer (the agent is unloaded); run it again to start
sh bin/field-node-local --uninstall  # stop, and remove the programs, manifests and agent
```

(From `curl | sh`, give the flags after `sh -s --`.)

Running it again downloads only what changed (a newer release goes in beside the old), and
restarts the daemon only if something it runs changed; otherwise it says "already running". The key
is made once, by the node, and never again; a different `--name` is refused, since the name is the
key's.

`--uninstall` keeps the node's store and key (`root/`, `keys/`, `name`), so installing again brings
back the same node. To delete the node for good: `rm -rf ~/.local/share/field-node`.

## What you can see

The viewer at `http://127.0.0.1:7873/` (or `http://localhost:7873/`) lists the node's events, newest first, and follows new ones.
A new node has a few of its own: its seen chain, and from field-node 0.3.0 its `node.key` (README,
"The node key"). The viewer builds its snapshot on a timer and re-opens its watch on the node every
25 s, so an event can take up to half a minute to show on a page opened fresh.

The tree (colinrozzi/tree-view) isn't started: its page reads the viewer's stream from the same
origin, which needs a front (Caddy, or colinrozzi/front) routing both under one address. That is
for a later step.

## Next: connecting it to the network

Connecting it to server2 needs, on each side:

1. **A peer line here.** `--peer server2=tls:<sni>:<host>:7443:<key>` in this node's manifest: it
   follows server2 through server2's gate, answering the gate's challenge with `<key>`, a peer key
   this node makes at its first start with a peer (its public half in
   `root/field-node/peer/<key>.pub`). `bin/field-node-local` will take it as a flag and write the
   manifest with it (and `--ca-cert` only if server2's certificate isn't a public one).
2. **The gate key on server2.** server2's gate lets in only the keys in its `gate-keys` (README,
   "Start it", 3), installed by the host: a host PR adding `<name> <that public key>`. From 0.3.0 the
   node's config can add it instead (`peer.add` with `key`, docs/NODE.md 4), signed by a key
   server2's node has blessed `peers`.

Nothing here opens a port to anything but 127.0.0.1: the node has no gate, so others reach it only
through the peer connection it makes.

## What is untested on macOS

CI (`.github/workflows/ci.yml`, `local-macos`) runs `tests/test-local` on a macOS 15 runner (Apple
silicon) with the system's own bash 3.2, BSD tools, as a background process and as a launchd agent:
install, an event at the door, a blob, the viewer, again, `--stop`, `--uninstall`, installing again.
Not tested there:

- an Intel Mac (wisp releases `theater-repl-darwin-x86_64`, built and run on an Intel runner, but
  this script isn't run on one);
- the agent across a real logout, login or reboot (CI's runner stays logged in);
- macOS versions before 15 (the binary is built for 11 and later);
- curl | sh from `main` (CI runs the checkout's copy).
