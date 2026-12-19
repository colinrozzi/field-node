; tests/runs-cases.wisp — the runs machine (src/node/runs.wisp), pure: blessings and run steps in,
; the apps and verdicts out. tests/test-runs puts this file beside runs.wisp and blessings.wisp and
; requires it; (runs-cases) is the summary, "ok <n>" or the failures, one a line.
(module runs-cases
(provide runs-cases)
(require runs "./runs.wisp")
(require list "std/list.wisp")
(define num->str (lambda (n)
  (if (< n 10) (substring "0123456789" n (+ n 1)) (string-append (num->str (/ n 10)) (num->str (- n (* 10 (/ n 10))))))))
(define FAILS (vector "" 0))
(define check (lambda (name c)
  (begin
    (vector-set! FAILS 1 (+ (vector-ref FAILS 1) 1))
    (if c "" (vector-set! FAILS 0 (string-append (vector-ref FAILS 0) "FAIL " name "\n"))))))
(define Z "000000000000000000000000000000000000000000000000000000000000000")
(define K (lambda (c) (string-append Z c)))
(define NODE (K "0"))
(define COLIN (K "c"))
(define DEP (K "e"))
(define X (K "a"))
(define SHA1 (K "1"))
(define SHA2 (K "2"))
(define SHA3 (K "3"))
(define M1 "init start package-start.wisp\n")
(define M2 "init start package-start.wisp\nlisten 127.0.0.1:9000\n")
(define SEQ (vector 0))
(define seq (lambda () (begin (vector-set! SEQ 0 (+ (vector-ref SEQ 0) 1)) (vector-ref SEQ 0))))
(define bstep (lambda (id author kind body) (list id author kind body "blessings" (seq))))
(define rstep (lambda (id author kind body) (list id author kind body "run" (seq))))
(define bless (lambda (id author key kinds) (bstep id author "node.bless" (string-append "key " key "\nkinds " kinds "\n"))))
(define revoke (lambda (id author key kinds) (bstep id author "node.revoke" (string-append "key " key "\nkinds " kinds "\n"))))
(define code (lambda (id author app sha) (rstep id author "app.run" (string-append "app " app "\nsha256 " sha "\nwhy merge abc\n"))))
(define give (lambda (id author app sha m) (rstep id author "app.run" (string-append "app " app "\nsha256 " sha "\nwhy grants\n\n" m))))
(define stop (lambda (id author app) (rstep id author "app.stop" (string-append "app " app "\nwhy a person's choice\n"))))
(define run (lambda (steps) (runs-fold NODE steps)))
(define text (lambda (steps) (runs-text (car (run steps)))))
(define grants (lambda (steps app)
  (fold (lambda (acc a) (if (string=? (car a) app) (list-get a 4) acc)) "none" (runs-apps (car (run steps))))))
(define why (lambda (steps id)
  (fold (lambda (acc j) (if (string=? (car j) id) (list-get j 1) acc)) "?" (list-get (run steps) 2))))

(define BOOT (list (bless "b1" NODE COLIN "admin") (bless "b2" COLIN DEP "run:app")))
(check "no step: no app" (string=? (text BOOT) ""))

; an admin gives the app its grants and first build; run:app ships code under them
(define S1 (append BOOT (list (give "r1" COLIN "app" SHA1 M1) (code "r2" DEP "app" SHA2))))
(check "an admin's run gives the grants, and the run:app key's code run counts"
  (and (string=? (why S1 "r1") "") (string=? (why S1 "r2") "")))
(check "the app runs the code run's sha under the admin's manifest"
  (string=? (text S1) (string-append "app app " SHA2 " r2 r1 -\n")))
(check "the app keeps the admin's grants text" (string=? (grants S1 "app") M1))

; run:app may not change the grants; an admin may, and the new manifest holds from then on
(define S2 (append S1 (list (give "r3" DEP "app" SHA3 M2) (give "r4" COLIN "app" SHA2 M2) (code "r5" DEP "app" SHA3))))
(check "a run:app key's run with a manifest is ignored"
  (string=? (why S2 "r3") "a run with grants changes them: the node key or admin"))
(check "an admin changes the grants on the same sha, and code runs keep them"
  (and (string=? (why S2 "r4") "") (string=? (text S2) (string-append "app app " SHA3 " r5 r4 -\n")) (string=? (grants S2 "app") M2)))
(check "the node key may do either"
  (string=? (text (append BOOT (list (give "n1" NODE "web" SHA1 M1) (code "n2" NODE "web" SHA2))))
            (string-append "app web " SHA2 " n2 n1 -\n")))

; who may not
(define S3 (append S1 (list (code "x1" X "app" SHA3) (give "x2" X "app" SHA3 M2) (code "x3" DEP "other" SHA3) (stop "x4" X "app"))))
(check "an unblessed signer's code run is ignored" (string=? (why S3 "x1") (string-append "the signer may not run app (the node key, run:app or admin)")))
(check "an unblessed signer's grants run too" (string=? (why S3 "x2") "a run with grants changes them: the node key or admin"))
(check "run:app can't run another app" (string=? (why S3 "x3") "the signer may not run other (the node key, run:other or admin)"))
(check "nor can a stranger stop it" (string=? (why S3 "x4") "the signer may not stop app (the node key, run:app or admin)"))
(check "and none of it changes the apps" (string=? (text S3) (text S1)))

; admission order: a revoke admitted before the step counts, whatever the step claims
(define S4 (append S1 (list (revoke "b3" COLIN DEP "run:app") (code "r6" DEP "app" SHA3))))
(check "a code run admitted after its signer's revoke doesn't count"
  (and (string=? (why S4 "r6") "the signer may not run app (the node key, run:app or admin)") (string=? (text S4) (text S1))))

; a code run before any grants
(check "a code run for an app with no grants yet is ignored"
  (string=? (why (append BOOT (list (code "g1" DEP "app" SHA1))) "g1") "no grants for app yet: an admin's run gives them first"))

; stop, and run again
(define S5 (append S1 (list (stop "s1" DEP "app"))))
(check "run:app stops it: stopped, its sha and manifest kept" (string=? (text S5) (string-append "stopped app " SHA2 " s1 r1 -\n")))
(check "a code run starts it again" (string=? (text (append S5 (list (code "s2" DEP "app" SHA2)))) (string-append "app app " SHA2 " s2 r1 -\n")))
; an admin's stop (a quarantine) is undone only by admin or the node key (lux 467020d8)
(define S5A (append S1 (list (stop "q1" COLIN "app") (code "q2" DEP "app" SHA3))))
(check "run:app can't start an app an admin stopped"
  (and (string=? (why S5A "q2") "an admin stopped app: only admin or the node key runs it again")
       (string=? (text S5A) (string-append "stopped app " SHA2 " q1 r1 -\n"))))
(check "an admin's code run does, and run:app may ship again after"
  (let (S (append S5A (list (code "q3" COLIN "app" SHA3) (code "q4" DEP "app" SHA1))))
    (and (string=? (why S "q3") "") (string=? (why S "q4") "") (string=? (text S) (string-append "app app " SHA1 " q4 r1 -\n")))))
(check "so does the node key's"
  (string=? (why (append S5A (list (code "q5" NODE "app" SHA3))) "q5") ""))
(check "a run:app stop is undone by run:app"
  (string=? (why (append S1 (list (stop "q6" DEP "app") (code "q7" DEP "app" SHA3))) "q7") ""))
(check "a stop of an app never run is ignored" (string=? (why (append BOOT (list (stop "s3" NODE "app"))) "s3") "no app app"))

; parts: a package in several blobs, listed in the signed event
(define P1 (rstep "p1" DEP "app.run" (string-append "app app\nsha256 " SHA3 "\nparts " SHA1 " " SHA2 "\nwhy big\n")))
(check "a code run with parts lists them" (string=? (text (append S1 (list P1))) (string-append "app app " SHA3 " p1 r1 " SHA1 "," SHA2 "\n")))
(check "a part that isn't a sha"
  (string=? (why (append S1 (list (rstep "p2" DEP "app.run" (string-append "app app\nsha256 " SHA3 "\nparts " SHA1 " xyz\n")))) "p2") "a part is not 64 lowercase hex"))
(check "more than 8 parts"
  (string=? (why (append S1 (list (rstep "p3" DEP "app.run" (string-append "app app\nsha256 " SHA3 "\nparts "
              SHA1 " " SHA1 " " SHA1 " " SHA1 " " SHA1 " " SHA1 " " SHA1 " " SHA1 " " SHA1 "\n")))) "p3") "more than 8 parts"))

; malformed steps
(define S6 (append BOOT (list (code "d1" NODE "App" SHA1) (code "d2" NODE "a.b" SHA1) (code "d3" NODE "app" "abc")
                              (code "d4" NODE "app" (string-append Z "A")) (rstep "d5" NODE "app.restart" "app app\n")
                              (rstep "d6" NODE "node.bless" (string-append "key " X "\nkinds admin\n"))
                              (code "d7" NODE "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" SHA1))))
(check "a name with capitals" (string=? (why S6 "d1") "app is not a name ([a-z0-9-]{1,32})"))
(check "a name with a dot" (string=? (why S6 "d2") "app is not a name ([a-z0-9-]{1,32})"))
(check "a sha that isn't 64 hex" (string=? (why S6 "d3") "sha256 is not 64 lowercase hex"))
(check "a sha in capitals" (string=? (why S6 "d4") "sha256 is not 64 lowercase hex"))
(check "a kind that isn't a step" (string=? (why S6 "d5") "not a step: app.restart"))
(check "a node.bless in the run scope is not a blessing" (string=? (why S6 "d6") "not a step: node.bless"))
(check "a name of 33" (string=? (why S6 "d7") "app is not a name ([a-z0-9-]{1,32})"))
(check "and none of them runs anything" (string=? (text S6) ""))
(check "of two lines with one name, the first counts"
  (string=? (text (append BOOT (list (rstep "e1" NODE "app.run" (string-append "app a\napp b\nsha256 " SHA1 "\n\n" M1)))))
            (string-append "app a " SHA1 " e1 e1 -\n")))

(define runs-cases (lambda ()
  (if (string=? (vector-ref FAILS 0) "") (string-append "ok " (num->str (vector-ref FAILS 1))) (vector-ref FAILS 0))))
)
