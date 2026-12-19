# field-node

The field node, compiled from the start: one package, `field-node.wasm`, whose entry actor any
Theater runtime starts with site values only. The entry starts the node's three parts as its
children:

| part | what it does | source |
|---|---|---|
| **node** | the store and its seen chain, behind its door on a loopback address | `src/node/` |
| **peer** | outbound sync to other nodes, both ways, as a client of both | `src/peer/` |
| **gate** | the public TLS door with the key challenge, relaying to the node | `src/gate/` |

It implements the field protocol, field release-0.1's `docs/SPEC-node.md` §2-§6 and §8-§10, and
interoperates with field's nodes (ticket 6abc3a04: the protocol is shared, the code is not). Its
modules were copied from field release-0.1 at a pinned commit and shaped (`docs/FIELD.md`). field's
release-0.1 is frozen; this is the new implementation.

## Start it

On your own computer (a Mac, or a Linux desktop), one command does all of this for a node with no
peers and a viewer beside it: `bin/field-node-local` (docs/LOCAL.md). For a host:

1. Get the package from a release (or build it: `nix build`, below) and check its sha256:

   ```sh
   gh release download v0.1.0 -R colinrozzi/field-node
   sha256sum -c field-node.wasm.sha256
   ```

2. Write its manifest from the template it was bundled against (`field-node.toml`) and the site
   values. `field-node-manifest` (in the release, and `bin/` here) fills the template, drops the
   parts that don't run, and prints the manifest:

   ```sh
   field-node-manifest --package /var/lib/field-node/field-node.wasm --root / \
     --dir var/lib/field-node --name server2 --listen 127.0.0.1:7800 \
     --peer server3=tls:new.colinrozzi.com:new.colinrozzi.com:7443:server2-peer \
     --gate 0.0.0.0:7443 --gate-key server2-gate \
     --cert /etc/letsencrypt/live/x/fullchain.pem --tls-key /etc/letsencrypt/live/x/privkey.pem \
     > field-node.toml
   ```

3. List who may come in through the gate, one `<name> <public key hex>` per line, in
   `<dir>/gate/gate-keys` (read-only to the gate; the host installs it).

4. Spawn the manifest from the runtime's root actor (`spawn-actor`, or the host's boot list).

### Site values

| flag (`arg`) | value | part |
|---|---|---|
| `--package` (`package`) | where the host put `field-node.wasm`; the children run it too | all |
| `--root` (`root`) | the filesystem handler's path, the root actor's own (`/` under colinrozzi/root) | all |
| `--dir` (`dir`) | the node's directory under it, no leading `/`: `node/` the store, `peer/` the cursors, `gate/` gate-keys and the gate's state | all |
| `--name` (`name`) | the node's name, and the key its seen chain is signed with | node |
| `--listen` (`listen`) | the node's door, loopback | node |
| `--public` (`public`) | the node's read-only door for the public scopes, `127.0.0.1:<port>`; omitted (`-`): none | node |
| `--reader` (`reader`) | the node's read-only door for every scope but `private/`, the same; omitted (`-`): none | node |
| `--bless KEY=KINDS` (`bless`) | a key the node blesses at its first start, `KINDS` joined by `+` (`peers`, `fields`, `run:NAME`, `admin`), repeatable; as the arg, `<key>=<kind>+...,...`; omitted (`-`): none. Read at the first start only (below) | node |
| `--peer NAME=ADDR` (`peers`) | each node to follow, both ways: `host:port`, or `tls:<sni>:<host>:<port>:<key>` through its gate, `<key>` the key the peer answers that gate's challenge with (made on first start; its public half in `<dir>/peer/<key>.pub`) | peer |
| `--ca-cert` (`ca-cert`) | the CA the gates' certificates are checked against; omitted: the web roots | peer |
| `--connect ADDR` (`connect`) | more addresses the entry may reach, for peers the node's config adds: `host:port`, or a host alone for any port; repeatable; omitted (`-`): only the `--peer` ones (below) | peer |
| `--config-reset` (`config-reset`, `1`; else `0`) | the node's config is the site's again, counting only steps admitted from this start on (below); a flag, to drop once the config is right | node |
| `--gate` (`gate`) | the gate's public address | gate |
| `--gate-key` (`gate-key`) | the gate's key, which signs only its nonces | gate |
| `--cert`, `--tls-key` (`cert`, `tls-key`) | the server certificate and key; theater requires a child's to be its spawner's | gate |

The parts run follow from the values: always the node; the peer with any `--peer`; the gate with
`--gate` (a desktop with no public door gives none). A missing or malformed value stops the entry's
start file, so a node never runs half-configured.

## Read-only doors (0.2.0, host 0348)

Beside its own door, the node can serve two more on loopback addresses of their own, for readers
such as a field viewer, with no auth and no writes:

- **public** (`--public`): only the scopes under the prefixes in `<dir>/node/public-scopes`, a file
  the host installs read-only to the node, read once at the node's start: one prefix a line, `#`
  comments, blank lines ignored. A prefix matches whole segments: `public` (or `public/`) covers
  `public` and `public/x`, never `publicity`. A missing or empty file serves nothing, and so does a
  file with any line that isn't a canonical scope or that is `private` or under it (the node's
  journal says why).
- **reader** (`--reader`): every scope but `private/`.

Each serves `head`, `pull`, `after`, `follow`, `get`, `blob`, `has-blob` and `watch`, the node's own
answers filtered (`src/node/server.wisp`, read-answer):

- `pull`, `after` and `follow` leave out what the door doesn't serve, so a page may hold fewer
  records, or none, with the same cursor and `more` as on the node's door: a reader pages on to
  `more 0` and misses nothing it may see.
- `get` of an event the door doesn't serve answers exactly as a missing one (`no such event`), so it
  can't be used to learn that an id exists. A scope that isn't canonical is served by neither.
- `blob` only once the node has found an event that door serves linking it (`link blob <sha256>
  ...`): a walk of the seen chain, 8 seen events a second, into `<dir>/node/blob-index/` (`reader`,
  and `public-<the prefix list's fingerprint>`, so a new list walks again). Until then, and for a
  blob only other events link, `no such blob`, as for a missing one; `has-blob` says `0`.
- The head and the cursors are seen-event ids, as on the node's door: they say when the store
  grew, not what it holds. A `pull` from an id that isn't a seen event answers `unknown cursor`, for
  an event id as for a missing one. So a public door's `head` and `watch` show when the store
  grows from any event, private ones included: their timing, never their ids, scopes or text. This
  is accepted (lux, 0348); one seen chain per served scope would hide it (DESIGN.md).
- Anything else (`admit`, `put-blob`, `sub`, `scope`, ...) is answered `read only` and the
  connection closed, so a write's body is never read as requests.

Bounds, as the gate's: at most 32 connections each (Theater's `max_connections`, and the door
closes a 33rd at once) and 8 watchers; a request begun must arrive whole within 10 s, and a
connection that isn't watching is closed after 300 s without a request; every send has the door's
10 s write deadline. Each door is the node's child, as its own door is, from an inline manifest
(taking messages from the node alone, `senders = ["spawner"]`, so no other actor can make it
repeat a fake head to its watchers; the forwarders' too):
its listen address only, no connect, no filesystem, no runtime, no process, no key.

## The node key and its blessings (0.3.0, docs/NODE.md 3)

The node key is the key the node signs its seen chain with (`--name`), made in its key handler at the
first start and never let out. At that first start the node publishes it as its identity, an event
`node.key` in `node/<name>` (body `key <hex>`, `name <name>`), then blesses each `--bless` key with a
`node.bless` in `node/<name>/blessings`, all signed with the node key, and writes that identity
event's id to `<dir>/node/node-key`. Later starts publish nothing (a changed `--bless` changes
nothing; it is still checked). If the key is gone from the key handler after that, the node
doesn't start (its log says why) rather than make a new one: restore the key, or move the store aside. The node's own events in `node/<name>/` are admitted whatever
`<dir>/node/rules` says; anyone else's there are the rules' to admit, as anywhere.

The blessings machine (`src/node/blessings.wisp`, pure) reads the steps in `node/<name>/blessings` in
the order the node admitted them: `node.bless` (`key`, `kinds`), `node.revoke` (`key`, and `kinds`, or
`kinds all` to retire the key for good), `node.rotate` (`key`, `new`, a key with no blessing yet;
signed by `key` itself). A step counts only if its
signer may take it when it is admitted (bless and revoke: the node key or an `admin` key), so
nothing is backdated past a revoke. The node's door answers `blessings` with the machine now: `node
<key>`, a line `<key> <kind>...` a blessed key, `retired <key>`, and `ignored <id> <why>` for each
step that didn't count. Nothing refuses an event by the blessings yet; config and the runner will.

## The config: peers (0.3.0, docs/NODE.md 4)

The node's config is a state machine in `node/<name>/config`, judged as the blessings are, in one
admission order with them (`src/node/config.wisp`, pure; `authority.wisp`, the node's side). Peers
first:

```
peer.add     name <name>, addr <addr>, key <hex|->   follow <name> at <addr>; let it in at the gate with <key>
peer.remove  name <name>                             follow it no more, nor let it in
```

`<addr>` is `host:port`, or `tls:<sni>:<host>:<port>` through that node's gate, answering its
challenge with this node's peer key (the key of the first `tls:` `--peer`). `<key>` is the key that
node's own peer proves itself with at this node's gate, or `-` (not let in). A step counts only if
its signer may change `peers` when the node admits it: the node key, a key blessed `peers`, or
`admin`. One that doesn't is kept as ignored, with why; a `run:NAME` key can't change peers.

The config overrides the site's peers name by name: before any step the node runs its `--peer`s
and `gate-keys`; `peer.add` adds or replaces one name (outbound and at the gate), `peer.remove` drops
one, a `--peer` too. The node applies the newest config at runtime:

- It folds the steps on each admit to `node/<name>/config`, writes the result to `<dir>/node/config`,
  and sends it to the entry.
- The entry restarts the peer child with the new set of remotes. The peer child's connects and keys
  are fixed in its manifest and narrowed against the entry's, so this is a restart of the peer
  child, not a live change; the node and the gate run on.
- A peer outside the entry's own grant is left out, and the log says why: an address that isn't a
  `--peer`'s or a `--connect`'s, or a `tls:` peer on a node with no `tls:` `--peer` (no peer key).
  So a host that wants its config to add peers gives `--connect` (a host alone covers any port).
- The entry writes the gate's part to `<dir>/gate/config` (`peer <name> <key>`, `removed <name>`),
  which the gate reads over `gate-keys` on each connection.

**It persists.** `<dir>/node/config` is the config the node ran last: `after <n>`, then `peer <name>
<addr> <key>` and `removed <name>` lines. A start sends it to the entry first, then catches up from
the scope. Only steps admitted after entry `<n>` of the scope index count.

**Bootstrap and recovery.** With no file (a new node, or one before 0.3.0), the config is the site's,
and only steps admitted from then on count. So deleting the file, or starting with `--config-reset`,
returns the node to its `--peer`s and `gate-keys`: a bad config can't lock the owner out. The reset
holds after the flag is dropped (it is in the file).

The node's door answers `config` (its own door only, as `blessings`): the file's lines, then
`ignored <id> <why>` for each step after the reset that didn't count.

## What the runner runs (docs/NODE.md 6, ticket 0364)

The apps a node runs (everything but the node itself) come from signed events in
`node/<name>/run`, judged as the config is, in one admission order with the blessings
(`src/node/runs.wisp`, pure; `authority.wisp`, the node's side). The node only judges them; the
runner (colinrozzi/root in its runner mode) reads the result from the door and starts, stops and
rolls back the apps.

```
app.run   app <name>, sha256 <hex>, [parts <hex> <hex>...], why <text>   run <name> on that package
          ... then an empty line and its grants                          and under these grants from now on
app.stop  app <name>, why <text>                                         stop it until the next run
```

A run with grants changes what the app may do, so it counts only from the node key or an `admin`
key; a run without them (code only) or a stop counts from a key blessed `run:<name>` too. A code run
for an app no counted run has given grants yet is ignored. An app stopped by the node key or an
`admin` key (a quarantine) runs again only on a run from one of them, never from the `run:<name>`
key it may have been stopped for. `<name>` is `[a-z0-9-]{1,32}`. The grants are text the node doesn't
read: the runner's grant list (colinrozzi/root, README "The runner"), from which the runner writes
the app's manifest itself, within the bound its host sets.
The package is the blob `<sha256>`, or, when it is bigger than a blob (2 MiB), the `parts` blobs in
order (at most 8), each checked against its own sha256 and the whole against `<sha256>`; the list is
in the signed event, so no part can be swapped. Put the blobs with `put-blob` and link them from the
event (`link blob <sha256> <size> application/wasm`).

There is no reset point: `--config-reset` is the peers' recovery and leaves what runs alone. The
node's door answers (its own door only):

- `runs`: `app <name> <sha256> <run-id> <grants-id> <parts|->` an app to run, `stopped ...` the same
  for a stopped one, then `ignored <id> <why>` for each step that didn't count. The runner reads the
  run and the grants events itself (`get`), hashing each against its id, so the node can't swap
  the grants or invent a run.

Going back to a build it replaced is the runner's to refuse: it knows what it ran.

## Grants

colin's rule: an actor grants only what it holds. So the entry's manifest holds the **union** of its
children's grants, and uses none of it itself but the runtime (to spawn its three), lifecycle (to
watch them) and messages from them. Each child's manifest is written by the entry
(`src/entry.wisp`) and states every handler the package imports, narrowed to its part, because a
child without a block keeps its spawner's grant:

| | filesystem (read and write) | tcp | keys | other |
|---|---|---|---|---|
| **entry** | `<dir>` | listen: the doors, the gate; connect: the door, each remote gate, the `--connect` addresses; server TLS (the cert), client TLS (verified) | the node's, the gate's, the peer's | runtime: children only; process: `df`; random; lifecycle; messages from its children |
| **node** | `<dir>/node` | listen: its doors' addresses | its own | runtime: children only (its doors and forwarders); process: `df` (before keeping a blob); random (its doors' tokens) |
| **door**, **read-only doors**, **forwarders** (the node's children) | none | listen: that door's address | none | no runtime, no process |
| **peer** | `<dir>/peer` | connect: the door and each remote gate (the peers now: the site's, with the config over them); client TLS, certificates verified | the keys in its `tls:` addresses | no runtime, no process, no listen |
| **gate** | read `<dir>/gate`, write only `<dir>/gate/gate` | listen: its public address with TLS; connect: the door | its own | no runtime, no process |

**The gate's caps** (ticket 0342): at most 256 clients at once, and 8 from one source host; a
client over either is closed at once, before TLS (`src/gate/gate.wisp`, `tests/test-gate-caps`). A
joined client holds two descriptors (it and its node connection), so a flood stays under the
process's 1024 and can't stop the node's own listener. The cost, by design: a flood that fills the
global cap also keeps real peers out while it lasts; the node and the daemon stay up, and the
peers get in again on their next retry.

So the gate can't write the store, the peer reaches the node only as a client, and only the node
holds the key its seen chain is signed with. `tests/test-entry` checks each child's manifest as
theater holds it.

**Failure isolation.** Each part is its own actor, with its own step budget. Each child links to the
entry (lifecycle `monitor = true`), so it stops when the entry stops; the entry monitors each child
and starts one that ends again, after a delay that doubles from 2 s to 5 minutes while it keeps
ending within a minute of its start. A stuck peer doesn't stop the node; a node that ends is back
in seconds, its peer and gate untouched.

## Build

Reproducibly, with the wisp release `WISP` names (its bundler's `--compile`; the node's store is
compiled) and field's nixpkgs (the binaryen the bundler composes with):

```sh
nix build                          # result/field-node.wasm and its sha256
nix build --rebuild                # build again and compare: any byte that differs fails
nix develop -c bin/build out/      # the same bytes, outside the store
```

## Test

Each test runs its own throwaway daemon (never the one on :7777), in the dev shell:

```sh
nix develop -c tests/test-vectors        # field's vectors (pinned, tests/field.env) on this repo's modules
nix develop -c tests/test-conformance    # SPEC-node 13 on the package, through its door
nix develop -c tests/test-entry          # the entry, its children, their grants, two nodes syncing through their gates
nix develop -c tests/test-gate-caps      # the gate's caps per source and in all (0342)
nix develop -c tests/test-read-doors     # the read-only doors: what each serves, blobs, no writes, bounds
nix develop -c tests/test-blessings      # the node key and the blessings machine: its cases, and a node's
nix develop -c tests/test-config         # the config, peers: its cases; add, remove, who may, a restart, a reset
nix develop -c tests/test-interop        # beside field's frozen node (its release packages): both ways, each gate
nix develop -c tests/test-reproducible   # two builds, the same bytes
nix develop -c tests/test-local          # bin/field-node-local: install, run, again, stop, uninstall (network)
```

`FIELD_NODE=<wasm>` runs a test on a package built elsewhere (CI: the flake's). CI
(`.github/workflows/ci.yml`) runs them all on every pull request.

## Layout

```
src/entry.wisp       the entry actor: site values, the children's manifests, restarts
src/node/            the node: start.wisp, server (requests), store (compiled), door, subscribe,
                     forwarder, eventmodel, idmodel; authority, blessings and config (NODE.md 3, 4)
src/peer/            the peer: start.wisp (any number of remotes), peer.wisp
src/gate/            the gate: start.wisp, gate.wisp
src/common/          paths.wisp (each part's directory)
package/             field-node.toml, the manifest template the package is bundled against
bin/                 build, field-node-manifest, field-node-local (docs/LOCAL.md)
tests/               the tests, field.env (field's pinned commit and release)
docs/                FIELD.md (from field, and what changed), HOST.md (starting it on server2),
                     LOCAL.md (a node on your own computer)
```
