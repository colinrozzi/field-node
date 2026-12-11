# Changelog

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
