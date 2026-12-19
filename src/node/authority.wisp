; authority.wisp — the node's authority in its own scope (docs/NODE.md 3): the node key published as
; its identity, the bootstrap's blessings, and the blessings machine read back from the store.
;   (node-authority-start store site)  at every start, after field-start: at the first (no
;                                      <dir>/node-key yet) it publishes the node key, an event
;                                      node.key in node/<store> (body "key <hex>\nname <store>\n"),
;                                      then a node.bless in node/<store>/blessings for each key the
;                                      site value blesses ("<key>=<kind>+<kind>,...", or -), all
;                                      signed with the node key; then it writes node-key. Later
;                                      starts publish nothing: the field holds the blessings now, so
;                                      a changed site value changes nothing (it is still checked)
;                                      -> (ok "<identity event id>") or (err why)
;   (node-key-check store)             before anything signs, at every start: once node-key exists
;                                      the key must be there still. The store makes a missing key
;                                      when it first signs, so a lost one would be replaced by a new
;                                      key, every blessing the old one signed would stop counting,
;                                      and nothing would say so (lux) -> (ok "") or (err why)
;   (node-blessings store)             the machine now: (list st judged), as blessings-fold
;   (node-blessings-text store)        its state as blessings-text, then "ignored <id> <why>\n" for
;                                      each step that didn't count: the door's `blessings`
; The steps are the events in node/<store>/blessings in the order this node admitted them (its scope
; index, which is in seen order). Nothing refuses an event by them: the rule is a reading
; (blessings-valid?), which the config takes up (NODE.md 4) and the runner will (NODE.md 6).
;
; The config (config.wisp, NODE.md 4), peers first:
;   (node-config-start store parent reset)  at every start, after node-authority-start: reads
;                                      <dir>/config, the config the node ran last, and sends it to
;                                      the entry (parent) at once; then catches up from the scope
;                                      (node-config-refresh). With no file, or reset true (arg
;                                      config-reset), the config is the site's again: only steps
;                                      admitted after the scope index's end now count
;   (node-config-refresh)              folds the steps again; when the config changed, writes it to
;                                      <dir>/config and sends "node config\n<config-text>" to the
;                                      entry, which applies it (src/entry.wisp) -> the config's text
;   (node-config-admitted? store text) is text (an event just admitted) a step in node/<store>/config?
;   (node-config-door-text)            the config as config-text, then "ignored <id> <why>\n" for
;                                      each step after the reset that didn't count: the door's `config`
;
; What the runner runs (runs.wisp, NODE.md 6, ticket 0364): the steps in node/<store>/run, judged with
; the blessings in one admission order, read from the scope index on each ask (as the blessings). No
; reset point: a config reset is the peers' recovery and doesn't forget what runs.
;   (node-runs-text store)             the apps as runs-text, then "ignored <id> <why>\n" for each step
;                                      that didn't count: the door's `runs`
;   (node-run-manifest store name)     (ok "<manifest-id>\n<manifest>") the app's grants now, or (err
;                                      why): the door's `run-manifest <name>`
(module authority
  (provide node-authority-start node-key-check node-blessings node-blessings-text
           node-config-start node-config-refresh node-config-admitted? node-config-door-text
           node-runs-text node-run-manifest)
  (require paths "common/paths.wisp")
  (require store "./store.wisp")
  (require blessings "./blessings.wisp")
  (require config "./config.wisp")
  (require runs "./runs.wisp")
  (require list "std/list.wisp")

  (define read-or (lambda (path dflt) (match (fs-read-text path) ((ok t) t) ((err e) dflt))))
  (define blessings-scope (lambda (store) (string-append "node/" store "/blessings")))
  (define join (lambda (xs) (fold (lambda (acc x) (if (string=? acc "") x (string-append acc " " x))) "" xs)))
  (define own-id? (lambda (r) (= (string-len r) 64)))

  ; the bootstrap's blessings, each a node.bless -> "" or the first failure
  (define bless-all (lambda (store kks)
    (fold (lambda (acc kk)
            (if (not (string=? acc "")) acc
              (let (r (field-own store (blessings-scope store) "node.bless"
                         (string-append "key " (car kk) "\nkinds " (join (list-get kk 1)) "\n")))
                (if (own-id? r) "" r))))
          "" kks)))
  (define node-authority-start (lambda (store site)
    (match (blessings-parse-site site)
      ((err e) (err (string-append "arg bless: " e)))
      ((ok kks)
        (let (had (read-or (fpath "node-key") ""))
          (if (not (string=? had "")) (ok had)
            (let (key (match (key-public store) ((ok k) k) ((err e) (match (key-new store) ((ok k) k) ((err x) "")))))
              (if (string=? key "") (err "the node has no key")
                (let (id (field-own store (string-append "node/" store) "node.key"
                           (string-append "key " key "\nname " store "\n")))
                  (if (not (own-id? id)) (err (string-append "can't publish the node key: " id))
                    (let (b (bless-all store kks))
                      (if (not (string=? b "")) (err (string-append "can't bless: " b))
                        (match (fs-write-durable (fpath "node-key") id)
                          ((ok x) (ok id))
                          ((err e) (err "can't write node-key")))))))))))))))

  (define node-key-check (lambda (store)
    (if (string=? (read-or (fpath "node-key") "") "") (ok "")
      (if (string=? (field-node-key store) "")
        (err (string-append "the node key " store " is gone from the key handler, but this node published it ("
                            (fpath "node-key") "): restore the key, or move the store aside to start afresh"))
        (ok "")))))

  ; the steps in admission order: every entry of the scope, a page at a time
  (define steps-from (lambda (scope after acc)
    (let (p (field-scope (list scope) after "node." 256))
      (let (acc2 (fold (lambda (acc e)
                         (let (ev (field-get (scope-entry.id e)))
                           (if (bad? ev) acc
                             (if (string=? (event-scope ev) scope)
                               (list-push acc (list (event-id ev) (event-author ev) (event-kind ev) (event-body ev)))
                               acc))))
                       acc (scope-page.entries p)))
        (if (scope-page.more p) (steps-from scope (scope-page.cursor p) acc2) acc2)))))
  (define node-blessings (lambda (store)
    (blessings-fold (field-node-key store) (steps-from (blessings-scope store) "" (list)))))
  (define node-blessings-text (lambda (store)
    (if (string=? (field-node-key store) "") "error: the node has no key"
    (let (r (node-blessings store))
      (fold (lambda (acc j) (if (string=? (list-get j 1) "") acc (string-append acc "ignored " (car j) " " (list-get j 1) "\n")))
            (blessings-text (car r)) (list-get r 1))))))

  ; ── the config (NODE.md 4) ──────────────────────────────────────────────
  (define config-scope (lambda (store) (string-append "node/" store "/config")))
  (define num->str (lambda (n)
    (if (< n 10) (substring "0123456789" n (+ n 1)) (string-append (num->str (/ n 10)) (num->str (- n (* 10 (/ n 10))))))))
  (define digits-from (lambda (s i acc)
    (if (= i (string-len s)) acc (digits-from s (+ i 1) (+ (* acc 10) (- (s32 (string-ref s i)) 48))))))
  ; the blessings' and the config's steps merged in admission order, each (id author kind body which
  ; seq), and the scope index's end -> (list steps end)
  (define merged-from (lambda (store after acc)
    (let (p (field-scope (list (blessings-scope store) (config-scope store)) after "" 256))
      (let (acc2 (fold (lambda (acc e)
                         (let (ev (field-get (scope-entry.id e)))
                           (if (bad? ev) acc
                             (let (which (if (string=? (event-scope ev) (blessings-scope store)) "blessings"
                                           (if (string=? (event-scope ev) (config-scope store)) "config" "")))
                               (if (string=? which "") acc
                                 (list-push acc (list (event-id ev) (event-author ev) (event-kind ev) (event-body ev)
                                                      which (scope-entry.n e))))))))
                       acc (scope-page.entries p)))
        (if (scope-page.more p) (merged-from store (scope-page.cursor p) acc2)
          (list acc2 (digits-from (scope-page.cursor p) 0 0)))))))
  ; 0 the entry, 1 the store, 2 the text the entry was sent last, 3 after (-1: not started)
  (define CFG (vector "" "" "" -1))
  (define send-config (lambda (text)
    (if (string=? text (vector-ref CFG 2)) "same"
      (begin (vector-set! CFG 2 text)
             (msg-send (vector-ref CFG 0) (string-append "node config\n" text))
             "sent"))))
  (define config-now (lambda ()
    (let (store (vector-ref CFG 1))
      (config-fold (field-node-key store) (car (merged-from store "" (list))) (vector-ref CFG 3)))))
  (define node-config-refresh (lambda ()
    (if (< (vector-ref CFG 3) 0) ""
      (let (text (config-text (car (config-now)) (vector-ref CFG 3)))
        (begin
          (if (string=? text (read-or (fpath "config") "")) 0
            (begin (fs-write-durable (fpath "config") text)
                   (log (string-append "field-node: config now " (substring text 0 (if (< 400 (string-len text)) 400 (string-len text)))))))
          (send-config text)
          text)))))
  (define node-config-start (lambda (store parent reset)
    (let (had (read-or (fpath "config") ""))
      (begin
        (vector-set! CFG 0 parent)
        (vector-set! CFG 1 store)
        (if (and (not reset) (<= 0 (config-after had)))
          (begin (vector-set! CFG 3 (config-after had)) (send-config had))
          (let (end (list-get (merged-from store "" (list)) 1))
            (begin
              (vector-set! CFG 3 end)
              (log (string-append "field-node: config: the site's peers, " (if reset "reset (arg config-reset)" "no config file")
                                  "; steps count from scope index entry " (num->str (+ end 1)))))))
        (node-config-refresh)))))
  (define node-config-admitted? (lambda (store text)
    (<= 0 (string-index text (string-append "\nscope " (config-scope store) "\n") 0))))
  (define node-config-door-text (lambda ()
    (if (< (vector-ref CFG 3) 0) "error: the config hasn't started"
      (if (string=? (field-node-key (vector-ref CFG 1)) "") "error: the node has no key"
        (let (r (config-now))
          (fold (lambda (acc j) (if (string=? (list-get j 1) "") acc (string-append acc "ignored " (car j) " " (list-get j 1) "\n")))
                (config-text (car r) (vector-ref CFG 3)) (list-get r 2)))))))

  ; ── what the runner runs (NODE.md 6) ────────────────────────────────────
  (define run-scope (lambda (store) (string-append "node/" store "/run")))
  ; the blessings' and the runs' steps merged in admission order, each (id author kind body which seq)
  (define runs-merged (lambda (store after acc)
    (let (p (field-scope (list (blessings-scope store) (run-scope store)) after "" 256))
      (let (acc2 (fold (lambda (acc e)
                         (let (ev (field-get (scope-entry.id e)))
                           (if (bad? ev) acc
                             (let (which (if (string=? (event-scope ev) (blessings-scope store)) "blessings"
                                           (if (string=? (event-scope ev) (run-scope store)) "run" "")))
                               (if (string=? which "") acc
                                 (list-push acc (list (event-id ev) (event-author ev) (event-kind ev) (event-body ev)
                                                      which (scope-entry.n e))))))))
                       acc (scope-page.entries p)))
        (if (scope-page.more p) (runs-merged store (scope-page.cursor p) acc2) acc2)))))
  (define runs-now (lambda (store) (runs-fold (field-node-key store) (runs-merged store "" (list)))))
  (define node-runs-text (lambda (store)
    (if (string=? (field-node-key store) "") "error: the node has no key"
      (let (r (runs-now store))
        (fold (lambda (acc j) (if (string=? (list-get j 1) "") acc (string-append acc "ignored " (car j) " " (list-get j 1) "\n")))
              (runs-text (car r)) (list-get r 2))))))
  (define node-run-manifest (lambda (store name)
    (if (string=? (field-node-key store) "") (err "the node has no key")
      (runs-manifest (car (runs-now store)) name))))
)
