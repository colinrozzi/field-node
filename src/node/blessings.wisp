; blessings.wisp — the node's authority (docs/NODE.md 3): which keys may change what. Pure: no
; filesystem, no crypto, no clock; std/list and std/str only, so the node, a console and the tests
; read the machine one way.
;
; The machine is the events in scope node/<name>/blessings, in the order this node admitted them
; (its seen chain), each signed (the store checked the signature at admit):
;   kind node.bless    body "key <hex>\nkinds <kind>...\n"    the key may make changes of these kinds
;   kind node.revoke   body "key <hex>\nkinds <kind>...\n"  it may not any more; "kinds all": none,
;                                                              and it is retired (below), for good
;   kind node.rotate   body "key <hex>\nnew <hex>\n"          signed by <key> itself: its blessings
;                                                              move to <new>, which may hold none yet,
;                                                              and <key> is retired
; A body's headers are "<name> <value>" lines up to the first empty line, as field's other machines;
; of two lines with one name, the first counts. A revoke must name its kinds, or all: retiring can't be
; undone, so a step with none, or with one that isn't a kind, is ignored rather than read as all.
; The kinds: peers, fields, run:NAME (the app NAME's code only, not its grants) and admin (everything,
; manifests and grants included, and bless and revoke). Nothing is protected from the node key or
; from an admin key (colin 084c87a0).
;
; A step counts only if its signer may take it when it is admitted: bless and revoke from the node
; key or an admin key, rotate from the key itself while it holds a blessing. Admission order decides,
; never an event's claimed time, so nothing can be backdated past a revoke: a step is judged against
; the state the steps admitted before it left. A step that doesn't count is kept as ignored, with why.
; A retired key (revoked with "kinds all", or rotated away) is never blessed again.
;
;   (blessings-new node-key)              -> a state: no key blessed but the node's own
;   (blessings-step st step)              -> (list st2 why): one step, why "" when it counted
;   (blessings-fold node-key steps)       -> (list st judged): the machine from the start; judged is
;                                            (id why) for each step, in order
;   (blessings-allows? st key kind)       -> may key make a change of kind now? (the node key and admin
;                                            may make any)
;   (blessings-valid? node-key steps author kind)  the rule (NODE.md 3): may author make a change of
;                                            kind, given the steps admitted before its event?
;   (blessings-kinds st key)              -> the kinds key holds now, as blessed
;   (blessings-retired? st key)
;   (blessings-text st)                   -> "node <hex>\n", then "<key> <kind>...\n" a key and
;                                            "retired <key>\n" a retired one, in the order they came
;   (blessing-kind? k)                    -> is k a kind? ("run:" then a name: a-z 0-9 . _ -, 1-64)
;   (blessings-parse-site s)              -> (ok steps) or (err why): the bootstrap's site value
;                                            "<key>=<kind>+<kind>,..." (or "-", none) as (key kinds)
; A step is (list id author kind body): the event's id, its author's key, its kind and its body.
(module blessings
  (provide blessings-new blessings-step blessings-fold blessings-allows? blessings-valid?
           blessings-kinds blessings-retired? blessings-text blessing-kind? blessings-parse-site)
  (require list "std/list.wisp")
  (require str "std/str.wisp")

  ; ── strings ─────────────────────────────────────────────────────────────
  (define b-nl (string-ref "\n" 0))
  (define code (lambda (s i) (s32 (string-ref s i))))
  (define every-char (lambda (s pred i)
    (if (= i (string-len s)) true (if (pred (code s i)) (every-char s pred (+ i 1)) false))))
  (define hex-char? (lambda (c) (or (and (<= 48 c) (<= c 57)) (and (<= 97 c) (<= c 102)))))
  (define name-char? (lambda (c) (or (and (<= 97 c) (<= c 122)) (and (<= 48 c) (<= c 57)) (= c 46) (= c 95) (= c 45))))
  (define key? (lambda (s) (and (= (string-len s) 64) (every-char s hex-char? 0))))
  (define nonempty (lambda (xs) (filter (lambda (x) (< 0 (string-len x))) xs)))
  (define in? (lambda (x xs) (if (null? xs) false (if (string=? x (car xs)) true (in? x (cdr xs))))))
  (define without (lambda (xs ys) (filter (lambda (x) (not (in? x ys))) xs)))
  (define union (lambda (xs ys) (fold (lambda (acc y) (if (in? y acc) acc (list-push acc y))) xs ys)))
  (define join (lambda (xs) (fold (lambda (acc x) (if (string=? acc "") x (string-append acc " " x))) "" xs)))
  (define first-bad (lambda (pred xs) (if (null? xs) "" (if (pred (car xs)) (first-bad pred (cdr xs)) (car xs)))))

  ; a body's headers: "<name> <value>" lines up to the first empty one; the first of a name counts
  (define head-lines (lambda (body)
    (let (j (string-index body "\n\n" 0))
      (split (if (< j 0) body (substring body 0 j)) "\n"))))
  (define hdr (lambda (body name)
    (let (p (string-append name " "))
      (fold (lambda (acc l) (if (and (string=? acc "") (= (starts-with l p) 1)) (substring l (string-len p) (string-len l)) acc))
            "" (head-lines body)))))

  ; ── kinds ───────────────────────────────────────────────────────────────
  (define blessing-kind? (lambda (k)
    (if (or (string=? k "admin") (string=? k "peers") (string=? k "fields")) true
      (if (= (starts-with k "run:") 1)
        (let (n (substring k 4 (string-len k)))
          (and (< 0 (string-len n)) (<= (string-len n) 64) (every-char n name-char? 0)))
        false))))

  ; ── the state ───────────────────────────────────────────────────────────
  ; (list node-key blessed retired): blessed (key kinds) pairs in the order the keys were first
  ; blessed, none with no kinds; retired keys in the order they were retired
  (define node-of (lambda (st) (list-get st 0)))
  (define blessed (lambda (st) (list-get st 1)))
  (define retired (lambda (st) (list-get st 2)))
  (define blessings-new (lambda (node-key) (list node-key (list) (list))))
  (define blessings-kinds (lambda (st key)
    (fold (lambda (acc kk) (if (string=? (car kk) key) (list-get kk 1) acc)) (list) (blessed st))))
  (define blessings-retired? (lambda (st key) (in? key (retired st))))
  (define blessings-allows? (lambda (st key kind)
    (or (string=? key (node-of st))
        (let (ks (blessings-kinds st key)) (or (in? "admin" ks) (in? kind ks))))))
  ; key's kinds set to ks: kept in its place, added at the end, or dropped when ks is empty
  (define set-kinds (lambda (st key ks)
    (let (had (not (null? (blessings-kinds st key))))
      (let (bs (fold (lambda (acc kk)
                       (if (string=? (car kk) key) (if (null? ks) acc (list-push acc (list key ks))) (list-push acc kk)))
                     (list) (blessed st)))
        (list (node-of st) (if (or had (null? ks)) bs (list-push bs (list key ks))) (retired st))))))
  (define retire (lambda (st key)
    (let (st2 (set-kinds st key (list)))
      (list (node-of st2) (blessed st2) (if (in? key (retired st2)) (retired st2) (list-push (retired st2) key))))))

  ; ── steps ───────────────────────────────────────────────────────────────
  ; each -> (list st2 why)
  (define ignored (lambda (st why) (list st why)))
  (define counted (lambda (st) (list st "")))
  ; the "kinds" header's kinds -> (list kinds why)
  (define kinds-of (lambda (body)
    (let (ks (nonempty (split (hdr body "kinds") " ")))
      (let (bad (first-bad blessing-kind? ks))
        (list ks (if (string=? bad "") "" (string-append "no kind " bad)))))))
  ; "kinds all", alone
  (define equal-all? (lambda (ks) (and (= (list-len ks) 1) (string=? (car ks) "all"))))
  (define may-bless (lambda (st author)
    (or (string=? author (node-of st)) (in? "admin" (blessings-kinds st author)))))
  (define bless (lambda (st author body)
    (let (key (hdr body "key"))
      (let (kw (kinds-of body))
        (if (not (may-bless st author)) (ignored st "the signer may not bless (the node key or admin)")
        (if (not (key? key)) (ignored st "key is not 64 hex")
        (if (string=? key (node-of st)) (ignored st "the node key holds every kind already")
        (if (blessings-retired? st key) (ignored st "the key is retired")
        (if (not (string=? (list-get kw 1) "")) (ignored st (list-get kw 1))
        (if (null? (car kw)) (ignored st "no kinds")
          (counted (set-kinds st key (union (blessings-kinds st key) (car kw))))))))))))))
  (define revoke (lambda (st author body)
    (let (key (hdr body "key"))
      (let (kw (kinds-of body))
        (if (not (may-bless st author)) (ignored st "the signer may not revoke (the node key or admin)")
        (if (not (key? key)) (ignored st "key is not 64 hex")
        (if (string=? key (node-of st)) (ignored st "the node key can't be revoked")
        (if (equal-all? (car kw)) (counted (retire st key))
        (if (not (string=? (list-get kw 1) "")) (ignored st (list-get kw 1))
        (if (null? (car kw)) (ignored st "no kinds (name them, or all)")
          (counted (set-kinds st key (without (blessings-kinds st key) (car kw))))))))))))))
  (define rotate (lambda (st author body)
    (let (key (hdr body "key"))
      (let (new (hdr body "new"))
        (if (not (string=? author key)) (ignored st "a rotate is signed by the key itself")
        (if (null? (blessings-kinds st key)) (ignored st "the key holds no blessing")
        (if (not (key? new)) (ignored st "new is not 64 hex")
        (if (or (string=? new key) (string=? new (node-of st))) (ignored st "new is the key itself or the node key")
        (if (blessings-retired? st new) (ignored st "new is retired")
        (if (not (null? (blessings-kinds st new))) (ignored st "new holds a blessing already")
          (counted (set-kinds (retire st key) new (blessings-kinds st key)))))))))))))
  (define blessings-step (lambda (st step)
    (let (author (list-get step 1))
      (let (kind (list-get step 2))
        (let (body (list-get step 3))
          (if (string=? kind "node.bless") (bless st author body)
            (if (string=? kind "node.revoke") (revoke st author body)
              (if (string=? kind "node.rotate") (rotate st author body)
                (ignored st (string-append "not a step: " kind))))))))))
  (define blessings-fold (lambda (node-key steps)
    (fold (lambda (acc step)
            (let (r (blessings-step (car acc) step))
              (list (car r) (list-push (list-get acc 1) (list (car step) (list-get r 1))))))
          (list (blessings-new node-key) (list)) steps)))
  (define blessings-valid? (lambda (node-key steps author kind)
    (blessings-allows? (car (blessings-fold node-key steps)) author kind)))

  (define blessings-text (lambda (st)
    (string-append
      (string-append "node " (node-of st) "\n")
      (string-append
        (fold (lambda (acc kk) (string-append acc (car kk) " " (join (list-get kk 1)) "\n")) "" (blessed st))
        (fold (lambda (acc k) (string-append acc "retired " k "\n")) "" (retired st))))))

  ; ── the bootstrap (a site value) ────────────────────────────────────────
  ; "<key>=<kind>+<kind>,..." or "-" -> (ok (list (key kinds) ...)) or (err why)
  (define site-item (lambda (item)
    (let (eq (string-index item "=" 0))
      (if (< eq 0) (err (string-append "not <key>=<kind>+...: " item))
        (let (key (substring item 0 eq))
          (let (ks (nonempty (split (substring item (+ eq 1) (string-len item)) "+")))
            (if (not (key? key)) (err (string-append "not a key (64 hex): " key))
              (if (null? ks) (err (string-append "no kinds for " key))
                (let (bad (first-bad blessing-kind? ks))
                  (if (string=? bad "") (ok (list key ks)) (err (string-append "no kind " bad))))))))))))
  (define blessings-parse-site (lambda (s)
    (if (string=? s "-") (ok (list))
      (fold (lambda (acc item)
              (match acc
                ((err e) acc)
                ((ok xs) (match (site-item item) ((err e) (err e)) ((ok x) (ok (list-push xs x)))))))
            (ok (list)) (nonempty (split s ","))))))
)
