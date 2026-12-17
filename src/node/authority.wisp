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
; index, which is in seen order). Nothing refuses an event by them yet: the rule is a reading
; (blessings-valid?), which the config and the runner take up (NODE.md 4, 6).
(module authority
  (provide node-authority-start node-key-check node-blessings node-blessings-text)
  (require paths "common/paths.wisp")
  (require store "./store.wisp")
  (require blessings "./blessings.wisp")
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
)
