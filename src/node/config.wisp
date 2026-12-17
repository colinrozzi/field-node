; config.wisp — the node's config (docs/NODE.md 4), peers first: who the node syncs with. Pure: no
; filesystem, no crypto, no clock; std/list and std/str only, so the node, a console and the tests
; read the machine one way. It is judged as the blessings are (blessings.wisp), in one order with them.
;
; The machine is the events in scope node/<name>/config, each signed (the store checked the signature
; at admit), with the blessings' steps in node/<name>/blessings, in the order this node admitted them:
;   kind peer.add     body "name <name>\naddr <addr>\nkey <hex|->\n"   follow <name> at addr, and
;                                                                  let it in at the gate with key
;   kind peer.remove  body "name <name>\n"                         follow it no more, nor let it in
; A body's headers are as the blessings' ("<name> <value>" lines up to the first empty line; of two
; lines with one name, the first counts). <name> is a-z 0-9 . _ -, 1-64, not ending in -push (the
; peer's push direction's files). <addr> is <host>:<port> (plain TCP) or tls:<sni>:<host>:<port>
; (TLS through that node's gate, answering its challenge with this node's peer key), a host and an
; sni a-z 0-9 . -, 1-253, a port 1-65535. <key> is the public key that peer's own peer proves
; itself with at this node's gate, or - for none (it isn't let in).
;
; A step counts only if its signer may change peers when it is admitted (blessings-allows? kind
; peers: the node key, a key blessed peers, or admin): admission order, never claimed time. A step
; that doesn't count is kept as ignored, with why. A later kind (fields) adds its own steps here.
;
; The config overrides the site's peers name by name (the entry applies it, src/entry.wisp): with no
; step counted the node runs its args; peer.add adds or replaces one name, peer.remove drops one, an
; args peer too. Only steps admitted after entry <after> of the scope index count: a reset (the file
; deleted, or arg config-reset) sets <after> to the end, so the config is the args again.
;
;   (config-new)                       -> no peer changed
;   (config-step st bst step)          -> (list st2 why): one config step against the blessings
;                                         state bst, why "" when it counted
;   (config-fold node-key steps after) -> (list st bst judged): blessings and config steps merged in
;                                         admission order; judged is (id why) a config step after
;                                         <after>, in order
;   (config-peers st)                  -> (name addr key) a peer added, (name) one removed, in the order
;                                         each name was first changed
;   (config-text st after)             -> "after <n>\n", then "peer <name> <addr> <key>\n" an added
;                                         peer and "removed <name>\n" a removed one: the node's file
;   (config-after text)                -> the file's <after>, or -1 if it has none
;   (config-peer-name? s) (config-addr? s)
; A step is (list id author kind body which seq): the event's id, its author's key, its kind, its
; body, "blessings" or "config" (its scope), and its entry in the scope index.
(module config
  (provide config-new config-step config-fold config-peers config-text config-after
           config-peer-name? config-addr?)
  (require blessings "./blessings.wisp")
  (require list "std/list.wisp")
  (require str "std/str.wisp")

  ; ── strings ─────────────────────────────────────────────────────────────
  (define code (lambda (s i) (s32 (string-ref s i))))
  (define every-char (lambda (s pred i)
    (if (= i (string-len s)) true (if (pred (code s i)) (every-char s pred (+ i 1)) false))))
  (define hex-char? (lambda (c) (or (and (<= 48 c) (<= c 57)) (and (<= 97 c) (<= c 102)))))
  (define digit? (lambda (c) (and (<= 48 c) (<= c 57))))
  (define name-char? (lambda (c) (or (and (<= 97 c) (<= c 122)) (digit? c) (= c 46) (= c 95) (= c 45))))
  (define host-char? (lambda (c) (or (and (<= 97 c) (<= c 122)) (digit? c) (= c 46) (= c 45))))
  (define key? (lambda (s) (and (= (string-len s) 64) (every-char s hex-char? 0))))
  (define nonempty (lambda (xs) (filter (lambda (x) (< 0 (string-len x))) xs)))
  (define digits-from (lambda (s i acc) (if (= i (string-len s)) acc (digits-from s (+ i 1) (+ (* acc 10) (- (code s i) 48))))))
  (define num->str (lambda (n)
    (if (< n 10) (substring "0123456789" n (+ n 1)) (string-append (num->str (/ n 10)) (num->str (- n (* 10 (/ n 10))))))))

  ; a body's headers: "<name> <value>" lines up to the first empty one; the first of a name counts
  (define head-lines (lambda (body)
    (let (j (string-index body "\n\n" 0))
      (split (if (< j 0) body (substring body 0 j)) "\n"))))
  (define hdr (lambda (body name)
    (let (p (string-append name " "))
      (fold (lambda (acc l) (if (and (string=? acc "") (= (starts-with l p) 1)) (substring l (string-len p) (string-len l)) acc))
            "" (head-lines body)))))

  ; ── names and addresses ─────────────────────────────────────────────────
  (define ends-with? (lambda (s x)
    (and (<= (string-len x) (string-len s)) (string=? (substring s (- (string-len s) (string-len x)) (string-len s)) x))))
  (define config-peer-name? (lambda (s)
    (and (< 0 (string-len s)) (<= (string-len s) 64) (every-char s name-char? 0) (not (ends-with? s "-push")))))
  (define host? (lambda (s) (and (< 0 (string-len s)) (<= (string-len s) 253) (every-char s host-char? 0))))
  ; 1-65535, as digits (no sign, no leading 0)
  (define port? (lambda (s)
    (and (< 0 (string-len s)) (<= (string-len s) 5) (every-char s digit? 0) (not (= (code s 0) 48))
         (<= (digits-from s 0 0) 65535))))
  ; host:port, or tls:sni:host:port
  (define config-addr? (lambda (s)
    (let (ws (split s ":"))
      (if (= (list-len ws) 2) (and (host? (list-get ws 0)) (port? (list-get ws 1)))
        (if (= (list-len ws) 4)
          (and (string=? (list-get ws 0) "tls") (host? (list-get ws 1)) (host? (list-get ws 2)) (port? (list-get ws 3)))
          false)))))

  ; ── the state ───────────────────────────────────────────────────────────
  ; (name addr key) an added peer, (name) a removed one, in the order each name was first changed
  (define config-new (lambda () (list)))
  (define config-peers (lambda (st) st))
  (define put (lambda (st entry)
    (let (name (car entry))
      (if (null? (filter (lambda (e) (string=? (car e) name)) st)) (list-push st entry)
        (map (lambda (e) (if (string=? (car e) name) entry e)) st)))))

  ; ── steps ───────────────────────────────────────────────────────────────
  (define add (lambda (st body)
    (let (name (hdr body "name"))
      (let (addr (hdr body "addr"))
        (let (key (hdr body "key"))
          (if (not (config-peer-name? name)) (list st "name is not a peer name (a-z 0-9 . _ -, not ending -push)")
          (if (not (config-addr? addr)) (list st "addr is not host:port or tls:<sni>:<host>:<port>")
          (if (not (or (string=? key "-") (key? key))) (list st "key is not 64 hex or -")
            (list (put st (list name addr key)) "")))))))))
  (define remove (lambda (st body)
    (let (name (hdr body "name"))
      (if (not (config-peer-name? name)) (list st "name is not a peer name (a-z 0-9 . _ -, not ending -push)")
        (list (put st (list name)) "")))))
  (define config-step (lambda (st bst step)
    (let (author (list-get step 1))
      (let (kind (list-get step 2))
        (let (body (list-get step 3))
          (if (not (or (string=? kind "peer.add") (string=? kind "peer.remove"))) (list st (string-append "not a step: " kind))
            (if (not (blessings-allows? bst author "peers")) (list st "the signer may not change peers (the node key, peers or admin)")
              (if (string=? kind "peer.add") (add st body) (remove st body)))))))))
  (define config-fold (lambda (node-key steps after)
    (fold (lambda (acc step)
            (let (st (list-get acc 0))
              (let (bst (list-get acc 1))
                (if (string=? (list-get step 4) "blessings")
                  (list st (car (blessings-step bst step)) (list-get acc 2))
                  (if (<= (list-get step 5) after) acc
                    (let (r (config-step st bst step))
                      (list (car r) bst (list-push (list-get acc 2) (list (car step) (list-get r 1))))))))))
          (list (config-new) (blessings-new node-key) (list)) steps)))

  (define config-text (lambda (st after)
    (fold (lambda (acc e)
            (string-append acc (if (= (list-len e) 3)
                                 (string-append "peer " (car e) " " (list-get e 1) " " (list-get e 2) "\n")
                                 (string-append "removed " (car e) "\n"))))
          (string-append "after " (num->str after) "\n") st)))
  (define config-after (lambda (text)
    (let (l (let (j (string-index text "\n" 0)) (if (< j 0) text (substring text 0 j))))
      (if (= (starts-with l "after ") 1)
        (let (n (substring l 6 (string-len l)))
          (if (and (< 0 (string-len n)) (<= (string-len n) 9) (every-char n digit? 0)) (digits-from n 0 0) -1))
        -1))))
)
