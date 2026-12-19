; runs.wisp — what the node's runner runs (docs/NODE.md 6, ticket 0364): each app's package and
; grants, from signed run events. Pure: no filesystem, no crypto, no clock; std/list and std/str only,
; so the node, a console and the tests read the machine one way. It is judged as the config is
; (config.wisp), in one admission order with the blessings (blessings.wisp).
;
; The machine is the events in scope node/<name>/run, each signed (the store checked the signature at
; admit), with the blessings' steps in node/<name>/blessings, in the order this node admitted them:
;   kind app.run   body "app <name>\nsha256 <hex>\nwhy <text>\n"            run the app <name> on the
;                       package whose sha256 is <hex> (a field blob), under the grants it has
;                  or   "app <name>\nsha256 <hex>\nwhy <text>\n\n<grants>"    and under these grants
;                                                                        from now on
;   kind app.stop  body "app <name>\nwhy <text>\n"                         stop it until the next run
;                                                                        (one by admin or the node key:
;                                                                        until the next run by one)
; An app.run may also say "parts <hex> <hex>...": the package is those blobs, in order, each checked
; against its own sha256 and the whole against sha256. A blob is at most the node's MAX-BLOB (2 MiB:
; a put costs the node some 270x its size in memory, server.wisp), and apps are about 1.7 MB and
; growing, so a bigger package travels in parts rather than the cap rising (tova 1374b6ae). The list
; is in the signed event, so no part can be swapped. At most MAX-PARTS (8: 16 MiB, root's MAX_PACKAGE).
; A body's headers are as the blessings' ("<name> <value>" lines up to the first empty line; of two
; lines with one name, the first counts); the grants are everything after that empty line, text this
; machine doesn't read: the runner's grant list (colinrozzi/root, README "The runner"), from which
; the runner writes the app's manifest itself, within its host's bound (lux 467020d8). <name> is
; [a-z0-9-]{1,32}, a child's name in the runner; <hex> is 64 lowercase hex; why is free text, only
; logged.
;
; Who may (NODE.md 3, colin 084c87a0): a run that gives grants changes what the app may do, so it
; takes admin (or the node key); a run without them, or a stop, changes only its code, so run:<name>
; is enough. A code run for an app no counted step has given grants is ignored. An app stopped by
; admin or the node key (a quarantine) is run again only by admin or the node key: never by the
; run:<name> key, which may be the one it was stopped for (lux 467020d8). Admission order decides, never claimed time: a step is judged against the blessings the
; steps admitted before it left. A step that doesn't count is kept as ignored, with why.
;
; Never going back to a build it replaced is the runner's (it knows what it ran); this machine only
; says what the newest counted steps ask for.
;
;   (runs-new)                         -> no app
;   (runs-step st bst step)            -> (list st2 why): one run step against the blessings state
;                                         bst, why "" when it counted
;   (runs-fold node-key steps)         -> (list st bst judged): blessings and run steps merged in
;                                         admission order; judged is (id why) a run step, in order
;   (runs-apps st)                     -> (name sha run-id grants-id grants stopped parts admin-stop) an
;                                         app, in the order each name was first run; stopped true after
;                                         a stop, admin-stop when admin or the node key stopped it;
;                                         parts its part blobs' sha256s, () when it is one blob
;   (runs-text st)                     -> "app <name> <sha> <run-id> <grants-id> <parts>\n" an app to
;                                         run, "stopped <name> <sha> <stop-id> <grants-id> <parts>\n"
;                                         a stopped one; <parts> the part sha256s joined by ",", or -;
;                                         <grants-id> the run that gave its grants, which the runner
;                                         reads itself (get) and checks against its id
;   (runs-app-name? s)
; A step is (list id author kind body which seq): the event's id, its author's key, its kind, its
; body, "blessings" or "run" (its scope), and its entry in the scope index.
(module runs
  (provide runs-new runs-step runs-fold runs-apps runs-text runs-app-name?)
  (require blessings "./blessings.wisp")
  (require list "std/list.wisp")
  (require str "std/str.wisp")

  ; ── strings ─────────────────────────────────────────────────────────────
  (define code (lambda (s i) (s32 (string-ref s i))))
  (define every-char (lambda (s pred i)
    (if (= i (string-len s)) true (if (pred (code s i)) (every-char s pred (+ i 1)) false))))
  (define hex-char? (lambda (c) (or (and (<= 48 c) (<= c 57)) (and (<= 97 c) (<= c 102)))))
  (define name-char? (lambda (c) (or (and (<= 97 c) (<= c 122)) (and (<= 48 c) (<= c 57)) (= c 45))))
  (define sha? (lambda (s) (and (= (string-len s) 64) (every-char s hex-char? 0))))
  (define MAX-PARTS 8)
  (define nonempty (lambda (xs) (filter (lambda (x) (< 0 (string-len x))) xs)))
  (define all-sha? (lambda (xs) (if (null? xs) true (if (sha? (car xs)) (all-sha? (cdr xs)) false))))
  (define commas (lambda (xs) (fold (lambda (acc x) (if (string=? acc "") x (string-append acc "," x))) "" xs)))
  (define runs-app-name? (lambda (s) (and (< 0 (string-len s)) (<= (string-len s) 32) (every-char s name-char? 0))))

  ; a body's headers: "<name> <value>" lines up to the first empty one; the first of a name counts
  (define head-lines (lambda (body)
    (let (j (string-index body "\n\n" 0))
      (split (if (< j 0) body (substring body 0 j)) "\n"))))
  (define hdr (lambda (body name)
    (let (p (string-append name " "))
      (fold (lambda (acc l) (if (and (string=? acc "") (= (starts-with l p) 1)) (substring l (string-len p) (string-len l)) acc))
            "" (head-lines body)))))
  ; everything after the first empty line, or "" with none
  (define rest-of (lambda (body)
    (let (j (string-index body "\n\n" 0))
      (if (< j 0) "" (substring body (+ j 2) (string-len body))))))

  ; ── the state ───────────────────────────────────────────────────────────
  ; (name sha run-id grants-id grants stopped parts admin-stop), in the order each name was first run
  (define runs-new (lambda () (list)))
  (define runs-apps (lambda (st) st))
  (define app-of (lambda (st name)
    (fold (lambda (acc a) (if (string=? (car a) name) a acc)) (list) st)))
  (define put (lambda (st entry)
    (let (name (car entry))
      (if (null? (app-of st name)) (list-push st entry)
        (map (lambda (a) (if (string=? (car a) name) entry a)) st)))))

  ; ── steps ───────────────────────────────────────────────────────────────
  (define run (lambda (st bst id author body)
    (let (name (hdr body "app"))
      (let (sha (hdr body "sha256"))
        (let (manifest (rest-of body))
          (let (had (app-of st name))
            (let (parts (nonempty (split (hdr body "parts") " ")))
            (if (not (runs-app-name? name)) (list st "app is not a name ([a-z0-9-]{1,32})")
            (if (not (sha? sha)) (list st "sha256 is not 64 lowercase hex")
            (if (not (all-sha? parts)) (list st "a part is not 64 lowercase hex")
            (if (< MAX-PARTS (list-len parts)) (list st "more than 8 parts")
            (if (string=? manifest "")
              (if (not (blessings-allows? bst author (string-append "run:" name)))
                (list st (string-append "the signer may not run " name " (the node key, run:" name " or admin)"))
                (if (null? had) (list st (string-append "no grants for " name " yet: an admin's run gives them first"))
                (if (and (list-get had 7) (not (blessings-allows? bst author "admin")))
                  (list st (string-append "an admin stopped " name ": only admin or the node key runs it again"))
                  (list (put st (list name sha id (list-get had 3) (list-get had 4) false parts false)) ""))))
              (if (not (blessings-allows? bst author "admin"))
                (list st "a run with grants changes them: the node key or admin")
                (list (put st (list name sha id id manifest false parts false)) ""))))))))))))))
  (define stop (lambda (st bst id author body)
    (let (name (hdr body "app"))
      (let (had (app-of st name))
        (if (not (runs-app-name? name)) (list st "app is not a name ([a-z0-9-]{1,32})")
        (if (not (blessings-allows? bst author (string-append "run:" name)))
          (list st (string-append "the signer may not stop " name " (the node key, run:" name " or admin)"))
        (if (null? had) (list st (string-append "no app " name))
          (list (put st (list name (list-get had 1) id (list-get had 3) (list-get had 4) true (list-get had 6)
                              (blessings-allows? bst author "admin"))) ""))))))))
  (define runs-step (lambda (st bst step)
    (let (id (list-get step 0))
      (let (author (list-get step 1))
        (let (kind (list-get step 2))
          (let (body (list-get step 3))
            (if (string=? kind "app.run") (run st bst id author body)
              (if (string=? kind "app.stop") (stop st bst id author body)
                (list st (string-append "not a step: " kind))))))))))
  (define runs-fold (lambda (node-key steps)
    (fold (lambda (acc step)
            (let (st (list-get acc 0))
              (let (bst (list-get acc 1))
                (if (string=? (list-get step 4) "blessings")
                  (list st (car (blessings-step bst step)) (list-get acc 2))
                  (let (r (runs-step st bst step))
                    (list (car r) bst (list-push (list-get acc 2) (list (car step) (list-get r 1)))))))))
          (list (runs-new) (blessings-new node-key) (list)) steps)))

  (define runs-text (lambda (st)
    (fold (lambda (acc a)
            (string-append acc (if (list-get a 5) "stopped " "app ") (car a) " " (list-get a 1) " "
                           (list-get a 2) " " (list-get a 3) " "
                           (if (null? (list-get a 6)) "-" (commas (list-get a 6))) "\n"))
          "" st)))
)
