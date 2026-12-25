#! /usr/bin/env chez --program
(import (chezscheme) (nom base))

(define checks 0)

(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'base-tests "check failed" label actual 'expected expected)))

(define (rejects? thunk)
  (guard [condition (else #t)]
    (thunk)
    #f))

(check
 'sha256-empty
 (sha256-hex (string->utf8 ""))
 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

(check
 'sha256-abc
 (sha256-hex (string->utf8 "abc"))
 "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

(check
 'canonical-round-trip
 (read-canonical "(message 1 \"hello\" (cost 42 unknown))")
 '(message 1 "hello" (cost 42 unknown)))

(check
 'canonical-write
 (canonical-string '(message 1 "hello" (cost 42 unknown)))
 "(message 1 \"hello\" (cost 42 unknown))")

(check 'valid-id (valid-id? "session:one/request-2") #t)
(check 'invalid-id (valid-id? "../escape") #f)

(check
 'hex-round-trip
 (hex->bytevector (bytevector->hex #vu8(0 1 127 128 255)))
 #vu8(0 1 127 128 255))

(check
 'stable-domain
 (domain-hash 'nom.test.v1 "a" 1)
 (domain-hash 'nom.test.v1 "a" 1))

(let ([cycle (cons 'cycle '())])
  (set-cdr! cycle cycle)
  (check 'canonical-cycle-rejected (canonical-datum? cycle) #f))

(let ([shared (list 'shared)])
  (check
   'canonical-shared-pairs-accepted
   (canonical-datum? (list shared shared))
   #t))

(check
 'tagged-list-match
 (match-tagged-list
  '(fold-retry 2 2 "generation" 0)
  [(fold-retry version attempt generation manual-generation)
   (list version attempt generation manual-generation)]
  [else #f])
 '(2 2 "generation" 0))

(check
 'tagged-list-mismatch
 (match-tagged-list
  '(another-tag 1)
  [(fold-retry version) version]
  [else 'mismatch])
 'mismatch)

(check
 'tagged-list-alternatives
 (match-tagged-list
  '(second 42)
  [(first value) `(wrong ,value)]
  [(second value) `(right ,value)]
  [else 'mismatch])
 '(right 42))

(let loop ([depth 0] [value 'leaf])
  (if (= depth 1025)
      (check 'canonical-depth-bounded (canonical-datum? value) #f)
      (loop (+ depth 1) (list value))))

;; What a datum costs, reported rather than merely compared against the
;; limits. Two bounds decide whether a value can be durable data, and a
;; projection assembling a page out of entries has to spend from both -- so
;; both have to be visible, and the reason both exist is that neither predicts
;; the other.
(let-values ([(nodes bytes) (canonical-cost '(1 1 1 1 1 1 1 1 1 1))])
  ;; Ten integers: ten value nodes, nine spine nodes past the head, one node
  ;; for the list itself. Ten digits, plus two bytes for the list.
  (check 'canonical-cost-counts-nodes nodes 20)
  (check 'canonical-cost-counts-bytes bytes 12))

;; A list of small integers spends nodes about twice as fast as bytes, so it
;; runs out of nodes at a fortieth of the byte limit. Anything budgeting by
;; bytes alone would call these data affordable and then fail to render them.
(define (integer-list count)
  (let loop ([n 0] [acc '()])
    (if (= n count) acc (loop (+ n 1) (cons 1 acc)))))
(let-values ([(nodes bytes) (canonical-cost (integer-list 40000))])
  (check 'a-node-heavy-datum-is-cheap-in-bytes (< bytes 50000) #t)
  (check 'and-expensive-in-nodes (> nodes 79000) #t))
(check 'the-node-bound-refuses-what-the-byte-bound-would-allow
       (canonical-datum? (integer-list 60000))
       #f)

;; The converse shape, so neither check passes by accident: one long string
;; spends a node and nearly the whole byte limit.
(let-values ([(nodes bytes) (canonical-cost (make-string 900000 #\x))])
  (check 'a-byte-heavy-datum-is-cheap-in-nodes (< nodes 10) #t)
  (check 'and-expensive-in-bytes (> bytes 900000) #t))

;; `canonical-cost` reports #f for what `canonical-datum?` refuses; the
;; predicate is the cost function with the numbers thrown away.
(let-values ([(nodes bytes) (canonical-cost 'ok)])
  (check 'a-canonical-datum-has-a-cost (and nodes bytes #t) #t))
(let-values ([(nodes bytes) (canonical-cost (lambda (x) x))])
  (check 'a-non-canonical-datum-has-none (list nodes bytes) '(#f #f)))

(define oversized-leaf (make-string (+ (* 1024 1024) 1) #\x))
(check
 'canonical-string-leaf-byte-bounded
 (canonical-datum? oversized-leaf)
 #f)
(check
 'canonical-decoder-byte-bounded-before-read
 (rejects?
  (lambda ()
    (read-canonical
     (string-append "\"" oversized-leaf "\""))))
 #t)
(check
 'canonical-bignum-digit-bounded
 (canonical-datum? (expt 10 4096))
 #f)

;; The digit bound must apply to the encoded text, not to an already-decoded
;; number. Scheme's reader honors exponent syntax, so these thirteen bytes name
;; a bignum with a billion digits; decoding first and bounding afterwards did
;; not finish in 120 s, which wedges replay, every `nom serve` protocol line,
;; and artifact text. The assertion here is the elapsed time: producing the
;; right answer eventually is exactly what the defect already did.
(define bignum-start (real-time))
(check
 'canonical-exponent-rejected
 (rejects? (lambda () (read-canonical "#e1e999999999")))
 #t)
(check
 'canonical-exponent-rejected-promptly
 (< (- (real-time) bignum-start) 1000)
 #t)
(check
 'canonical-digit-bounded-before-decoding
 (rejects?
  (lambda ()
    (read-canonical (string-append "1" (make-string 4096 #\0)))))
 #t)

;; Syntax the reader accepts that is outside the durable language. Datum labels
;; and record syntax previously reached canonical-datum?, and `#!` directives
;; reached the reader itself.
(for-each
 (lambda (encoded)
   (check
    (string->symbol (string-append "canonical-reader-syntax-" encoded))
    (rejects? (lambda () (read-canonical encoded)))
    #t))
 '("#0=(a #0#)" "#!eof" "#!r6rs 1" "#(1 2)" "'a" "`a" ",a" "#\\a" "#x10"
   "1.5" "1/2" "1e10" "#e1e5" "|sym|" ";comment" "(a . b)" "#true"))

;; Whitespace and spelling are part of canonical form, not incidental.
(for-each
 (lambda (encoded)
   (check
    (string->symbol (string-append "canonical-non-canonical-" encoded))
    (rejects? (lambda () (read-canonical encoded)))
    #t))
 '("( a)" "(a  b)" "(a )" " a" "a " "007" "-0" "+1" "(a" "\"a"))

;; Everything `write` emits for a canonical value must decode back to it,
;; including the escapes it uses for control characters and for symbols whose
;; names would otherwise read as numbers.
(for-each
 (lambda (value)
   (check 'canonical-write-grammar-round-trip
          (read-canonical (canonical-string value))
          value))
 (append
  (list '() #t #f 0 1 -1 (expt 10 100) (- (expt 10 100))
        'abc 'a.b 'a/b 'a:b 'a? 'a! 'a* '- '+ '* '... '_
        (string->symbol "1abc") (string->symbol "+1") (string->symbol "-1")
        (string->symbol ".") (string->symbol "1")
        "" "a\"b" "a\\b" "h\x00e9;llo"
        (string (integer->char #x10FFFF))
        '(a (b (c (d ()))) "x" -7 #t #f))
  (let loop ([code 0] [accumulated '()])
    (cond
     [(= code 256) (reverse accumulated)]
     [else (loop (+ code 1)
                 (cons (string (integer->char code)) accumulated))]))))

(printf "PASS base: ~d checks\n" checks)
