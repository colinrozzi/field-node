# Starting field-node on server2 (a note for host)

Host's change is a later ticket; this says what it would be, against colinrozzi/host at 648d881
(2026-12-09), where server2 runs field's three packages as three services: `field-node` (v0.1.31,
interpreted), `field-peer` (v0.1.30) and `field-gate` (v0.1.32), each with its own manifest in
`hosts/server2/manifests/` and its own state in `/var/lib/host/<service>`.

**The blob trap.** Compiled Wisp before v0.1.88 trapped on a string that isn't UTF-8, so a binary
blob killed a compiled node (0334); host moved server2 back to the interpreted v0.1.31 for it (host
a9f33d8). field-node is built on wisp v0.1.88 (#203), which carries such a string as bytes;
`tests/test-conformance` and `tests/test-entry` keep, read back and copy one. Before anything
public, lux also wants the gate's relay per client pair (ilse's design), here as in field.

## What changes

One service instead of three:

```nix
fieldNode = pkgs.fetchurl {
  url = "https://github.com/colinrozzi/field-node/releases/download/vX.Y.Z/field-node.wasm";
  sha256 = "...";   # the release's field-node.wasm.sha256
};
host.services.field-node = {
  package = fieldNode;
  manifest = ./hosts/server2/manifests/field-node.toml;
  readOnly."gate/gate-keys" = ./hosts/server2/gate-keys;
};
```

`hosts/server2/manifests/field-node.toml` is written once by the release's `field-node-manifest`
from server2's site values today, and reviewed like any manifest:

```sh
field-node-manifest --package @PACKAGE@ --root / --dir var/lib/host/field-node \
  --name server2-node --listen 127.0.0.1:7800 \
  --peer server3=tls:new.colinrozzi.com:new.colinrozzi.com:7443:server2-peer \
  --gate 0.0.0.0:7443 --gate-key server2-gate \
  --cert /var/lib/host/tls/cert.pem --tls-key /var/lib/host/tls/key.pem
```

(`--package @PACKAGE@` keeps host's placeholder, which `modules/host.nix` fills with
`/etc/host/packages/field-node.wasm`, in `package =` and in `arg package` both.) The result holds the
union of today's three manifests' grants, and the entry gives each part only its own (README,
"Grants"): the same names, keys, addresses and certificate as today.

## The state moves, unchanged

The three parts keep their files as field's packages do, one directory each under `--dir`:

| today | with field-node |
|---|---|
| `/var/lib/host/field-node/` (the store) | `/var/lib/host/field-node/node/` |
| `/var/lib/host/field-peer/peers/` (cursors, refusals) | `/var/lib/host/field-node/peer/peers/` |
| `/var/lib/host/field-gate/gate-keys`, `gate/` | `/var/lib/host/field-node/gate/gate-keys`, `gate/` |

The store's format, its seen chain (`field/seen/server2-node`, signed `server2-node`) and the peer's
cursor names (`server3`, `server3-push`) are the same, so with the old services stopped, moving the
directories keeps everything: the chain goes on from its head, the peer from its cursors. Keys stay
in `/var/lib/host/keys`; nothing is re-keyed, and server3's gate-keys needs no change.

## Checking it

- `127.0.0.1:7800` answers `head` with server2's head from before the move.
- The journal shows `field-node: started the node`, `the peer`, `the gate`, and
  `field-peer: server3: following`.
- server3's node gets a test event made on server2, and the other way.

## The read-only doors (0.2.0, host 0348)

For server2's field viewer behind the front, the node serves two more loopback doors (README,
"Read-only doors"): `--public 127.0.0.1:7801` for the reviewed public prefixes and `--reader
127.0.0.1:7802` for every scope but `private/`. Add both flags to the `field-node-manifest` line
above, and install the prefix list read-only where the node reads it:

```nix
host.services.field-node.readOnly."node/public-scopes" = ./hosts/server2/public-scopes;
```

(bound at `/var/lib/host/field-node/node/public-scopes`, inside the node's directory, which its grant
covers; it can read the file and not change it). The public viewer's manifest connects to 7801
only, the private one's (behind the front's login) to 7802, and neither to 7800, so a request with
no login can't reach a non-public event even if the viewer's own filter fails.
