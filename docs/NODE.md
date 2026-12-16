# NODE.md: what a node is (draft)

A design draft, from colin and tova's conversation of 12-15/16 (refs `server2-rethink`, and the
messages 4d6cb53d to ace38d8e in chat/main). Nothing here is built yet. Read it as a proposal to
mark up.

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

**The node key.** Each node makes its own key at its first start, in its key handler, and never
lets it out. It is the root of the node's authority.

**Blessings.** The node keeps a state machine of blessings in its own scope
(`node/<name>/blessings`), each step signed by the node key or by a key blessed to bless:

```
bless   <key> <kind>...     the key may make changes of these kinds
revoke  <key> [<kind>...]   it may not any more (all kinds if none named)
rotate  <key> <new key>     signed by <key> itself: move its blessings to <new key>
```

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
| `run:NAME` | deploy, start or stop the app NAME (one right per app, like `deploy:NAME` today) |
| `bless` | bless and revoke |

By default only the node key holds `bless`. colin would bless his own key with `bless` too, and
nothing else gets it unless he says so. The deployer-like apps get `run:NAME` for the apps they
ship, never `bless`.

**The rule.** A core-changing event (config, peers, fields, run) is valid only if it is signed by
the node key, or by a key with an unrevoked blessing for that kind that the node admitted before
it. Admission order decides, never the event's claimed time, so nothing can be backdated in.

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
2. **What `run` grants may hold.** Should a run event be able to grant anything the runner holds,
   or only from a reviewed list (host's manifests today), so that a blessed `run:NAME` can change
   the code but not the grants? Today's split (code fast, grants reviewed) would say the latter.
3. **Making a field**: who writes its first rules, and how a node is invited.
4. **Migration order**: server2 first (it is closest), then server3, then the desktop.
