; peer/start.wisp — the peer: outbound sync to other nodes (SPEC-node 9), as a child of the entry
; actor (src/entry.wisp), from its inline manifest. Field's peer-package.wisp (release-0.1), shaped:
; it links to the entry first, so it ends with it, and follows any number of remotes, each both
; ways (<name> remote -> local, <name>-push local -> remote), by subscription. It never writes a
; store: it reaches both nodes as a client. Its state (cursors, refusals, pending blobs) is under
; <dir>/peers/.
;   arg parent <id>          the entry actor, which it links to
;   arg peers <list>         name=addr,name=addr: addr is host:port, or tls:<name>:<host>:<port>:<key>
;                            through the remote's gate, <key> the key that gate challenges
;   arg local <host:port>    the local node's door (loopback)
;   arg dir <dir>            where its state is kept, relative to the filesystem root
; A missing arg stops the start file, so a peer never runs half-configured.
(require paths "common/paths.wisp")
(match (field-dir-set! (start-arg "dir")) ((ok d) d) ((err e) (error (string-append "arg dir: " e))))
(require peer "./peer.wisp")
(require list "std/list.wisp")   ; map, fold
(event-buffer 64)
(match (link (start-arg "parent")) ((ok x) x) ((err e) (error (string-append "the peer can't link to the entry: " e))))
(fs-mkdir (field-dir))
(fs-mkdir (fpath "peers"))
(define LOCAL (start-arg "local"))

(define split-on (lambda (s b i acc)
  (let (j (string-index s b i))
    (let (end (if (< j 0) (string-len s) j))
      (let (acc2 (if (< i end) (list-push acc (substring s i end)) acc))
        (if (< j 0) acc2 (split-on s b (+ j 1) acc2)))))))
(define each (lambda (f xs) (if (null? xs) 0 (begin (f (car xs)) (each f (cdr xs))))))
(define has-prefix (lambda (s p)
  (and (<= (string-len p) (string-len s)) (string=? (substring s 0 (string-len p)) p))))
(define ends-with? (lambda (s x)
  (and (<= (string-len x) (string-len s)) (string=? (substring s (- (string-len s) (string-len x)) (string-len s)) x))))
(define after-colon (lambda (s i)
  (if (< i 0) s (if (= (string-ref s i) 58) (substring s (+ i 1) (string-len s)) (after-colon s (- i 1))))))

; REMOTES: (name addr) per remote, from arg peers; a name is a-z 0-9 . _ - (it names files)
(define name-char? (lambda (c)
  (or (and (>= c 97) (<= c 122)) (and (>= c 48) (<= c 57)) (= c 46) (= c 95) (= c 45))))
(define name-ok? (lambda (s i)
  (if (>= i (string-len s)) (< 0 i) (if (name-char? (string-ref s i)) (name-ok? s (+ i 1)) false))))
(define parse-remote (lambda (item)
  (let (eq (string-index item (string-ref "=" 0) 0))
    (if (< eq 1) (error (string-append "arg peers: not name=addr: " item))
      (let (name (substring item 0 eq))
        (if (not (name-ok? name 0)) (error (string-append "arg peers: not a peer name: " name))
          ; <name>-push is the push direction's: a remote named so would share its files (ilse)
          (if (ends-with? name "-push") (error (string-append "arg peers: a name may not end in -push: " name))
            (list name (substring item (+ eq 1) (string-len item))))))))))
(define REMOTES (map parse-remote (split-on (start-arg "peers") (string-ref "," 0) 0 (list))))
(if (null? REMOTES) (error "arg peers: no peers") 0)

; Through a gate (a tls: remote), the peer's key: made here if it doesn't exist yet (the key handler
; never replaces one), and its public half logged and kept in <dir>/<key>.pub, so it can go onto the
; remote's gate-keys without anyone reading the key directory.
(define gate-key (lambda (addr)
  (if (has-prefix addr "tls:") (after-colon addr (- (string-len addr) 1)) "")))
(define publish-key (lambda (k)
  (if (string=? k "") 0
    (match (match (key-public k) ((ok p) (ok p)) ((err e) (key-new k)))
      ((ok p) (begin (fs-write (fpath (string-append k ".pub")) (string-append k " " p "\n"))
                     (log (string-append "field-peer: key " k " public " p))))
      ((err x) (log (string-append "field-peer: no key " k ": " x)))))))
(each (lambda (r) (publish-key (gate-key (list-get r 1)))) REMOTES)

; Each direction's tick result is logged when it changes, and any reason its stream stops, so a host
; with no REPL shows in its journal what the peer is doing: labels and ids only, never an event's text
(define SAID (hash-map))
(define say (lambda (name r)
  (begin
    (if (string=? (match (map-get SAID name) ((some x) x) ((none) "")) r) 0
      (begin (map-set! SAID name r)
             (log (string-append "field-peer: " name ": " (if (< 200 (string-len r)) (substring r 0 200) r)))))
    r)))
(define stopped? (lambda (r) (if (or (string=? r "following") (string=? r "other")) false true)))
; the directions: (name from to), remote -> local as <name>, local -> remote as <name>-push
(define DIRS
  (fold (lambda (acc r)
           (list-push (list-push acc (list (list-get r 0) (list-get r 1) LOCAL))
                      (list (string-append (list-get r 0) "-push") LOCAL (list-get r 1))))
         (list) REMOTES))
(define follow (lambda (d)
  (let (name (list-get d 0))
    (let (r (peer-follow-tick name (list-get d 1) (list-get d 2) (list)))
      (begin (if (= (peer-blobs-fast? name) 1) (set-interval (string-append "blobs " name) 3000)
               (clear-interval (string-append "blobs " name)))
             (say name r))))))
; an event on a connection: the direction whose connection it is takes it ("other": not its own).
; An event that came on the stream leaves its blobs pending (peer.wisp fol-admit), and only a tick
; fetches them, so a direction with any pending starts its blob tick now, not at the next minute
; (field's peer-package waits for that minute: the blob lags its event by up to 60 s)
(define pending? (lambda (name)
  (match (fs-read-text (fpath (string-append "peers/" name ".blobs"))) ((ok t) (< 0 (string-len t))) ((err e) false))))
(define dispatch (lambda (f ds e)
  (if (null? ds) "other"
    (let (name (list-get (car ds) 0))
      (let (r (f name e))
        (if (string=? r "other") (dispatch f (cdr ds) e)
          (begin
            (if (pending? name) (set-interval (string-append "blobs " name) 3000) 0)
            (if (stopped? r) (say name (string-append "stream stopped: " r)) r))))))))
(define on-data (lambda (e) (dispatch peer-follow-data DIRS e)))
(define on-close (lambda (e) (dispatch peer-follow-closed DIRS e)))
(define find-dir (lambda (name ds)
  (if (null? ds) (list) (if (string=? (list-get (car ds) 0) name) (car ds) (find-dir name (cdr ds))))))
(define on-tick (lambda (t)
  (if (has-prefix t "blobs ")
    (let (d (find-dir (substring t 6 (string-len t)) DIRS)) (if (null? d) "other" (follow d)))
    ; "soon" ticks every 3 s until every direction follows (a node or a gate that wasn't listening
    ; yet when the peer started, as when the entry starts the parts together), then only "follow"
    (let (rs (map follow DIRS))
      (begin
        (if (and (string=? t "soon") (all-following? rs)) (clear-interval "soon") 0)
        "ticked")))))
(define all-following? (lambda (rs)
  (if (null? rs) true
    (if (or (has-prefix (car rs) "following") (has-prefix (car rs) "subscribed")) (all-following? (cdr rs)) false))))
; a receive that hears nothing for 20 s gives up, so a half-open connection can't hold the peer
(tcp-set-read-timeout 20000)
(each (lambda (d) (say (list-get d 0) (peer-follow (list-get d 0) (list-get d 1) (list-get d 2) (list)))) DIRS)
(set-interval "soon" 3000)
(set-interval "follow" 60000)
