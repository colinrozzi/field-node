# From field: what was copied, what changed, what was found

field-node implements the protocol of field release-0.1 (ticket 6abc3a04: the protocol is shared,
the code is not). Its modules started as field's, copied at the commit `tests/field.env` pins,
9b81122 (field v0.1.36), and were then shaped. The spec and the vectors stay in field (6abc3a04,
decision (a)); the tests fetch them at that commit.

## The modules

| field-node | from field | changed |
|---|---|---|
| `src/common/paths.wisp` | `paths.wisp` | nothing |
| `src/node/store.wisp`, `eventmodel.wisp`, `idmodel.wisp` | the same | the require paths; the store's `field-own` and `field-node-key` (the node's own events in `node/<name>/`) |
| `src/node/server.wisp` | `server.wisp` | package-only: the file mode (`field-node-serve`, the door's manifest file) and the node on TCP itself (`field-serve`, `field-connection`, `field-data`, the conn files, `watchers`) removed; the door's inline manifest denies every path and the runtime |
| `src/node/subscribe.wisp` | `subscribe.wisp` | package-only: the forwarder's file mode removed; its inline manifest denies every path and the runtime |
| `src/node/door.wisp` | `door.wisp` | its node and address from start args only (no `door.conf`); a put-blob over MAX-BLOB says `the blob is too large` (SPEC-node 8.10) |
| `src/node/forwarder.wisp` | `forwarder.wisp` | nothing |
| `src/node/start.wisp` | `node.wisp` | links to the entry and tells it once it serves; publishes the node key and the bootstrap's blessings (authority.wisp) |
| `src/peer/peer.wisp` | `peer.wisp` | the require paths only |
| `src/peer/start.wisp` | `peer-package.wisp` | any number of remotes (field's: one), each both ways (`<name>`, `<name>-push`); links to the entry |
| `src/gate/gate.wisp` | `gate.wisp` | the require paths; caps on clients per source and in all (0342) |
| `src/gate/start.wisp` | `gate-package.wisp` | links to the entry |
| `src/entry.wisp` | (new) | the entry actor |
| `src/node/blessings.wisp`, `authority.wisp` | (new) | the node key and the blessings machine (docs/NODE.md 3) |

Requires of `common/paths.wisp` are from the package root: the bundler's `--compile` resolves
`./x.wisp` beside a file but not `../x.wisp` (wisp v0.1.87).

## Found while testing against the spec (for field, and the spec PR)

1. **A pull page is also capped by bytes.** field's server.wisp ends a page before it passes 16384
   bytes (`PAGE-BYTES`, 12-06), so SPEC-node 8.5 and 13.8 ("`pull -` returns 64 entries and more
   1; `pull <its cursor>` returns 6") fail on field's own node: 70 events of about 350 bytes come
   as 46 and 24. `tests/test-conformance` checks the code's rule; the spec should say it.
2. **`the blob is too large`.** SPEC-node 8.10 says a put-blob over MAX-BLOB is answered `the blob
   is too large`; field's door answers `request too large` before the node sees it. field-node's
   door says what the spec says.
3. **A blob that isn't UTF-8 kills the compiled node.** A put-blob of bytes that aren't UTF-8 traps
   the compiled store's caller (`bytes->string` in field-request, then a string across the
   compiled boundary), and the node is gone: field v0.1.34-0.1.36's `field-node.wasm` and this
   one. Interpreted Wisp keeps such a string as raw bytes, so field v0.1.31 is fine (ilse). beck
   fixed it in wisp v0.1.88 (#203), which field-node is built on; host moved server2 back to
   v0.1.31 meanwhile. `tests/test-conformance` and `tests/test-entry` check such a blob is kept,
   read back and copied; with field's node it waits for a field release built on v0.1.88.
4. **The door and forwarders held the node's filesystem.** field's package-mode door and forwarder
   manifests have no filesystem block, and a child without a block keeps its spawner's grant
   (wisp v0.1.87, tested: a child whose manifest names only a timer wrote its parent's directory),
   so they could read and write the node's store, and use its runtime. field's comments say "no
   filesystem". field-node's state a file policy that allows no path, and the runtime disallowed;
   `tests/test-entry` checks the door's manifest.

5. **A streamed event's blob waits for the minute tick.** An event that arrives on a peer's follow
   stream leaves the blobs it links pending (peer.wisp `fol-admit`), and field's peer-package
   fetches pending blobs only from its tick, so the blob lags its event by up to 60 s. field-node's
   peer starts that direction's 3 s blob tick as soon as its list isn't empty (`src/peer/start.wisp`
   `dispatch`). `tests/test-interop` allows field's peer its minute.

6. **Connection caps (0342).** field's gate accepts any number of clients, each holding a slot
   until its TLS deadline (10 s), so a flood fills the descriptors the node shares. field-node's
   gate counts clients per source host (`(tcp-peer cid)`, wisp v0.1.88) and in all, and closes
   one over either cap at once. Theater's tcp `max_connections` doesn't do it: it limits
   `connect`, not accepts (theater-handler-tcp lib.rs:794, 1715), so the door's
   `max_connections = 128` (server.wisp, `DOOR-CONNS`) caps nothing on its listener either.
   Theater calls `on-connection` from a task per accepted connection, so in no set order.

## Not yet

- **6abc3a04's node-level vectors** (`tests/vectors/node`) aren't in release-0.1 yet. Until they
  are, `tests/test-conformance` is the node's spec test (SPEC-node 13, run on the package through
  its door). When they land, bump `FIELD_COMMIT` and run them in `tests/test-vectors`.
- **The gate's challenge.** The gate and the peer here do SPEC-node 10 as it is (`field-gate
  <nonce>`). 0325 changed root's and host's challenge (over the presented certificate's sha256),
  not the field gate's; 6abc3a04 says otherwise, and ilse is asking whether a gate change is
  planned. If the spec changes, both implementations follow.
- The chat, doc, group, mail and text vectors check field's readers of those models, which a node
  doesn't run; `tests/test-vectors` runs the ones the node's own modules answer to: the event
  parser's corpus and the id vectors (the `id` rule).
