# Changelog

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
