; entry.wisp — the field node's entry actor: the package's start file, which a Theater runtime starts
; with site values only (package/field-node.toml), and which starts the node's three parts as its
; children, each from an inline manifest of this same package with only what that part needs:
;   node  the store and its seen chain, behind its door on a loopback address (src/node/)
;   peer  outbound sync to other nodes, both ways, as a client of both (src/peer/)
;   gate  the public TLS door with the key challenge, relaying to the node (src/gate/)
; The split is least privilege and failure isolation: the gate can't write the store, a stuck peer
; doesn't stop the node, and each part has its own step budget and restarts. The entry holds the
; union of the children's grants (an actor grants only what it holds) and uses none of them itself
; but the runtime (to spawn them), lifecycle (to watch them) and messages from them.
;
; Each child links to the entry (lifecycle monitor = true), so it stops when the entry stops; the
; entry monitors each child and starts it again when it ends, after a delay that doubles from 2 s to
; 5 minutes while it keeps ending within a minute of its start.
;
; Site values (initial_state lines "arg <key> <value>"; package/field-node.toml):
;   arg root <path>          the filesystem handler's path, which the children's handlers name too
;   arg dir <dir>            the node's directory under it, no leading /: node/, peer/, gate/ inside
;   arg package <ref>        where the host put this package, which the children run
;   arg parts <list>         which parts run, comma-separated: node,peer,gate (the desktop: node,peer)
;   arg name <key>           the node's name, and the key its seen chain is signed with
;   arg listen <host:port>   the node's door (loopback)
;   arg public <addr|->      the node's read-only door for the scopes in <dir>/node/public-scopes
;                            (127.0.0.1:<port>, or - for none; host 0348)
;   arg reader <addr|->      the node's read-only door for every scope but private/ (the same)
;   arg bless <list|->       the keys the node blesses at its first start: <key>=<kind>+<kind>,...
;                            (kinds peers, fields, run:NAME, admin; docs/NODE.md 3), or - for none
; with peer:
;   arg peers <list>         name=addr,...: addr host:port, or tls:<sni>:<host>:<port>:<key> through
;                            that node's gate, <key> the key this peer answers its challenge with
;   arg ca-cert <path|->     the CA the gates' certificates are checked against; - for the web roots
; with gate:
;   arg gate <host:port>     the gate's public address
;   arg gate-key <key>       the gate's key, which signs only its nonces
;   arg cert <path>          the TLS certificate and key (theater wants a child's to be its spawner's)
;   arg tls-key <path>
; A missing or malformed value stops the start file: the node never runs half-configured.
(require list "std/list.wisp")   ; map, fold
(event-buffer 64)

(define split-on (lambda (s b i acc)
  (let (j (string-index s b i))
    (let (end (if (< j 0) (string-len s) j))
      (let (acc2 (if (< i end) (list-push acc (substring s i end)) acc))
        (if (< j 0) acc2 (split-on s b (+ j 1) acc2)))))))
(define commas (lambda (s) (split-on s (string-ref "," 0) 0 (list))))
(define colons (lambda (s) (split-on s (string-ref ":" 0) 0 (list))))
(define has-prefix (lambda (s p)
  (and (<= (string-len p) (string-len s)) (string=? (substring s 0 (string-len p)) p))))
(define has (lambda (x xs) (if (null? xs) false (if (string=? x (car xs)) true (has x (cdr xs))))))
(define each (lambda (f xs) (if (null? xs) 0 (begin (f (car xs)) (each f (cdr xs))))))
(define join (lambda (xs sep)
  (if (null? xs) "" (fold (lambda (acc x) (string-append acc sep x)) (car xs) (cdr xs)))))
(define quoted (lambda (xs) (string-append "[" (join (map (lambda (x) (string-append "\"" x "\"")) xs) ", ") "]")))
(define num->str (lambda (n)
  (if (< n 10) (substring "0123456789" n (+ n 1))
    (string-append (num->str (/ n 10)) (num->str (- n (* 10 (/ n 10))))))))

; a site value must be one word of printable ASCII with no quote or backslash, so it can't break
; out of the TOML strings it is written into
(define safe-char? (lambda (c) (and (< 32 c) (< c 127) (not (= c 34)) (not (= c 92)))))
(define safe? (lambda (s i)
  (if (>= i (string-len s)) (< 0 i) (if (safe-char? (string-ref s i)) (safe? s (+ i 1)) false))))
(define site (lambda (k)
  (let (v (start-arg k))
    (if (safe? v 0) v (error (string-append "arg " k ": not one safe word: " v))))))

(define ROOT (site "root"))
(define DIR (site "dir"))
(define PACKAGE (site "package"))
(define PARTS (commas (site "parts")))
(each (lambda (p) (if (has p (list "node" "peer" "gate")) 0 (error (string-append "arg parts: no part " p)))) PARTS)
(define runs? (lambda (p) (has p PARTS)))
(define NAME (site "name"))
(define LISTEN (site "listen"))
; a read-only door's address: 127.0.0.1:<port>, never the door's own, or - for none
(define digits? (lambda (s i) (if (>= i (string-len s)) (< 0 i) (if (and (<= 48 (string-ref s i)) (<= (string-ref s i) 57)) (digits? s (+ i 1)) false))))
(define read-door (lambda (k)
  (let (v (site k))
    (if (or (string=? v "-") (and (has-prefix v "127.0.0.1:") (and (digits? (substring v 10 (string-len v)) 0) (not (string=? v LISTEN))))) v
      (error (string-append "arg " k ": 127.0.0.1:<port> other than the door's, or -: " v))))))
(define PUBLIC (if (runs? "node") (read-door "public") "-"))
(define READER (if (runs? "node") (read-door "reader") "-"))
(if (and (not (string=? PUBLIC "-")) (string=? PUBLIC READER)) (error "arg public and arg reader: one address each") 0)
(define DOORS (fold (lambda (acc a) (if (string=? a "-") acc (list-push acc a))) (list LISTEN) (list PUBLIC READER)))
(define BLESS (if (runs? "node") (site "bless") "-"))
(define PEERS (if (runs? "peer") (commas (site "peers")) (list)))
; a peer's addr: host:port, or tls:<sni>:<host>:<port>:<key> -> (connect-address key-or-"")
(define peer-addr (lambda (item)
  (let (eq (string-index item (string-ref "=" 0) 0))
    (if (< eq 1) (error (string-append "arg peers: not name=addr: " item))
      (let (addr (substring item (+ eq 1) (string-len item)))
        (if (has-prefix addr "tls:")
          (let (ws (colons addr))
            (if (= (list-len ws) 5)
              (list (string-append (list-get ws 2) ":" (list-get ws 3)) (list-get ws 4))
              (error (string-append "arg peers: not tls:<sni>:<host>:<port>:<key>: " addr))))
          (list addr "")))))))
(define PEER-ADDRS (map peer-addr PEERS))
(define PEER-CONNECT (map (lambda (a) (list-get a 0)) PEER-ADDRS))
(define PEER-KEYS (fold (lambda (acc a) (if (string=? (list-get a 1) "") acc (list-push acc (list-get a 1)))) (list) PEER-ADDRS))
(define CA-CERT (if (runs? "peer") (site "ca-cert") "-"))
(define GATE (if (runs? "gate") (site "gate") ""))
(define GATE-KEY (if (runs? "gate") (site "gate-key") ""))
(define CERT (if (runs? "gate") (site "cert") ""))
(define TLS-KEY (if (runs? "gate") (site "tls-key") ""))

; ── the children's manifests ────────────────────────────────────────────
; Every handler the package imports is stated in each, narrowed to the part's need: a child
; without a block keeps its spawner's grant. The file policy roots each at ROOT, as the entry is,
; and limits it to its own directory (theater narrows a child's paths against its spawner's).
(define head (lambda (part start args)
  (string-append
    "name = \"field-node-" part "\"\nversion = \"0.1.0\"\npackage = \"" PACKAGE "\"\n"
    "initial_state = \"start " start "\\narg parent " (self)
    (fold (lambda (acc kv) (string-append acc "\\narg " (list-get kv 0) " " (list-get kv 1))) "" args) "\"\n"
    "[[handler]]\ntype = \"self\"\n"
    "[[handler]]\ntype = \"timer\"\n"
    "[[handler]]\ntype = \"filesystem\"\npath = \"" ROOT "\"\n"
    ; its link to the entry needs the lifecycle gate open
    "[[handler]]\ntype = \"lifecycle\"\nmonitor = true\n")))
(define files (lambda (dir writes)
  (string-append
    "[permission_policy.file_system]\ntype = \"restrict\"\n"
    "config = { read = true, write = true, execute = false, allowed_paths = [\"/" dir "\"], write_paths = [\"/" writes "\"] }\n")))
(define no-process "[[handler]]\ntype = \"process\"\nallowed_programs = []\nmax_processes = 0\n")
(define no-runtime "[permission_policy.runtime]\ntype = \"disallow\"\n")

; the node: its store's directory, its doors' listens, its own key; runtime for its doors and
; forwarders only; df, which the store runs before keeping a blob; random, its doors' tokens
(define node-manifest (lambda ()
  (let (dir (string-append DIR "/node"))
    (string-append
      (head "node" "node/start.wisp"
        (list (list "store" NAME) (list "dir" dir) (list "listen" LISTEN) (list "package" PACKAGE)
              (list "public" PUBLIC) (list "reader" READER) (list "bless" BLESS)))
      "[[handler]]\ntype = \"message-server\"\nsenders = [\"children\"]\n"
      "[[handler]]\ntype = \"runtime\"\n"
      "[[handler]]\ntype = \"tcp\"\nallowed_listen = " (quoted DOORS) "\nallowed_connect = []\n"
      "[[handler]]\ntype = \"process\"\nallowed_programs = [\"df\"]\nmax_processes = 2\n"
      "[[handler]]\ntype = \"keys\"\nkeys = " (quoted (list NAME)) "\n"
      "[[handler]]\ntype = \"random\"\n"
      (files dir dir)
      "[permission_policy.runtime]\ntype = \"restrict\"\nconfig = { inspect = false, mutate = false, children = true }\n"))))

; the peer: tcp to the node and the remotes' gates only, never a listen, the gates' certificates
; verified; the keys it answers their challenges with; no store, no process, no runtime
(define peer-manifest (lambda ()
  (let (dir (string-append DIR "/peer"))
    (string-append
      (head "peer" "peer/start.wisp"
        (list (list "peers" (join PEERS ",")) (list "local" LISTEN) (list "dir" dir)))
      "[[handler]]\ntype = \"message-server\"\nsenders = []\n"
      "[[handler]]\ntype = \"tcp\"\nallowed_listen = []\nallowed_connect = " (quoted (list-push PEER-CONNECT LISTEN)) "\n"
      "client_tls = { enabled = true, skip_verify = false, auto_handshake = false"
        (if (string=? CA-CERT "-") "" (string-append ", ca_cert = \"" CA-CERT "\"")) " }\n"
      no-process
      "[[handler]]\ntype = \"keys\"\nkeys = " (quoted PEER-KEYS) "\n"
      (files dir dir)
      no-runtime))))

; the gate: tls on its public address, connect to the node only; its own key; it reads gate-keys
; in its directory (the host's, read-only to it) and writes only its state, <dir>/gate
(define gate-manifest (lambda ()
  (let (dir (string-append DIR "/gate"))
    (string-append
      (head "gate" "gate/start.wisp"
        (list (list "me" GATE-KEY) (list "store" LISTEN) (list "listen" GATE) (list "dir" dir)))
      "[[handler]]\ntype = \"message-server\"\nsenders = []\n"
      "[[handler]]\ntype = \"tcp\"\nallowed_listen = " (quoted (list GATE)) "\nallowed_connect = " (quoted (list LISTEN)) "\n"
      "server_tls = { enabled = true, cert = \"" CERT "\", key = \"" TLS-KEY "\", auto_handshake = false }\n"
      no-process
      "[[handler]]\ntype = \"keys\"\nkeys = " (quoted (list GATE-KEY)) "\n"
      (files dir (string-append dir "/gate"))
      no-runtime))))

(define manifest (lambda (part)
  (if (string=? part "node") (node-manifest) (if (string=? part "peer") (peer-manifest) (gate-manifest)))))

; ── starting and watching the children ──────────────────────────────────
; KIDS: part -> (actor started-ms delay-ms); BY: actor -> part
(define KIDS (hash-map))
(define BY (hash-map))
(define kid (lambda (part) (match (map-get KIDS part) ((some k) k) ((none) (list "" 0u64 0)))))
(define start (lambda (part)
  (let (k (kid part))
    (match (spawn-actor (string-append "inline:" (manifest part)))
      ((err e) (begin (log (string-append "field-node: can't start the " part ": " e)) (later part) e))
      ((ok a)
        (begin
          (map-set! KIDS part (list a (now) (list-get k 2)))
          (map-set! BY a part)
          (match (monitor a)
            ((ok x) (log (string-append "field-node: started the " part " " a)))
            ((err e) (log (string-append "field-node: started the " part " " a ", but can't watch it: " e))))
          a))))))
; again after its delay: 2 s, doubling to 5 minutes while it ends within a minute of its start
(define later (lambda (part)
  (let (k (kid part))
    (let (d (if (< 60000u64 (- (now) (list-get k 1))) 2000
              (if (= (list-get k 2) 0) 2000 (if (< 150000 (list-get k 2)) 300000 (* 2 (list-get k 2))))))
      (begin
        (map-set! KIDS part (list "" (list-get k 1) d))
        (set-interval (string-append "start " part) d)
        (string-append "the " part " again in " (num->str (/ d 1000)) " s"))))))
; the node first; the peer and the gate once it serves (they reach it as clients and retry anyway)
(define on-message (lambda (e)
  (let (m (bytes->string (car e)))
    (if (and (has-prefix m "node serving ") (runs? "node"))
      (begin
        (if (and (runs? "peer") (string=? (list-get (kid "peer") 0) "")) (start "peer") 0)
        (if (and (runs? "gate") (string=? (list-get (kid "gate") 0) "")) (start "gate") 0)
        m)
      m))))
(define on-tick (lambda (t)
  (if (has-prefix t "start ")
    (let (part (substring t 6 (string-len t)))
      (begin (clear-interval t) (start part)))
    "other")))
; a monitored child's event, (subject type) (wisp v0.1.87; "terminated" when it ends, killed too):
; if it ended, start it again
(define on-actor-event (lambda (e)
  (let (a (list-get e 0))
    (match (map-get BY a)
      ((none) "other")
      ((some part)
        (let (ty (list-get e 1))
          (if (or (string=? ty "terminated") (string=? ty "stopped") (string=? ty "error") (string=? ty "failed"))
            (begin
              (map-delete! BY a)
              (if (string=? (list-get (kid part) 0) a)
                (string-append "the " part " ended (" ty "): " (later part))
                "an old child ended"))
            ty)))))))
(msg-register)
(if (runs? "node") (start "node")
  (each start PARTS))
