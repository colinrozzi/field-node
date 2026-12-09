# Changelog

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
