; server.wisp — the node's requests (SPEC-node 8), answered for its door (door.wisp), which frames
; them on TCP and passes each whole one here (field-request). Only ever serves: nothing here blocks,
; so two nodes can't deadlock waiting on each other. Following another node is the peer's job.
; field-node is package-only: field's file mode and the node on TCP itself are gone (docs/FIELD.md).
;
; A request is a line, plus a body for admit:
;   head                               -> the newest seen event's id ("" if none)
;   follow <after|-> <scope|-> <kind|-> -> "<cursor|-> <more>\n" then one
;                                         "<id> <scope> <kind>\n" per entry
;   get <id>                           -> "sig <hex>\n" then the canonical text
;   pull <after|->                     -> "<cursor|-> <more>\n" then, for each
;                                         event in up to PULL-PAGE seen events
;                                         that this store shares, "<id> <scope>
;                                         <kind> <len>\n" and its file (as get);
;                                         the cursor moves past unshared ones
;   admit <sig> <len>\n<text>          -> the event's id
;   blob <sha256>                      -> the blob's bytes (SPEC-node 7.1):
;                                         anyone who can reach this store and
;                                         knows the hash can read it
;   has-blob <sha256>                  -> "1" if this store has the blob, else "0"
;   scope <keys|-> <after|-> <kind|->  -> "<cursor> <more> <at|->\n" then one
;                                         "<seq> <id> <scope> <kind>\n" per seen
;                                         entry under any of keys (up to 8, comma
;                                         separated: a scope, or a prefix ending
;                                         in /; - for all), from the scope index
;                                         (store.wisp, 0159), not the seen chain;
;                                         at: when more is 0, the seen event the
;                                         read ends at, to go on with pull
;   scope-pull <keys|-> <after|-> <kind|->  -> the same head, then records as
;                                         pull's ("<id> <scope> <kind> <len>\n"
;                                         and the file), up to PULL-PAGE: a
;                                         snapshot of a few scopes (live.wisp)
;   put-blob <sha256> <len>\n<bytes>   -> the sha256, once the blob is kept: only
;                                         bytes that hash to the name, at most
;                                         MAX-BLOB, while the disk has MIN-FREE
;                                         left (ticket 0137: how a blob reaches
;                                         a store its writer can't write to)
;   blessings                          -> the blessings machine now (authority.wisp):
;                                         "node <key>\n", "<key> <kind>...\n" a blessed key,
;                                         "retired <key>\n", "ignored <id> <why>\n" a step
;                                         that didn't count. The node's own door only
;   config                             -> the config machine now (config.wisp, NODE.md 4):
;                                         "after <n>\n", "peer <name> <addr> <key>\n" a peer
;                                         added, "removed <name>\n", "ignored <id> <why>\n" a
;                                         step that didn't count. The node's own door only
;   runs                               -> what the runner runs (authority.wisp, runs.wisp,
;                                         NODE.md 6): "app <name> <sha256> <run-id>
;                                         <manifest-id> <parts|->\n" an app to run, "stopped
;                                         ..." the same for a stopped one, "ignored <id>
;                                         <why>\n" a step that didn't count. The node's own
;                                         door only
;   run-manifest <name>                -> "<manifest-id>\n" then that app's manifest (its
;                                         grants) now. The node's own door only
;   watch                              -> the head now; then, unasked, one more
;                                         "ok" reply holding the new head each
;                                         time this store sees a new event
; A reply is "ok <len>\n<payload>" or "err <len>\n<reason>". Connections stay
; open for more requests. A watch is a hint, like field-subscribe: the watcher
; still follows from its own cursor, so a lost one costs nothing. The door buffers a request that
; arrives in pieces.
; The read-only doors (host 0348, lux) send "public <request>" or "reader <request>": the same
; reads, each filtered to what that door serves (read-answer, below).
(module server
  (provide field-tick field-package-serve field-package-door-manifest field-request
           field-node-message field-subscribe-max field-sub-manifest field-read-doors)
  (require paths "common/paths.wisp")   ; the store's directory (0268): fpath, field-dir
  (require store "./store.wisp")
  (require subscribe "./subscribe.wisp")   ; sub: live pushes through forwarders (0275), opt-in
  (require authority "./authority.wisp")   ; the node key, its blessings and its config (docs/NODE.md 3, 4)

  (define MAX-REQUEST 20000)
  ; 2 MB: a put costs the daemon some 270x its size in memory today (each byte a
  ; boxed value across the host boundary, 2026-11-17), so 10 MB took server3's
  ; node to GB; raise it again once wisp fixes that
  (define MAX-BLOB 2097152)
  (define MIN-FREE 1024)          ; MiB: put-blob refuses with less than 1 GB free
  (define PULL-PAGE 64)
  (define SCOPE-PAGE 256)
  ; Scopes under this prefix stay on this machine: no request sends them, nor
  ; names them (follow leaves their entries out, get says no such event).
  (define PRIVATE "private/")

  (define find-byte (lambda (s b i) (string-index s b i)))
  (define b-nl (string-ref "\n" 0))
  (define b-space (string-ref " " 0))
  (define b-comma (string-ref "," 0))

  (define split-from (lambda (s b i acc)
    (let (j (find-byte s b i))
      (let (end (if (< j 0) (string-len s) j))
        (let (acc2 (if (< i end) (list-push acc (substring s i end)) acc))
          (if (< j 0) acc2 (split-from s b (+ j 1) acc2)))))))
  (define words (lambda (s) (split-from s b-space 0 (list))))

  (define num->str (lambda (n)
    (if (< n 10) (substring "0123456789" n (+ n 1))
      (string-append (num->str (/ n 10)) (num->str (- n (* 10 (/ n 10))))))))
  (define digits-from (lambda (s i acc)
    (if (= i (string-len s)) acc
      (let (d (- (s32 (string-ref s i)) 48))
        (if (< d 0) -1 (if (< 9 d) -1 (digits-from s (+ i 1) (+ (* acc 10) d))))))))
  (define str->num (lambda (s)
    (if (= (string-len s) 0) -1 (digits-from s 0 0))))

  (define has-prefix (lambda (s p)
    (if (< (string-len s) (string-len p)) 0 (string=? (substring s 0 (string-len p)) p))))


  (define reply (lambda (word payload)
    (string-append word " " (num->str (string-len payload)) "\n" payload)))
  (define ok-reply (lambda (payload) (reply "ok" payload)))
  (define err-reply (lambda (why) (reply "err" why)))

  (define dash (lambda (s) (if (string=? s "-") "" s)))
  (define orz (lambda (s) (if (string=? s "") "-" s)))

  (define entry-lines (lambda (es i out)
    (if (>= i (length es)) out
      (let (e (list-get es i))
        (entry-lines es (+ i 1)
          (if (has-prefix (seen-entry.scope e) PRIVATE) out
            (string-append out (seen-entry.id e) " " (seen-entry.scope e) " " (seen-entry.kind e) "\n")))))))

  (define do-follow (lambda (w)
    (if (< (length w) 4) (err-reply "follow wants <after> <scope> <kind>")
      (if (= (field-after-ok? (list-get w 1)) 0) (err-reply "unknown cursor")
      (let (f (field-follow (dash (list-get w 1)) (dash (list-get w 2)) (dash (list-get w 3))))
        (ok-reply (string-append (orz (page.cursor f)) " " (if (page.more f) "1" "0") "\n"
                                 (entry-lines (page.entries f) 0 ""))))))))

  (define do-get (lambda (w)
    (if (< (length w) 2) (err-reply "get wants <id>")
      (let (e (field-get (list-get w 1)))
        (if (bad? e) (err-reply "no such event")
          (if (has-prefix (event-scope e) PRIVATE) (err-reply "no such event")
            (let (t (field-file (list-get w 1)))
              (if (string=? t "") (err-reply "no such event") (ok-reply t)))))))))

  (define do-scope (lambda (w)
    (if (< (length w) 3) (err-reply "scope wants <prefix> <after> <kind>")
      (let (keys (if (string=? (list-get w 1) "-") (list "") (split-from (list-get w 1) b-comma 0 (list))))
       (if (or (null? keys) (< 8 (length keys))) (err-reply "scope takes 1 to 8 keys")
        (let (f (field-scope keys (dash (list-get w 2)) (if (< (length w) 4) "" (dash (list-get w 3))) SCOPE-PAGE))
        (ok-reply (string-append (orz (scope-page.cursor f)) " " (if (scope-page.more f) "1" "0") " " (orz (scope-page.next f)) "\n"
                                 (scope-lines (scope-page.entries f) "")))))))))
  (define do-scope-pull (lambda (w)
    (if (< (length w) 3) (err-reply "scope-pull wants <prefix> <after> <kind>")
      (let (keys (if (string=? (list-get w 1) "-") (list "") (split-from (list-get w 1) b-comma 0 (list))))
       (if (or (null? keys) (< 8 (length keys))) (err-reply "scope-pull takes 1 to 8 keys")
        (let (f (field-scope keys (dash (list-get w 2)) (if (< (length w) 4) "" (dash (list-get w 3))) PULL-PAGE))
          (ok-reply (string-append (orz (scope-page.cursor f)) " " (if (scope-page.more f) "1" "0") " " (orz (scope-page.next f)) "\n"
                                   (scope-records (scope-page.entries f) "")))))))))
  ; scope entries (seq id scope kind) as pull records, leaving out private/ and
  ; any event this store can't read back
  (define scope-records (lambda (es out)
    (if (null? es) out
      (let (e (car es))
        (scope-records (cdr es)
          (if (has-prefix (scope-entry.scope e) PRIVATE) out
            (let (f (field-file (scope-entry.id e)))
              (if (string=? f "") out
                (string-append out (scope-entry.id e) " " (scope-entry.scope e) " " (scope-entry.kind e) " "
                               (num->str (string-len f)) "\n" f)))))))))
  (define scope-lines (lambda (es out)
    (if (null? es) out
      (let (e (car es))
        (scope-lines (cdr es)
          (if (has-prefix (scope-entry.scope e) PRIVATE) out
            (string-append out (num->str (scope-entry.n e)) " " (scope-entry.id e) " " (scope-entry.scope e) " " (scope-entry.kind e) "\n")))))))

  ; the pull records for entries es from i, skipping what isn't shared
  (define pull-records (lambda (es i out)
    (if (>= i (length es)) out
      (let (e (list-get es i))
        (pull-records es (+ i 1)
          (if (has-prefix (seen-entry.scope e) PRIVATE) out
            (let (f (field-file (seen-entry.id e)))
              (if (string=? f "") out
                (string-append out (seen-entry.id e) " " (seen-entry.scope e) " " (seen-entry.kind e) " "
                               (num->str (string-len f)) "\n" f)))))))))

  ; A page of whole seen events, stopping before the one that would take the reply past PAGE-BYTES
  ; (the first is always taken), so a reply's size, and the copying string-append does to build it,
  ; stay bounded. Steps go by events, not bytes: a 64-event page cost about 750,000 of the node's
  ; 1,000,000 whether the bodies were 300 bytes or 10 KB (12-06, after #88), most of it parsing each
  ; seen event in full. -> (list records cursor stopped), cursor the last seen event included, so a
  ; reader asks again from there and misses nothing.
  (define PAGE-BYTES 16384)
  ; The walk is lazy: one seen event at a time (field-seen-next, field-seen-read: its body only, not
  ; parsed), so a page reads no seen event it won't send, and stops after n of them.
  ; keep? is which seen entries a page sends: by the request's prefixes, and on a read-only door by
  ; what it serves too
  (define page-of (lambda (keep? n out cursor)
    (if (= n 0) (list out cursor 1)
      (let (next (field-seen-next cursor))
        (if (string=? next "") (list out cursor 0)
          (let (e (field-seen-read next))
            (if (bad? e) (list out cursor 0)
              (let (piece (pull-records (keep-if (field-seen-entries e) keep? 0 (list)) 0 ""))
                (if (and (< 0 (string-len out)) (< PAGE-BYTES (+ (string-len out) (string-len piece))))
                  (list out cursor 1)
                  (page-of keep? (- n 1) (string-append out piece) next))))))))))
  ; up to n seen events after `after` that keep? keeps -> the reply's body ("<cursor> <more>\n" records)
  (define page-reply (lambda (after keep? n)
    (let (p (page-of keep? n "" after))
      (string-append (orz (list-get p 1)) " " (num->str (list-get p 2)) "\n" (list-get p 0)))))
  (define keep-if (lambda (es keep? i out)
    (if (>= i (length es)) out
      (keep-if es keep? (+ i 1) (if (= (keep? (list-get es i)) 1) (list-push out (list-get es i)) out)))))
  (define keep-all (lambda (e) 1))
  ; the seen entries under any of prefixes ps (none: all), as the door's after and pull take them
  (define wanted (lambda (ps) (lambda (e) (if (null? ps) 1 (any-prefix? (seen-entry.scope e) ps)))))
  (define do-pull (lambda (w)
    (if (< (length w) 2) (err-reply "pull wants <after>")
      (if (= (field-after-ok? (list-get w 1)) 0) (err-reply "unknown cursor")
        (ok-reply (page-reply (dash (list-get w 1)) keep-all PULL-PAGE))))))

  ; after <pos|-> <prefixes|-> <limit>: pull with prefixes, for the interface (0275 stage 2). The
  ; limit is capped at AFTER-MAX: 50 events of at most MAX-REQUEST each keeps a reply under 1 MB
  ; (lux) without trimming a page, which would let the cursor pass events it didn't send
  (define AFTER-MAX 50)
  (define b-comma (string-ref "," 0))
  (define any-prefix? (lambda (scope ps)
    (if (null? ps) 0 (if (= (has-prefix scope (car ps)) 1) 1 (any-prefix? scope (cdr ps))))))
  (define do-after (lambda (w)
    (if (< (length w) 4) (err-reply "after wants <pos> <prefixes> <limit>")
      (let (n (str->num (list-get w 3)))
        (if (< n 1) (err-reply "after wants a limit of 1 or more")
          (if (= (field-after-ok? (list-get w 1)) 0) (err-reply "unknown cursor")
          (let (ps (if (string=? (list-get w 2) "-") (list) (split-from (list-get w 2) b-comma 0 (list))))
            (if (< 16 (length ps)) (err-reply "after takes at most 16 prefixes")
              (ok-reply (page-reply (dash (list-get w 1)) (wanted ps) (if (< AFTER-MAX n) AFTER-MAX n)))))))))))

  ; ── blobs put by request (0137) ──────────────────────────────────────
  ; MiB free on the disk the daemon runs from (its working directory, on
  ; the same disk as the fs root on both nodes), by df; -1 if unknown.
  ; In MiB because wisp numbers are 32-bit
  (define last-line (lambda (ls) (if (null? (cdr ls)) (car ls) (last-line (cdr ls)))))
  (define trim-left (lambda (s i) (if (and (< i (string-len s)) (= (s32 (string-ref s i)) 32)) (trim-left s (+ i 1)) (substring s i (string-len s)))))
  (define disk-free (lambda ()
    (match (process-run "df" (list "-B1048576" "--output=avail" "."))
      ((ok o)
        (match o
          ((run-output st out errb tr)
            (let (ls (split-from (bytes->string out) b-nl 0 (list)))
              (if (< (length ls) 2) -1 (str->num (trim-left (last-line ls) 0)))))))
      ((err e) -1))))
  (define do-put-blob (lambda (w data)
    (let (h (list-get w 1))
      (if (not-hash? h) (err-reply "put-blob wants <sha256> <len>")
        (if (not (string=? (sha256 data) h)) (err-reply "the bytes don't hash to the name")
          (if (= (field-blob-exists h) 1) (ok-reply h)
            (if (< (disk-free) MIN-FREE) (err-reply "too little disk free")
              (let (r (field-blob-put data))
                (if (string=? r h) (ok-reply h) (err-reply r))))))))))
  (define not-hash? (lambda (h) (if (= (string-len h) 64) 0 1)))
  (define not (lambda (b) (if b 0 1)))
  ; the most bytes a request starting buf may need
  (define do-admit (lambda (store w text)
    (let (before (field-seen-head))
      (let (r (field-admit store (list-get w 1) text))
        (if (= (string-len r) 64)
          (let (after (field-seen-head))
            (begin
              (if (string=? after before) "known"
                (begin (field-sub-notify after)
                       ; a config step: the node applies the newest config (authority.wisp)
                       (if (node-config-admitted? store text) (node-config-refresh) "")))
              (ok-reply r)))
          (err-reply r))))))

  ; a request with no body -> its reply; the same answers on TCP and through the interface
  (define answer (lambda (w)
    (let (verb (list-get w 0))
      (if (string=? verb "head") (ok-reply (field-seen-head))
        (if (string=? verb "follow") (do-follow w)
        (if (string=? verb "scope") (do-scope w)
        (if (string=? verb "scope-pull") (do-scope-pull w)
        (if (string=? verb "pull") (do-pull w)
        (if (string=? verb "after") (do-after w)
          (if (string=? verb "get") (do-get w)
          (if (string=? verb "blob")
            (if (< (length w) 2) (err-reply "blob wants <sha256>")
              (match (field-blob-get (list-get w 1)) ((ok b) (ok-reply b)) ((err e) (err-reply e))))
            (if (string=? verb "has-blob")
              (if (< (length w) 2) (err-reply "has-blob wants <sha256>") (ok-reply (num->str (field-blob-exists (list-get w 1)))))
            (if (string=? verb "blessings")
              (let (t (node-blessings-text (vector-ref STORE 0))) (if (has-prefix t "error: ") (err-reply t) (ok-reply t)))
            (if (string=? verb "config")
              (let (t (node-config-door-text)) (if (has-prefix t "error: ") (err-reply t) (ok-reply t)))
            (if (string=? verb "runs")
              (let (t (node-runs-text (vector-ref STORE 0))) (if (has-prefix t "error: ") (err-reply t) (ok-reply t)))
            (if (string=? verb "run-manifest")
              (if (< (length w) 2) (err-reply "run-manifest wants <name>")
                (match (node-run-manifest (vector-ref STORE 0) (list-get w 1)) ((ok m) (ok-reply m)) ((err e) (err-reply e))))
              (err-reply "unknown request")))))))))))))))))

  ; ── the read-only doors (host 0348, lux) ──────────────────────────────
  ; Two more doors beside the node's own, each on a loopback address of its own, with no auth and no
  ; writes (door.wisp in mode public or reader passes only reads, as "<class> <request>"):
  ;   public  only scopes under the prefixes in public-scopes, the host's file in the node's
  ;           directory (read-only to it), read at start: one prefix a line, # comments. A missing
  ;           or empty file, or any bad line, serves nothing
  ;   reader  every scope but private/
  ; A prefix matches whole segments: "public" (or "public/") covers public and public/x, never
  ; publicity. A scope that isn't canonical (an empty, "." or ".." segment) is served by neither.
  ; What either door doesn't serve answers exactly as a missing one: get "no such event", blob "no
  ; such blob", has-blob "0", and follow, pull and after leave its entries out. Their cursors and head
  ; are seen-event ids, as on the node's door: they say when the store grew, not what it holds.
  ; A blob is served only once the walk below has found an event the door serves that links it.
  ; 0 the public prefixes (canonical, no trailing /), 1 their fingerprint (blob-index's directory)
  (define PUBLIC (vector (list) "none"))
  (define b-slash (string-ref "/" 0))
  ; a scope with no empty, "." or ".." segment
  (define segs-ok? (lambda (ss)
    (if (null? ss) 1 (if (or (string=? (car ss) ".") (string=? (car ss) "..")) 0 (segs-ok? (cdr ss))))))
  (define canonical? (lambda (s)
    (and (< 0 (string-len s))
      (and (not (= (s32 (string-ref s 0)) 47))
        (and (not (= (s32 (string-ref s (- (string-len s) 1))) 47))
          (and (< (string-index s "//" 0) 0) (segs-ok? (split-from s b-slash 0 (list)))))))))
  (define under? (lambda (s p) (or (string=? s p) (has-prefix s (string-append p "/")))))
  (define under-any? (lambda (s ps) (if (null? ps) 0 (if (under? s (car ps)) 1 (under-any? s (cdr ps))))))
  ; whether door class cls serves scope s
  (define serves? (lambda (cls s)
    (if (or (not (canonical? s)) (has-prefix s PRIVATE)) 0
      (if (string=? cls "reader") 1 (under-any? s (vector-ref PUBLIC 0))))))
  ; the prefix file's text -> (ok prefixes) or (err why)
  (define trim-right (lambda (s j) (if (and (< 0 j) (or (= (s32 (string-ref s (- j 1))) 32) (= (s32 (string-ref s (- j 1))) 13))) (trim-right s (- j 1)) j)))
  (define prefix-lines (lambda (ls acc)
    (if (null? ls) (ok acc)
      (let (l0 (car ls))
        (let (l1 (let (h (string-index l0 "#" 0)) (if (< h 0) l0 (substring l0 0 h))))
          (let (l (trim-left (substring l1 0 (trim-right l1 (string-len l1))) 0))
            (let (p (if (and (< 1 (string-len l)) (= (s32 (string-ref l (- (string-len l) 1))) 47)) (substring l 0 (- (string-len l) 1)) l))
              (if (string=? p "") (prefix-lines (cdr ls) acc)
                (if (not (canonical? p)) (err (string-append "not a scope prefix: " l))
                  (if (or (under? p "private") (string=? p "private")) (err (string-append "a private prefix: " l))
                    (prefix-lines (cdr ls) (list-push acc p))))))))))))
  (define load-public (lambda ()
    (match (fs-read-text (fpath "public-scopes"))
      ((err e) (begin (log "field-node: no public-scopes: the public door serves nothing") 0))
      ((ok t)
        (match (prefix-lines (split-from t b-nl 0 (list)) (list))
          ((err why) (begin (log (string-append "field-node: public-scopes refused, the public door serves nothing: " why)) 0))
          ((ok ps)
            (begin
              (vector-set! PUBLIC 0 ps)
              (vector-set! PUBLIC 1 (substring (sha256 (fold-lines ps "")) 0 16))
              (log (string-append "field-node: the public door serves " (fold-lines ps "")))
              1)))))))
  (define fold-lines (lambda (ps acc) (if (null? ps) acc (fold-lines (cdr ps) (string-append acc (car ps) " ")))))

  ; Which blobs each door may serve: blob-index/<class>/b/<sha256> once an event that door serves
  ; links it, found by walking the seen chain from blob-index/<class>/at, BLOBX-STEP seen events a
  ; second. <class> is reader, or public-<fingerprint> (a new prefix list walks again from the start).
  ; Until the walk reaches a blob's event, the blob answers missing.
  (define BLOBX-STEP 8)
  (define bx-dir (lambda (cls) (fpath (string-append "blob-index/" (if (string=? cls "reader") "reader" (string-append "public-" (vector-ref PUBLIC 1)))))))
  (define hex-from (lambda (s i)
    (if (= i (string-len s)) 1
      (let (c (s32 (string-ref s i))) (if (or (and (< 47 c) (< c 58)) (and (< 96 c) (< c 103))) (hex-from s (+ i 1)) 0)))))
  (define bx-has? (lambda (cls h)
    (if (or (not (= (string-len h) 64)) (= (hex-from h 0) 0)) 0
      (match (fs-read-text (string-append (bx-dir cls) "/b/" h)) ((ok t) 1) ((err e) 0)))))
  ; an event's links -> the blobs among them ("blob <sha256> <size> <type>")
  (define link-blobs (lambda (ls acc)
    (if (null? ls) acc
      (link-blobs (cdr ls)
        (let (w (words (car ls)))
          (if (and (< 1 (length w)) (and (string=? (list-get w 0) "blob") (= (string-len (list-get w 1)) 64)))
            (list-push acc (list-get w 1)) acc))))))
  (define mark-blobs (lambda (d hs) (if (null? hs) 0 (begin (fs-write (string-append d "/b/" (car hs)) "") (mark-blobs d (cdr hs))))))
  (define mark-entries (lambda (cls d es)
    (if (null? es) 0
      (begin
        (if (= (serves? cls (seen-entry.scope (car es))) 1)
          (let (e (field-get (seen-entry.id (car es))))
            (if (bad? e) 0 (mark-blobs d (link-blobs (event-links e) (list)))))
          0)
        (mark-entries cls d (cdr es))))))
  (define bx-walk (lambda (cls d cursor n)
    (if (= n 0) cursor
      (let (next (field-seen-next cursor))
        (if (string=? next "") cursor
          (let (e (field-seen-read next))
            (if (bad? e) cursor
              (begin (mark-entries cls d (field-seen-entries e)) (bx-walk cls d next (- n 1))))))))))
  (define bx-step (lambda (cls)
    (let (d (bx-dir cls))
      (begin
        (fs-mkdir (fpath "blob-index")) (fs-mkdir d) (fs-mkdir (string-append d "/b"))
        (let (at (match (fs-read-text (string-append d "/at")) ((ok t) t) ((err e) "")))
          (let (to (bx-walk cls d at BLOBX-STEP))
            (if (string=? to at) "caught up" (begin (fs-write (string-append d "/at") to) "walked"))))))))

  ; a read on door class cls (public or reader): the read verbs only, each filtered
  (define read-answer (lambda (cls w)
    (if (null? w) (err-reply "empty request")
      (let (verb (list-get w 0))
        (if (string=? verb "head") (ok-reply (field-seen-head))
        (if (string=? verb "pull")
          (if (< (length w) 2) (err-reply "pull wants <after>")
            (if (= (field-after-ok? (list-get w 1)) 0) (err-reply "unknown cursor")
              (ok-reply (page-reply (dash (list-get w 1)) (lambda (e) (serves? cls (seen-entry.scope e))) PULL-PAGE))))
        (if (string=? verb "after")
          (if (< (length w) 4) (err-reply "after wants <pos> <prefixes> <limit>")
            (let (n (str->num (list-get w 3)))
              (if (< n 1) (err-reply "after wants a limit of 1 or more")
                (if (= (field-after-ok? (list-get w 1)) 0) (err-reply "unknown cursor")
                  (let (ps (if (string=? (list-get w 2) "-") (list) (split-from (list-get w 2) b-comma 0 (list))))
                    (if (< 16 (length ps)) (err-reply "after takes at most 16 prefixes")
                      (let (want (wanted ps))
                        (ok-reply (page-reply (dash (list-get w 1))
                          (lambda (e) (and (want e) (serves? cls (seen-entry.scope e)))) (if (< AFTER-MAX n) AFTER-MAX n))))))))))
        (if (string=? verb "follow")
          (if (< (length w) 4) (err-reply "follow wants <after> <scope> <kind>")
            (if (= (field-after-ok? (list-get w 1)) 0) (err-reply "unknown cursor")
              (let (f (field-follow (dash (list-get w 1)) (dash (list-get w 2)) (dash (list-get w 3))))
                (ok-reply (string-append (orz (page.cursor f)) " " (if (page.more f) "1" "0") "\n"
                                         (entry-lines (keep-if (page.entries f) (lambda (e) (serves? cls (seen-entry.scope e))) 0 (list)) 0 ""))))))
        (if (string=? verb "get")
          (if (< (length w) 2) (err-reply "get wants <id>")
            (let (e (field-get (list-get w 1)))
              (if (or (bad? e) (= (serves? cls (event-scope e)) 0)) (err-reply "no such event")
                (let (t (field-file (list-get w 1)))
                  (if (string=? t "") (err-reply "no such event") (ok-reply t))))))
        (if (string=? verb "blob")
          (if (< (length w) 2) (err-reply "blob wants <sha256>")
            (if (= (bx-has? cls (list-get w 1)) 0) (err-reply "no such blob")
              (match (field-blob-get (list-get w 1)) ((ok b) (ok-reply b)) ((err e) (err-reply "no such blob")))))
        (if (string=? verb "has-blob")
          (if (< (length w) 2) (err-reply "has-blob wants <sha256>")
            (ok-reply (if (= (bx-has? cls (list-get w 1)) 0) "0" (num->str (field-blob-exists (list-get w 1))))))
          (err-reply "not served here"))))))))))))

  ; ── the node's interface (0275 stage 2) ──────────────────────────────
  ; (field-request e), from the start file's on-request: e is (request-id bytes), the bytes one
  ; whole request in the line protocol (a line, plus admit's or put-blob's body) -> the reply.
  ; Any actor in the daemon can call it, as anyone could reach the loopback port: the interface
  ; is not a boundary (lux 7). The node only answers and sends one-way notices; it never makes a
  ; request of its own (lux 2), so no request cycle can hold it.
  (define STORE (vector "field"))
  (define field-request (lambda (e)
    (let (text (bytes->string (car (cdr e))))
      (let (j (find-byte text b-nl 0))
        (let (w (words (substring text 0 (if (< j 0) (string-len text) j))))
          (let (body (if (< j 0) "" (substring text (+ j 1) (string-len text))))
            (if (null? w) (err-reply "empty request")
              (let (verb (list-get w 0))
                (if (string=? verb "admit")
                  (let (n (if (< (length w) 3) -1 (str->num (list-get w 2))))
                    (if (or (< n 0) (not (= n (string-len body)))) (err-reply "admit wants <sig> <len>")
                      (if (< MAX-REQUEST n) (err-reply "request too large")
                        (do-admit (vector-ref STORE 0) w body))))
                (if (string=? verb "put-blob")
                  (let (n (if (< (length w) 3) -1 (str->num (list-get w 2))))
                    (if (or (< n 0) (not (= n (string-len body)))) (err-reply "put-blob wants <sha256> <len>")
                      (if (< MAX-BLOB n) (err-reply "the blob is too large") (do-put-blob w body))))
                (if (or (string=? verb "public") (string=? verb "reader")) (read-answer verb (cdr w))
                (if (string=? verb "subscribe") (field-sub-subscribe w)
                (if (string=? verb "unsubscribe") (field-sub-unsubscribe w)
                (if (string=? verb "forwarder") (field-sub-forwarder w)
                  (answer w)))))))))))))))

  ; (field-tick name), from the start file's on-tick: subscriptions (subscribe.wisp)
  (define field-tick (lambda (name)
    (if (string=? name "field-sub") (field-sub-tick name)
      (if (string=? name "field-blobx")
        (string-append (if (= (read-door? "public") 1) (bx-step "public") "") " " (if (= (read-door? "reader") 1) (bx-step "reader") ""))
        "other"))))

  ; the door: at most DOOR-CONNS connections (its manifest's max_connections)
  (define DOOR-CONNS 128)
  ; 0 the door's actor, 1 its token, 2 the listen address
  (define DOOR (vector "" "" ""))

  ; ── the node as a package (0290, wisp #168) ───────────────────────────
  ; (field-package-serve store addr package src): serve, for a node started from a package
  ; (node/start.wisp): its door and forwarders run the same package's door.wisp and forwarder.wisp
  ; (under src; - for the package's root), from inline manifests, with no filesystem, no runtime and
  ; no signing key; the door gets its node and address as start args. Nothing is written but the store.
  ; the door's inline manifest in package mode: no filesystem, no signing key, no process. A package
  ; runs on the key handler (theater:simple/keys, wisp #178), where wisp-crypto doesn't exist: keys = []
  ; states it (an absent block means none there too, but each child states every capability: PLAN,
  ; lux); process is still inherited, so it says max_processes = 0 (0307)
  ; mode is full (the node's own door), public or reader (read only, READ-CONNS connections)
  (define field-package-door-manifest (lambda (addr pkg src token mode)
    (string-append
      "name = \"field-door" (if (string=? mode "full") "" (string-append "-" mode)) "\"\nversion = \"0.2.0\"\npackage = \"" pkg "\"\n"
      "initial_state = \"start " (if (string=? src "-") "" (string-append src "/")) "door.wisp\\nreport " (self) " " token
        "\\narg node " (self) "\\narg addr " addr "\\narg mode " mode "\"\n"
      "[[handler]]\ntype = \"tcp\"\nallowed_connect = []\nallowed_listen = [\"" addr "\"]\nmax_connections = "
        (num->str (if (string=? mode "full") DOOR-CONNS READ-CONNS)) "\n"
      ; messages from its spawner, the node, alone: a door repeats "seen <id>" to its watchers, so no
      ; other actor may send one (lux, 0348; field #120's senders)
      "[[handler]]\ntype = \"message-server\"\nsenders = [\"spawner\"]\n"
      "[[handler]]\ntype = \"timer\"\n"
      "[[handler]]\ntype = \"lifecycle\"\n"
      "[[handler]]\ntype = \"keys\"\nkeys = []\n"
      "[[handler]]\ntype = \"process\"\nallowed_programs = []\nmax_processes = 0\n"
      ; no filesystem and no runtime: a child without a block keeps its spawner's grant (tested on wisp
      ; v0.1.87, docs/FIELD.md), and its handler is the node's, so the policies deny every path and
      ; the runtime outright
      "[permission_policy.file_system]\ntype = \"restrict\"\n"
      "config = { read = false, write = false, execute = false, allowed_paths = [], write_paths = [] }\n"
      "[permission_policy.runtime]\ntype = \"disallow\"\n"
      )))
  (define field-package-serve (lambda (store addr pkg src)
    (begin
      (field-start store)
      (vector-set! STORE 0 store)
      (msg-register)
      (field-subscribe-package addr pkg src)
      (match (random-bytes 16)
        ((err e) (err "no randomness"))
        ((ok b)
          (let (token (substring (hmac-sha256 b "field-door") 0 32))
            (match (spawn-actor (string-append "inline:" (field-package-door-manifest addr pkg src token "full")))
              ((err e) (err "can't start the door"))
              ((ok a) (begin (vector-set! DOOR 0 a) (vector-set! DOOR 1 token) (vector-set! DOOR 2 addr)
                             (field-door-set! a) (ok a))))))))))

  ; (field-read-doors public reader pkg src): the read-only doors, each on its address or - for none
  ; (after field-package-serve). The public one's prefixes are read now, once
  (define READ-CONNS 32)
  ; class -> (actor token)
  (define READ-DOORS (hash-map))
  (define read-door? (lambda (cls) (match (map-get READ-DOORS cls) ((some x) 1) ((none) 0))))
  (define read-door (lambda (cls addr pkg src)
    (if (string=? addr "-") (ok "none")
      (match (random-bytes 16)
        ((err e) (err "no randomness"))
        ((ok b)
          (let (token (substring (hmac-sha256 b (string-append "field-door-" cls)) 0 32))
            (match (spawn-actor (string-append "inline:" (field-package-door-manifest addr pkg src token cls)))
              ((err e) (err (string-append "can't start the " cls " door: " e)))
              ((ok a) (begin (map-set! READ-DOORS cls (list a token)) (ok a))))))))))
  (define field-read-doors (lambda (public reader pkg src)
    (begin
      (if (string=? public "-") 0 (load-public))
      (match (read-door "public" public pkg src)
        ((err e) (err e))
        ((ok x)
          (match (read-door "reader" reader pkg src)
            ((err e) (err e))
            ((ok y) (begin (if (and (string=? public "-") (string=? reader "-")) 0 (set-interval "field-blobx" 1000)) (ok "read doors")))))))))
  ; a read door's start report -> "ready", "failed" or "" (not one)
  (define read-report (lambda (m clss)
    (if (null? clss) ""
      (match (map-get READ-DOORS (car clss))
        ((none) (read-report m (cdr clss)))
        ((some d)
          (if (string=? m (string-append "start ready " (list-get d 0) " " (list-get d 1))) "ready"
            (if (has-prefix m (string-append "start failed " (list-get d 0) " ")) "failed" (read-report m (cdr clss)))))))))

  ; messages to the node: the doors' start reports (then each is told where to listen), and
  ; forwarders' "closed" (subscribe.wisp)
  (define field-node-message (lambda (e)
    (let (m (bytes->string (car e)))
      (if (string=? m (string-append "start ready " (vector-ref DOOR 0) " " (vector-ref DOOR 1)))
        "door started"
      (let (r (read-report m (list "public" "reader")))
       (if (string=? r "ready") "read door started"
        (if (string=? r "failed") (begin (log (string-append "field-node: a read door failed to start: " m)) "read door failed")
        ; the door didn't start (it couldn't link, say): said in the node's firings, and nothing
        ; listens on the address, so a deploy's check of it fails
        (let (f (string-append "start failed " (vector-ref DOOR 0) " "))
          (if (and (> (string-len m) (string-len f)) (string=? (substring m 0 (string-len f)) f))
            (string-append "the door failed to start: " m)
            (field-sub-message e))))))))))

)
