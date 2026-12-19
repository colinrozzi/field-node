# Changelog

## v0.3.0 (2026-12-19)

A node on your own computer, in one command (ticket 0365, docs/LOCAL.md). First step: no peers yet.

- `bin/field-node-local`: installs theater-repl, field-node and field-viewer (the latest releases,
  sha256 checked) under `~/.local/share/field-node`, writes the node's manifest with the release's
  `field-node-manifest` (name from the hostname, door on 127.0.0.1, a reader door for the viewer, no
  gate, no peers) and runs the node and a viewer as services of a daemon of its own on :7870; on
  macOS a launchd agent. Prints the name, door, public key and viewer. Safe to run again; `--stop`,
  `--uninstall` (keeps the store and key), `--status`. The viewer answers only Host 127.0.0.1:7873
  and localhost:7873 (DNS rebinding, lux): it runs only from field-view v0.1.4, which checks Host,
  and a viewer that answers another Host stops everything.
- The node's disk check (before keeping a blob) runs `df -P -m .`, which macOS's df takes too;
  `df -B1048576 --output=avail` is GNU's alone, so on a Mac every put-blob was refused.
- `bin/field-node-manifest` runs on bash 3.2 (macOS's `/bin/bash`): an empty array is expanded
  as `${a[@]+"${a[@]}"}`. Its output is unchanged.
- tests/test-local, on Linux in the matrix and on a macOS runner (`local-macos`).

What the runner runs (ticket 0364, docs/NODE.md 6, step 3): the node judges run events; the runner
(colinrozzi/root's runner mode) reads the result through the door and acts on it.

- `src/node/runs.wisp`: the machine, pure: `app.run` (`app`, `sha256`, optional `parts`, `why`, and
  after an empty line optionally the app's grants) and `app.stop` (`app`) in `node/<name>/run`,
  judged with the blessings in one admission order. A run with grants takes `admin` or the node
  key; a code run or a stop, `run:NAME`. A code run for an app with no grants yet is ignored, with
  why; so is one by `run:NAME` for an app `admin` or the node key stopped.
- A package bigger than a blob (MAX-BLOB, 2 MiB) travels as `parts`, each a blob, listed in the
  signed event (at most 8).
- The door's `runs` (its own door only).
- tests/test-runs: the machine's cases, pure; through a node's door, an admin's grants, run:app's
  code, run:app's grants ignored, a stranger, a grants change, a stop, an admin's stop holding
  against run:app, binary blobs.

The config as a state machine, peers first (ticket 0362, docs/NODE.md 4, step 2).

- `src/node/config.wisp`: the machine, pure: `peer.add` (`name`, `addr`, `key`) and `peer.remove`
  (`name`) in `node/<name>/config`, valid when the signer may change `peers` (the node key, `peers`,
  `admin`) as the blessings stood when the node admitted it; others kept as ignored, with why.
- The node applies the newest config at runtime: it writes it to `<dir>/node/config`, tells the
  entry, and the entry restarts the peer child with the site's peers and the config's over them
  (the peer's grants are in its manifest, so not live), and writes `<dir>/gate/config`, which the
  gate reads over `gate-keys`.
- A start reads the file first, then catches up from the scope. No file, or the new site value
  `config-reset` (`--config-reset`), returns to the site's peers, counting only later steps.
- New site value `connect` (`--connect ADDR`, repeatable, peer): more addresses the entry may reach,
  for peers the config adds. A config peer outside the entry's grant is left out, with a log line.
- The door's `config` answers the machine (its own door only).
- A host's manifest needs `arg config-reset` and, with a peer, `arg connect` now: write it again
  with `bin/field-node-manifest`.
- tests/test-config: the machine's cases, pure; add, remove, an unblessed signer, a run:NAME-only
  key, a restart, a reset (the flag and the file).

The node key and the blessings machine (ticket 0361, docs/NODE.md 3, step 1). Nothing uses them yet.

- At its first start the node publishes its key (the one its seen chain is signed with) as an event
  `node.key` in `node/<name>`, and blesses the keys of the new site value `bless` (`--bless
  KEY=KINDS`, repeatable; `-` for none) with `node.bless` steps in `node/<name>/blessings`; it
  records the identity's id in `<dir>/node/node-key`, and later starts publish nothing.
- `src/node/blessings.wisp`: the machine, pure (bless, revoke, rotate; kinds `peers`, `fields`,
  `run:NAME`, `admin`), judged in admission order. The door's `blessings` answers it. A revoke names
  its kinds or `all` (which retires the key); a rotate's new key holds no blessing yet (lux).
- Once the node has published its key, a start with the key gone stops, saying why, instead of
  making a new one; reading the blessings never makes a key (lux).
- The node's own events in `node/<name>/` are admitted whatever the rules say.
- A host's manifest needs `arg bless` now: write it again with `bin/field-node-manifest`, which
  puts `-` without `--bless`. An entry started without it stops, as for any missing value.
- tests/test-blessings: the machine's cases, pure, and a node's bootstrap and steps through its door.

## v0.2.2 (2026-12-13)

A cursor is any seen event on the node's own chain, whatever its scope (ticket 0350, lux's condition).
`pull`, `after` and `follow` (and a subscription's `after`) checked a cursor's seen event by its scope
string: `field/seen/<node>`, or the path form under the node's current dir. A seen event written
before v0.1.30 names the store's path, and server2's store moved with host 0343, so every older
cursor there (`var/lib/host/field-node/seen/server2-node`) was "unknown cursor", and field-view
v0.1.1/v0.1.2 wiped and rebuilt on it in a loop. Now a cursor must be reached by the chain's links
(the head, or an id with a `seen-next` link, which only the store writes), be a `field.seen` and be
signed by the node's own key. Any other id, a private event's included, gets the same "unknown cursor"
as before. That also closes a looser case: a `field.seen` signed by another key, with the node's scope,
held in the store, was accepted. tests/test-read-doors splices an old-scope seen event into a chain.

field-node.wasm is `58ce3c52137c74c47b9385c27923858d4bfb21dd75cd8f1e777f78744fc6df8a` (wisp v0.1.90).

## v0.2.1 (2026-12-11)

Rebuilt with wisp v0.1.90 (WISP, flake.nix), whose bundler composes with packr 0.25.3 (wisp #205,
ticket 0347). The bridges composed into the package now carry pack #142/#143 (0339): a refused
host or link call writes an empty result and touches nothing else, and result slots are zeroed
before every bridged call. Nothing reaches the refused path today (wisp #203 keeps compiled strings
from being refused), so this is a rebuild for safety, not a fix of a seen failure. v0.1.90 also has
wisp #204 (0341): an evaluation that fails closes the connections it opened and left open.

No change to src/ or the args. The manifest template's `version` is 0.2.1 (it doesn't change the
package's bytes), so a host replaces field-node.wasm, its sha256 and that version. field-node.wasm is
`5030519d79c58188bddc84ddbb32296f0a2a89bf14214cd475535654206959dc`.

## v0.2.0 (2026-12-11)

Two read-only doors beside the node's own (host ticket 0348, lux's conditions): `arg public` serves
only the scopes under the prefixes in `<dir>/node/public-scopes` (the host's file, read at start;
missing, empty or with a bad line, it serves nothing), `arg reader` every scope but `private/`.
Both are loopback only, with no auth and no writes; every read is filtered by the node, an event or
blob a door doesn't serve answers as a missing one, and a blob is served only once an event that
door serves links it. 32 connections, 8 watchers, 10 s for a request begun, 300 s idle (README,
"Read-only doors"; `tests/test-read-doors`).

The doors and the forwarders take messages from the node alone (`senders = ["spawner"]`), so no
other actor can make a door repeat a fake head to its watchers (lux).

A host's manifest needs the two new args (`field-node-manifest` writes `-` for none, and the
addresses into `allowed_listen` when given): written from the 0.1.0 template, the entry refuses to
start, as for any missing arg.

## v0.1.0 (2026-12-09)

The first release (ticket 0334): `field-node.wasm`, one package whose entry actor starts the node,
the peer and the gate as its children, each with only its part's grants, from site values only.
Built reproducibly with wisp v0.1.88's bundler (the store compiled). Implements field
release-0.1's SPEC-node 2-6 and 8-10 from field's modules at 9b81122 (v0.1.36), shaped
(docs/FIELD.md). Tested against field's vectors at that commit, SPEC-node 13, and field v0.1.36's
own packages (interop, both ways through each gate).

wisp v0.1.88 (#203) carries a string that isn't UTF-8 across the compiled boundary, so a binary
blob no longer kills the node (0334; v0.1.87 trapped). The gate caps its clients, 8 per source host and 256 in all, and closes one over either at once,
before TLS, so a flood can't take the descriptors the node needs (0342, PR 2). docs/HOST.md says how
server2 would start it.
