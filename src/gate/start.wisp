; gate/start.wisp — the gate: the node's public door (SPEC-node 10), as a child of the entry actor
; (src/entry.wisp), from its inline manifest. Field's gate-package.wisp (release-0.1), shaped: it
; links to the entry first, so it ends with it. It has no store: it reaches the node only as a
; client on loopback, after a peer has proved its key.
;   arg parent <id>          the entry actor, which it links to
;   arg me <key>             the gate's own key, which signs only its nonces; made here if missing
;   arg store <host:port>    the node's door (loopback)
;   arg listen <host:port>   the public address
;   arg dir <dir>            where it reads gate-keys ("<name> <public key hex>" per node let in) and
;                            keeps its per-connection state (<dir>/gate/), relative to the
;                            filesystem root; its manifest lets it write only <dir>/gate
; A missing arg stops the start file, so a gate never runs half-configured.
(require paths "common/paths.wisp")
(match (field-dir-set! (start-arg "dir")) ((ok d) d) ((err e) (error (string-append "arg dir: " e))))
(require gate "./gate.wisp")
(event-buffer 64)
(match (link (start-arg "parent")) ((ok x) x) ((err e) (error (string-append "the gate can't link to the entry: " e))))
(define ME (start-arg "me"))
(define STORE (start-arg "store"))
(define LISTEN (start-arg "listen"))
(match (key-public ME)
  ((ok k) k)
  ((err e) (match (key-new ME) ((ok k) k) ((err x) (error (string-append "the gate's key " ME ": " x))))))
(define on-connection (lambda (cid) (gate-connection cid)))
(define on-data (lambda (e) (gate-data ME STORE e)))
(define on-close (lambda (e) (gate-closed e)))
(gate-serve LISTEN)
