; tests/blessings-cases.wisp — the blessings machine (src/node/blessings.wisp), pure: steps in, state
; and verdicts out. tests/test-blessings puts this file beside blessings.wisp and requires it;
; (blessings-cases) is the summary, "ok <n>" or the failures, one a line.
(module blessings-cases
(provide blessings-cases)
(require blessings "./blessings.wisp")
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
(define DEP (K "d"))
(define X (K "e"))
(define NEW (K "f"))
(define step (lambda (id author kind body) (list id author kind body)))
(define bless (lambda (id author key kinds) (step id author "node.bless" (string-append "key " key "\nkinds " kinds "\n"))))
(define revoke (lambda (id author key kinds)
  (step id author "node.revoke" (string-append "key " key "\n" (if (string=? kinds "") "" (string-append "kinds " kinds "\n"))))))
(define rotate (lambda (id author key new) (step id author "node.rotate" (string-append "key " key "\nnew " new "\n"))))
(define run (lambda (steps) (blessings-fold NODE steps)))
(define state (lambda (steps) (car (run steps))))
(define why (lambda (steps id)
  (fold (lambda (acc j) (if (string=? (car j) id) (list-get j 1) acc)) "?" (list-get (run steps) 1))))
(define BOOT (list (bless "b1" NODE COLIN "admin")))

; the node key may make any change, with nothing blessed
(check "the node key may do anything" (and (blessings-allows? (blessings-new NODE) NODE "admin") (blessings-allows? (blessings-new NODE) NODE "run:app")))
(check "an unblessed key may do nothing" (not (blessings-allows? (blessings-new NODE) COLIN "peers")))

; bless
(check "the node key blesses" (string=? (why BOOT "b1") ""))
(check "admin may make any change" (and (blessings-allows? (state BOOT) COLIN "peers") (blessings-allows? (state BOOT) COLIN "run:anything")))
(define S2 (list-push BOOT (bless "b2" COLIN DEP "run:app peers")))
(check "an admin key blesses" (string=? (why S2 "b2") ""))
(check "run:app allows run:app" (blessings-allows? (state S2) DEP "run:app"))
(check "run:app doesn't allow run:other" (not (blessings-allows? (state S2) DEP "run:other")))
(check "nor admin" (not (blessings-allows? (state S2) DEP "admin")))
(check "blessing adds to a key's kinds" (= (list-len (blessings-kinds (state (list-push S2 (bless "b3" COLIN DEP "fields"))) DEP)) 3))
(check "blessings-text" (string=? (blessings-text (state S2))
  (string-append "node " NODE "\n" COLIN " admin\n" DEP " run:app peers\n")))

; an unblessed key, and run:NAME, can't bless
(define S3 (list-push BOOT (bless "u" X X "admin")))
(check "an unblessed key can't bless" (and (not (string=? (why S3 "u") "")) (not (blessings-allows? (state S3) X "admin"))))
(define S4 (list-push S2 (bless "r" DEP X "admin")))
(check "run:NAME can't bless" (and (not (string=? (why S4 "r") "")) (null? (blessings-kinds (state S4) X))))
(check "run:NAME can't bless itself admin" (not (blessings-allows? (state (list-push S2 (bless "r2" DEP DEP "admin"))) DEP "admin")))
(check "peers can't revoke" (blessings-allows? (state (list-push S2 (revoke "r3" DEP COLIN "all"))) COLIN "admin"))
(check "a bad kind is ignored" (string=? (why (list-push BOOT (bless "k" COLIN X "admin root")) "k") "no kind root"))
(check "run: needs a name" (not (blessing-kind? "run:")))
(check "the node key isn't blessed" (not (string=? (why (list-push BOOT (bless "n" COLIN NODE "peers")) "n") "")))

; admission order: a key blessed later can't act earlier
(define S5 (list (bless "early" COLIN X "peers") (bless "b1" NODE COLIN "admin")))
(check "a step before its signer's blessing doesn't count" (and (not (string=? (why S5 "early") "")) (null? (blessings-kinds (state S5) X))))
(check "blessings-valid? is the state the earlier steps left"
  (and (not (blessings-valid? NODE (list) COLIN "peers")) (blessings-valid? NODE BOOT COLIN "peers")))

; revoke
(define S6 (list-push S2 (revoke "v1" COLIN DEP "peers")))
(check "a revoke of a kind takes only it" (and (not (blessings-allows? (state S6) DEP "peers")) (blessings-allows? (state S6) DEP "run:app")))
(define S7 (list-push S2 (revoke "v2" COLIN DEP "all")))
(check "a revoke of all takes everything, and retires" (and (null? (blessings-kinds (state S7) DEP)) (blessings-retired? (state S7) DEP)))
(check "a revoked key's later steps don't count" (not (string=? (why (list-push S7 (rotate "v3" DEP DEP NEW)) "v3") "")))
(check "a revoked key's later changes aren't valid" (not (blessings-valid? NODE S7 DEP "run:app")))
(check "a retired key is never blessed again" (and (not (string=? (why (list-push S7 (bless "v4" COLIN DEP "peers")) "v4") ""))
  (null? (blessings-kinds (state (list-push S7 (bless "v4" COLIN DEP "peers"))) DEP))))
(check "the node key can't be revoked" (not (string=? (why (list-push BOOT (revoke "v5" COLIN NODE "all")) "v5") "")))
(check "an admin revokes another admin" (null? (blessings-kinds (state (list (bless "a" NODE COLIN "admin") (bless "b" NODE X "admin") (revoke "c" X COLIN "all"))) COLIN)))
(define S8 (list-push S6 (revoke "v6" COLIN DEP "run:app")))
(check "a revoke of its last kind leaves a key unblessed, not retired" (and (null? (blessings-kinds (state S8) DEP)) (not (blessings-retired? (state S8) DEP))))

; a revoke must name its kinds: retiring can't be undone (lux)
(check "a revoke with no kinds is ignored" (and (string=? (why (list-push S2 (revoke "n1" COLIN DEP "")) "n1") "no kinds (name them, or all)")
  (not (blessings-retired? (state (list-push S2 (revoke "n1" COLIN DEP ""))) DEP))
  (blessings-allows? (state (list-push S2 (revoke "n1" COLIN DEP ""))) DEP "run:app")))
(check "a revoke with an empty kinds is ignored" (not (blessings-retired? (state (list-push S2 (revoke "n2" COLIN DEP " "))) DEP)))
(check "a revoke with a garbled kind is ignored, whole"
  (and (string=? (why (list-push S2 (revoke "n3" COLIN DEP "peers ru:n")) "n3") "no kind ru:n")
       (blessings-allows? (state (list-push S2 (revoke "n3" COLIN DEP "peers ru:n"))) DEP "peers")))
(check "all with other kinds is no kind" (not (blessings-retired? (state (list-push S2 (revoke "n4" COLIN DEP "all peers"))) DEP)))
(check "all isn't a kind to bless" (string=? (why (list-push BOOT (bless "n5" COLIN X "all")) "n5") "no kind all"))

; a step signed by another node's key, in this node's scope: just a key with no blessing here
(define OTHER (K "9"))
(check "another node's key can't bless here" (and (not (string=? (why (list-push BOOT (bless "o" OTHER X "admin")) "o") ""))
  (null? (blessings-kinds (state (list-push BOOT (bless "o" OTHER X "admin"))) X))))
(check "nor revoke" (blessings-allows? (state (list-push BOOT (revoke "o2" OTHER COLIN "all"))) COLIN "admin"))

; two key headers: the first counts
(define DUP (list-push BOOT (step "d" COLIN "node.bless" (string-append "key " X "\nkey " DEP "\nkinds peers\n"))))
(check "of two key headers, the first counts" (and (blessings-allows? (state DUP) X "peers") (not (blessings-allows? (state DUP) DEP "peers"))))
(define DUPK (list-push BOOT (step "d2" COLIN "node.bless" (string-append "key " X "\nkinds peers\nkinds admin\n"))))
(check "and of two kinds headers" (and (blessings-allows? (state DUPK) X "peers") (not (blessings-allows? (state DUPK) X "admin"))))
(define DUPB (list-push BOOT (step "d3" COLIN "node.bless" (string-append "key " X "\nkinds peers\n\nkinds admin\n"))))
(check "and nothing after the empty line is a header" (not (blessings-allows? (state DUPB) X "admin")))

; rotate
(define S9 (list-push S2 (rotate "o1" DEP DEP NEW)))
(check "a rotate moves a key's blessings" (and (string=? (why S9 "o1") "") (blessings-allows? (state S9) NEW "run:app")
  (null? (blessings-kinds (state S9) DEP)) (blessings-retired? (state S9) DEP)))
(check "a rotate is signed by the key itself" (not (string=? (why (list-push S2 (rotate "o2" COLIN DEP NEW)) "o2") "")))
(check "an unblessed key can't rotate" (not (string=? (why (list-push BOOT (rotate "o3" X X NEW)) "o3") "")))
(check "a rotated key can't rotate again" (not (string=? (why (list-push S9 (rotate "o4" DEP DEP X)) "o4") "")))
(check "nor rotate back to a retired key" (not (string=? (why (list-push S9 (rotate "o5" NEW NEW DEP)) "o5") "")))
(define S10 (list (bless "b1" NODE COLIN "admin") (bless "p" COLIN DEP "run:app") (bless "q" COLIN X "peers") (rotate "o7" DEP DEP X)))
(check "a rotate onto a key that holds a blessing is ignored (lux)"
  (and (string=? (why S10 "o7") "new holds a blessing already") (blessings-allows? (state S10) DEP "run:app")
       (not (blessings-allows? (state S10) X "run:app")) (not (blessings-retired? (state S10) DEP))))
(check "the new key's blessings count from the rotate" (not (string=? (why (list (rotate "o6" DEP DEP NEW) (bless "x" NODE DEP "admin") (bless "y" NEW X "peers")) "y") "")))

; other kinds in the scope
(check "an event that isn't a step is ignored" (string=? (why (list-push BOOT (step "z" COLIN "x.note" "hi")) "z") "not a step: x.note"))

; the bootstrap's site value
(check "site: -" (match (blessings-parse-site "-") ((ok xs) (null? xs)) ((err e) false)))
(check "site: two keys" (match (blessings-parse-site (string-append COLIN "=admin," DEP "=run:app+peers"))
  ((ok xs) (and (= (list-len xs) 2) (= (list-len (list-get (list-get xs 1) 1)) 2))) ((err e) false)))
(check "site: a bad key" (match (blessings-parse-site "colin=admin") ((ok xs) false) ((err e) true)))
(check "site: a bad kind" (match (blessings-parse-site (string-append COLIN "=root")) ((ok xs) false) ((err e) true)))
(check "site: no kinds" (match (blessings-parse-site (string-append COLIN "=")) ((ok xs) false) ((err e) true)))

(define blessings-cases (lambda ()
  (if (string=? (vector-ref FAILS 0) "") (string-append "ok " (num->str (vector-ref FAILS 1))) (vector-ref FAILS 0))))
)
