# Changelog

## v0.1.0 (unreleased)

The first release (ticket 0334): `field-node.wasm`, one package whose entry actor starts the node,
the peer and the gate as its children, each with only its part's grants, from site values only.
Built reproducibly with wisp v0.1.87's bundler (the store compiled). Implements field
release-0.1's SPEC-node 2-6 and 8-10 from field's modules at 9b81122 (v0.1.36), shaped
(docs/FIELD.md). Tested against field's vectors at that commit, SPEC-node 13, and field v0.1.36's
own packages (interop, both ways through each gate).

Known: a blob whose bytes aren't UTF-8 traps the compiled store (wisp; the entry starts the node
again). Not for server2 until a release built with the fixed wisp (docs/HOST.md).
