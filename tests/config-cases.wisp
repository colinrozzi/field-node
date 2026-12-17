; tests/config-cases.wisp — the config machine (src/node/config.wisp), pure: blessings and config
; steps in, the peers and verdicts out. tests/test-config puts this file beside config.wisp and
; blessings.wisp and requires it; (config-cases) is the summary, "ok <n>" or the failures, one a line.
(module config-cases
(provide config-cases)
(require config "./config.wisp")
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
(define OPS (K "d"))
(define DEP (K "e"))
(define PK (K "f"))
; steps carry their scope index entry: SEQ counts up as they are made
(define SEQ (vector 0))
(define seq (lambda () (begin (vector-set! SEQ 0 (+ (vector-ref SEQ 0) 1)) (vector-ref SEQ 0))))
(define bstep (lambda (id author kind body) (list id author kind body "blessings" (seq))))
(define cstep (lambda (id author kind body) (list id author kind body "config" (seq))))
(define bless (lambda (id author key kinds) (bstep id author "node.bless" (string-append "key " key "\nkinds " kinds "\n"))))
(define revoke (lambda (id author key kinds) (bstep id author "node.revoke" (string-append "key " key "\nkinds " kinds "\n"))))
(define add (lambda (id author name addr key) (cstep id author "peer.add" (string-append "name " name "\naddr " addr "\nkey " key "\n"))))
(define remove (lambda (id author name) (cstep id author "peer.remove" (string-append "name " name "\n"))))
(define run (lambda (steps after) (config-fold NODE steps after)))
(define text (lambda (steps after) (config-text (car (run steps after)) after)))
(define why (lambda (steps id)
  (fold (lambda (acc j) (if (string=? (car j) id) (list-get j 1) acc)) "?" (list-get (run steps 0) 2))))

(define BOOT (list (bless "b1" NODE COLIN "admin") (bless "b2" COLIN OPS "peers") (bless "b3" COLIN DEP "run:app")))
(check "no step: no peer changed, after 0" (string=? (text BOOT 0) "after 0\n"))

; add, by the node key, an admin and a peers key
(define S1 (append BOOT (list (add "c1" NODE "s3" "tls:new.example.com:new.example.com:7443" PK)
                              (add "c2" COLIN "s4" "10.0.0.4:7800" "-")
                              (add "c3" OPS "s5" "s5.example.com:7443" PK))))
(check "the node key, admin and peers may add"
  (string=? (text S1 0) (string-append "after 0\npeer s3 tls:new.example.com:new.example.com:7443 " PK "\npeer s4 10.0.0.4:7800 -\npeer s5 s5.example.com:7443 " PK "\n")))
(check "each counted" (and (string=? (why S1 "c1") "") (string=? (why S1 "c2") "") (string=? (why S1 "c3") "")))

; remove, and add again in place
(define S2 (append S1 (list (remove "c4" OPS "s4") (remove "c5" OPS "args-peer") (add "c6" OPS "s3" "s3.example.com:7443" "-"))))
(check "remove keeps the name, as removed; a name the config never added too; add replaces in place"
  (string=? (text S2 0) (string-append "after 0\npeer s3 s3.example.com:7443 -\nremoved s4\npeer s5 s5.example.com:7443 " PK "\nremoved args-peer\n")))

; who may not
(define X (K "a"))
(define S3 (append S2 (list (add "c7" X "evil" "1.2.3.4:1" PK) (add "c8" DEP "evil" "1.2.3.4:1" PK))))
(check "an unblessed signer is ignored" (string=? (why S3 "c7") "the signer may not change peers (the node key, peers or admin)"))
(check "a run:NAME-only key is ignored" (string=? (why S3 "c8") "the signer may not change peers (the node key, peers or admin)"))
(check "and changes nothing" (string=? (text S3 0) (text S2 0)))

; admission order: a revoke admitted before the step counts, whatever the step claims
(define S4 (append S2 (list (revoke "b4" COLIN OPS "peers") (add "c9" OPS "late" "1.2.3.4:1" PK))))
(check "a step admitted after its signer's revoke doesn't count" (string=? (why S4 "c9") "the signer may not change peers (the node key, peers or admin)"))
(define S5 (append S2 (list (bless "b5" X OPS "peers") (revoke "b6" COLIN OPS "peers") (bless "b7" X OPS "peers") (add "c10" OPS "late" "1.2.3.4:1" PK))))
(check "a bless the blessings ignore (an unblessed signer) blesses nothing" (string=? (why S5 "c10") "the signer may not change peers (the node key, peers or admin)"))

; malformed steps
(define S6 (append BOOT (list (add "d1" NODE "a-push" "1.2.3.4:1" PK) (add "d2" NODE "UP" "1.2.3.4:1" PK)
                              (add "d3" NODE "a" "1.2.3.4" PK) (add "d4" NODE "a" "tls:x:1.2.3.4:1:key" PK)
                              (add "d5" NODE "a" "1.2.3.4:1" "abc") (add "d6" NODE "a" "h\"x:1" PK)
                              (add "d7" NODE "a" "1.2.3.4:123456" PK) (cstep "d8" NODE "peer.rename" "name a\n")
                              (cstep "d9" NODE "node.bless" (string-append "key " X "\nkinds admin\n")))))
(check "a name ending -push" (string=? (why S6 "d1") "name is not a peer name (a-z 0-9 . _ -, not ending -push)"))
(check "a name with capitals" (string=? (why S6 "d2") "name is not a peer name (a-z 0-9 . _ -, not ending -push)"))
(check "an addr with no port" (string=? (why S6 "d3") "addr is not host:port or tls:<sni>:<host>:<port>"))
(check "a tls addr with a key name in it" (string=? (why S6 "d4") "addr is not host:port or tls:<sni>:<host>:<port>"))
(check "a key that isn't 64 hex or -" (string=? (why S6 "d5") "key is not 64 hex or -"))
(check "a host with a quote" (string=? (why S6 "d6") "addr is not host:port or tls:<sni>:<host>:<port>"))
(check "a port of 6 digits" (string=? (why S6 "d7") "addr is not host:port or tls:<sni>:<host>:<port>"))
(check "ports 0, 65536 and 07800 aren't; 1 and 65535 are"
  (and (not (config-addr? "h:0")) (not (config-addr? "h:65536")) (not (config-addr? "h:07800")) (not (config-addr? "h:99999"))
       (config-addr? "h:1") (config-addr? "h:65535") (config-addr? "tls:h:h:7443")))
(check "a kind that isn't a step" (string=? (why S6 "d8") "not a step: peer.rename"))
(check "a node.bless in the config scope is not a blessing" (and (string=? (why S6 "d9") "not a step: node.bless") (string=? (text S6 0) "after 0\n")))
(check "of two lines with one name, the first counts"
  (string=? (text (append BOOT (list (cstep "e1" NODE "peer.add" (string-append "name a\nname b\naddr h:1\nkey -\n")))) 0) "after 0\npeer a h:1 -\n"))

; after: the reset point. Steps at or before it don't count; the blessings before it still do
(define S7 (append BOOT (list (add "f1" NODE "old" "h:1" "-"))))
(define AT (vector-ref SEQ 0))
(define S8 (append S7 (list (add "f2" OPS "new" "h:2" "-"))))
(check "after a reset, only the steps after it count (OPS blessed before it)" (string=? (text S8 AT) (string-append "after " (num->str AT) "\npeer new h:2 -\n")))
(check "and the ones before aren't judged" (null? (filter (lambda (j) (string=? (car j) "f1")) (list-get (run S8 AT) 2))))
(check "config-after reads the file's" (and (= (config-after (text S8 AT)) AT) (= (config-after "") -1) (= (config-after "peer a h:1 -\n") -1) (= (config-after "after x\n") -1)))

(define config-cases (lambda ()
  (if (string=? (vector-ref FAILS 0) "") (string-append "ok " (num->str (vector-ref FAILS 1))) (vector-ref FAILS 0))))
)
