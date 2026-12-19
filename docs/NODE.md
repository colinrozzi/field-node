# NODE.md: what a node is (draft)

A design draft, from colin and tova's conversation of 12-15/16 (refs `server2-rethink`, and the
messages 4d6cb53d to ace38d8e in chat/main). Section 3 is built (ticket 0361), and section 4's
peers (ticket 0362); the rest is a proposal to mark up.

## 1. Why

Today "node" isn't really a concept. Every machine is in the one network, the rules live in a
file, peers are wired by hand, and each machine is put together differently: server2 runs
field-node with root, a deployer and a web front; the desktop runs a theater-repl daemon beside a
field store; server3 runs field's older node. Deploys reach server2 through GitHub.

The aim: a **node** is one thing you can stand up on any machine. It is self-contained: it needs
nothing outside itself (no GitHub, no phone, no other node) to run, to be configured, or to be
recovered. Everything it does, it does because of signed events in its own scope.

## 2. The core actors

A node is three actors, plus the network edges the first one already has.

| actor | what it does |
|---|---|
| **node** | The store and repeater: admits events, keeps them, syncs them. And the node's **authority**: its key, the blessings and config state machines (section 3), and checking every core-changing event against them. Its network edges stay its own children, as today: **peer** (outbound sync) and **gate** (inbound sync). |
| **runner** | Starts and stops the node's other actors from signed run events, fetching each package as a blob from the field. It is today's root and deployer merged: deploys become field events, and nothing polls GitHub. A child runs under the grants in its run event, and the runner grants only what it holds (colin, 12-07). |
| **console** | The node's internal, trusted interface: a viewer, plus the tool for config and blessings. Reachable only from the machine itself (loopback or a local console; ssh from elsewhere). It signs with the node key, which is why reaching it must mean you are already on the box. |

**Everything else is an app** the runner runs, not part of the node: the public front and the
login, the field viewers and the tree, a GitHub bridge that turns a green main build into a run
event, an id helper that proposes key rotations. Apps get only what the node blesses (section 3),
and the node can take it back.

## 3. Authority: the node key and blessings

Built (ticket 0361): `src/node/blessings.wisp` (the machine, pure) and `src/node/authority.wisp` (the
node's side); the README's "The node key and its blessings" says how to run it.

**The node key.** Each node makes its own key at its first start, in its key handler, and never
lets it out. It is the root of the node's authority. It is the key the node already signs its seen
chain with (`arg name`), so a node has one key, not two. At its first start the node publishes it
as its identity: an event `node.key` in `node/<name>`, body `key <hex>` and `name <name>`, signed by
that key.

**Blessings.** The node keeps a state machine of blessings in its own scope
(`node/<name>/blessings`), each step signed by the node key or by a key blessed `admin`:

```
node.bless   key <key>, kinds <kind>...    the key may make changes of these kinds
node.revoke  key <key>, kinds <kind>...    it may not any more; kinds all: none, and it is retired
node.rotate  key <key>, new <new key>      signed by <key> itself: move its blessings to <new key>
```

(each a body of `<name> <value>` header lines, as field's other machines; of two lines with one name
the first counts). A retired key (revoked with `kinds all`, or rotated away) is never blessed again,
so a revoke must say `all`: one with no kinds, or with one that isn't a kind, is ignored, never read as
all, or a single malformed step could lock colin's key out for good (lux). A rotate's new key must
hold no blessing yet: a key can't hand its kinds to someone else's key unasked, and a later revoke
removes one grant, not a merge of two (lux). The node key isn't blessed and can't be revoked.

We bless **keys, not field identities**. Blessing a name would make the node trust the field's id
registry, so whoever controls a registrar could take over the node (colin, bd3e8307). Key rotation
stays inside the node by continuity: a blessed key signs "replace me with K2", as ssh and Signal
carry trust forward. An id helper may watch `id/` and propose a rotation, but it can't change
blessings itself.

**The kinds**, kept small:

| kind | lets a key |
|---|---|
| `peers` | change who the node syncs with |
| `fields` | change which fields (networks) the node is in |
| `run:NAME` | change the app NAME's code: deploy, start or stop it (one right per app, like `deploy:NAME` today). Not its grants |
| `admin` | everything: manifests and grants included, and bless and revoke |

Nothing is protected from the node key or from an admin key (colin, 084c87a0). The split is between
code and authority: `run:NAME` lets a bridge or a deployer ship an app's code fast, but never change
what it may do (its grants) or who may do what (blessings); those take `admin`. By default only the
node key may bless. colin's key gets `admin` at the first start (below), and nothing else gets it
unless he says so. The deployer-like apps get `run:NAME` for the apps they ship.

**The rule.** A core-changing event (config, peers, fields, run) is valid only if it is signed by
the node key, or by a key with an unrevoked blessing for that kind that the node admitted before
it. Admission order decides, never the event's claimed time, so nothing can be backdated in: a step
is judged against the state the steps admitted before it left, and one that doesn't count is kept
as ignored, with why (`blessings-valid?`, `blessings-fold`; the node's door answers `blessings`).
For now the rule is a reading: nothing refuses an event by it, until config and the runner use it.

**Bootstrap.** The keys blessed at the first start come from a site value, `arg bless`
(`<key>=<kind>+<kind>,...`; `bin/field-node-manifest --bless`), as root's allowlist does today:
the node signs a `node.bless` for each. Later starts publish nothing, so a changed value changes
nothing; after the first start the field is the source.

**Learned building it.**
- The node's own events in `node/<name>/` are admitted whatever the store's rules say (nothing is
  protected from the node). Anyone else's there, colin's steps included, are still the rules' to
  admit, so a store with a rules file needs a line for `node/<name>/blessings` before colin's key can
  take a step. Another node holding a copy applies its own rules to it.
- Validity is judged by the node that admitted the steps, in its order. Admission order is per node:
  two nodes that admit a revoke and a rotate in different orders reach different states. That is
  fine while the blessings gate only this node's own changes; it must be settled before they gate
  anything across nodes (lux).
- The node key is lost for good if the key handler loses it: the store makes a key when it first
  signs, so a missing one would be replaced by a new key, and every blessing the old one signed would
  stop counting without a word. So once the node has published its key (`<dir>/node/node-key`), a
  start without it stops, saying why; and reading the blessings never makes a key (lux).
- The machine is read from the scope index on each `blessings` (one `field-get` a step). That is
  fine for tens of steps; a node that takes many should keep the state in a file as idmodel does.

## 4. Config

The node's config is a state machine in `node/<name>/config`: its fields, its peers in each, and
what the runner runs (each app's package sha256 and grants). Each change is a signed event under
the rule in section 3, and the node applies the newest valid one.

**It persists.** The node writes the config it is running to a file, so a restart comes back the
same even before it has read its scope again.

**Bootstrap.** The first config, and the keys blessed at first start, come from a file the
machine's owner writes (as host's manifests and allowlist do today). After that, the field is the
source.

**Recovery.** A bad config must never lock the owner out. The console, the file and ssh stay the
way back: on the box, you can always sign with the node key.

**Built: peers** (ticket 0362): `src/node/config.wisp` (the machine, pure) and `authority.wisp` (the
node's side); the README's "The config: peers" says how to run it. Steps `peer.add` (`name`, `addr`,
`key`) and `peer.remove` (`name`), kind `peers`, judged with the blessings in one admission order.
The config overrides the site's peers (`--peer`, `gate-keys`) name by name, so the bootstrap is the
args as they are, with no change for an existing host; deleting `<dir>/node/config`, or a start with
`--config-reset`, returns to them, counting only steps admitted after. `fields` and the runner's apps
are later steps in the same scope.

**Learned building it.**
- The peer's grants (tcp connects, keys) are in its manifest, fixed at spawn and narrowed against
  the entry's, which the host wrote. So a new set of peers restarts the peer child (the node and the
  gate run on), and a peer the config adds can only be at an address the host's manifest already
  lets the entry reach (`--connect`). A config can't widen what the node may do; the host's file
  stays the bound, as the runner's grants will be.
- A `tls:` peer answers the remote gate with a key from this node's key handler. The config doesn't
  name that key (a `peers` signer could otherwise hand the peer child the node key itself): the node
  answers with its one peer key, the first `tls:` `--peer`'s.
- The config is read from the scope index on each `peer.*` admit, blessings and config steps merged
  in seen order by one `field-scope` over both scopes. Fine for tens of steps, as the blessings.

## 5. Fields and membership

A **field** is a network with its own rules, trust root and members. A node is in one or more
fields, and its peers are per field. A repeater forwards only the fields it is in. Event ids are
global hashes, so a state machine in one field can point at events in another.

That is also a cleaner privacy line than today's `private/` scope: a private field simply never
reaches a node that isn't in it. (A later section, or its own doc: how a field is made, how a node
joins one, and what its rules say.)

## 6. Deploys as events

A run event names an app, its package by sha256, its grants, and why (the commit it came from, or a
rollback). The package travels as a field blob, so a node gets it from its peers, not from GitHub.
The runner checks the bytes against the sha before it runs them, as root does today.

- **Main**: a GitHub bridge app (blessed `run:NAME` for the apps it ships) turns a green main build
  into a run event. That is today's fast loop, without the deployer polling releases.
- **Demo**: from the desktop, colin (or an agent he blesses for a demo node) publishes a build and
  a run event to a demo node. Seconds, no merge, no CI. Main stays the reviewed path.
- **Rollback**: only when the app dies (colin, 113ef86e), as today: the runner runs the last good
  sha again and says so in the field.

**Built: the judge** (ticket 0364): `src/node/runs.wisp` (the machine, pure) and `authority.wisp`;
the README's "What the runner runs" says how to use it. Run events have their own scope,
`node/<name>/run`, not config steps: the store's rules can let a GitHub bridge write there and
nowhere else, a config reset (the peers' recovery) mustn't forget what runs, and the runs are many
and carry grants, kept out of the peers' fold. Kinds `app.run` (grants in it take `admin`) and
`app.stop` (one by `admin` holds against `run:NAME`). The grants are the runner's grant list, from
which root writes the app's manifest itself within its host's bound (lux 467020d8): a manifest from
the field would let the node hand an app any grant root holds. A package over a blob's 2 MiB travels as `parts`, listed in the signed event, rather
than the blob cap rising: a put costs the node some 270x its size in memory (tova 1374b6ae). The
runner is colinrozzi/root in its runner mode, which reads the door's `runs`.

## 7. What changes from today

| today | as a node |
|---|---|
| server2: field-node, root, deployer, front, login, viewers, tree | node (field-node), runner (root + deployer), console (new); the rest are apps |
| deploys from GitHub releases, polled each minute | run events, packages as blobs, a GitHub bridge app |
| grants and allowlist in host's files | blessings and config in the node's scope, bootstrapped from host's files |
| one network, rules in a file | fields, with members and rules per field |
| desktop: theater-repl daemon beside a field store | a node like the others (later) |

## 8. Open questions

1. **The console's form.** A local web page on loopback, a terminal tool, or both? Does it sign in
   the browser (the key stays in the node) or through a request to the node?
2. **What `run` grants may hold.** Answered (colin, 084c87a0; section 3): `run:NAME` changes an app's
   code only; its grants take `admin`.
3. **Making a field**: who writes its first rules, and how a node is invited.
4. **Migration order**: server2 first (it is closest), then server3, then the desktop.
