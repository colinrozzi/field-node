; node/start.wisp — the node: the store and its seen chain (SPEC-node 2-8), as a child of the entry
; actor (src/entry.wisp), from its inline manifest. Field's node.wisp (release-0.1), shaped: it links
; to the entry first, so it ends with it, and tells it once it serves.
;   arg parent <id>          the entry actor, which it links to and reports to
;   arg store <name>         the store's name, and the key its seen events are signed with
;   arg dir <dir>            its directory, relative to the filesystem root (paths.wisp)
;   arg listen <host:port>   its door's address (loopback; a gate relays to it)
;   arg package <ref>        this package, which its door and forwarders run too
;   arg public <host:port|-> its read-only door for the scopes in <dir>/public-scopes (loopback)
;   arg reader <host:port|-> its read-only door for every scope but private/ (loopback)
;   arg bless <list|->       the keys blessed at the first start, <key>=<kind>+<kind>,... (authority.wisp)
;   arg config-reset <0|1>   1: the config is the site's again, counting only steps admitted from now
; Before it says it serves, it sends the entry its config ("node config ...", authority.wisp), and
; again each time a step changes it.
; Its doors and forwarders are its own children, spawned from inline manifests (server.wisp).
(require paths "common/paths.wisp")
(match (field-dir-set! (start-arg "dir")) ((ok d) d) ((err e) (error (string-append "arg dir: " e))))
(require server "./server.wisp")
(require authority "./authority.wisp")
(event-buffer 64)
(define PARENT (start-arg "parent"))
(match (link PARENT) ((ok x) x) ((err e) (error (string-append "the node can't link to the entry: " e))))
(define on-request (lambda (e) (field-request e)))
(define on-message (lambda (e) (field-node-message e)))
(define on-tick (lambda (n) (field-tick n)))
; a node key lost after the first start stops the node, before the store signs and makes a new one
; (logged too: an actor's error reaches its entry only as "ended (error)")
(match (node-key-check (start-arg "store")) ((ok x) x)
  ((err e) (begin (log (string-append "field-node: the node's authority: " e)) (error (string-append "the node's authority: " e)))))
(match (field-package-serve (start-arg "store") (start-arg "listen") (start-arg "package") "node")
  ((ok door)
    (match (node-authority-start (start-arg "store") (start-arg "bless"))
      ((err e) (begin (log (string-append "field-node: the node's authority: " e)) (error (string-append "the node's authority: " e))))
      ((ok k)
        (begin
          (node-config-start (start-arg "store") PARENT (string=? (start-arg "config-reset") "1"))
          (match (field-read-doors (start-arg "public") (start-arg "reader") (start-arg "package") "node")
            ((ok x) (msg-send PARENT (string-append "node serving " door)))
            ((err e) (error (string-append "the node can't serve its read doors: " e))))))))
  ((err e) (error (string-append "the node can't serve: " e))))
