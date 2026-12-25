#!r6rs
(import (chezscheme) (nom json))

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'json-tests "check failed" name actual 'expected expected)))

(define document
  (make-json-object
   `(("z" ,(make-json-array (list 1 #t #f json-null "λ")))
     ("a" ,(make-json-object '(("quote" "\"\n")))))))

(define encoded
  "{\"a\":{\"quote\":\"\\\"\\n\"},\"z\":[1,true,false,null,\"λ\"]}")

(check 'canonical-write (json-write document) encoded)
(check 'round-trip (json-write (json-read encoded)) encoded)
(check 'unicode-escape
       (json-object-ref (json-read "{\"x\":\"\\ud83e\\uddec\"}") "x")
       "🧬")
(check 'empty-array
       (json-array-values (json-read "[]"))
       '())
(check 'empty-object
       (json-object-members (json-read "{}"))
       '())
(check 'bytes
       (json-write (json-read-bytes (json-write-bytes document)))
       encoded)

(define (rejects? text)
  (guard [condition (else #t)]
    (json-read text)
    #f))

(define (rejects-bytes? bytes)
  (guard [condition (else #t)]
    (json-read-bytes bytes)
    #f))

;; `utf8->string` repairs invalid sequences with U+FFFD rather than rejecting
;; them. A provider response that is not valid UTF-8 must fail at the decode
;; boundary instead of being silently corrupted into legal JSON text; each of
;; these byte strings was previously accepted and rewritten.
(check 'invalid-utf8-bare-lead-byte-rejected
       (rejects-bytes? #vu8(123 34 97 34 58 34 255 34 125))
       #t)
(check 'invalid-utf8-overlong-form-rejected
       (rejects-bytes? #vu8(34 192 128 34))
       #t)
(check 'invalid-utf8-truncated-sequence-rejected
       (rejects-bytes? #vu8(34 226 130 34))
       #t)
(check 'invalid-utf8-surrogate-encoding-rejected
       (rejects-bytes? #vu8(34 237 160 128 34))
       #t)
(check 'valid-multibyte-utf8-still-decodes
       (json-object-ref
        (json-read-bytes (string->utf8 "{\"x\":\"€🧬\"}"))
        "x")
       "€🧬")

(check 'duplicate-key (rejects? "{\"a\":1,\"a\":2}") #t)
(check 'leading-zero (rejects? "01") #t)
(check 'negative-leading-zero (rejects? "-01") #t)
(check 'trailing-decimal (rejects? "1.") #t)
(check 'negative-trailing-decimal (rejects? "-1.") #t)
(check 'decimal-without-fraction (rejects? "1.e2") #t)
(check 'exponent-without-digits (rejects? "1e") #t)
(check 'signed-exponent-without-digits (rejects? "1e+") #t)
(check 'leading-decimal (rejects? ".1") #t)
(check 'negative-leading-decimal (rejects? "-.1") #t)
(check 'form-feed-is-not-json-space
       (rejects? (string-append (string #\page) "1"))
       #t)
(check 'vertical-tab-is-not-json-space
       (rejects? (string-append (string (integer->char 11)) "1"))
       #t)
(check 'valid-fraction (json-read "-0.25") -0.25)
(check 'valid-exponent (json-read "1.25e+2") 125.0)
(check 'trailing (rejects? "true false") #t)
(check 'bad-surrogate (rejects? "\"\\ud800x\"") #t)

(check
 'depth-bound
 (rejects?
  (string-append
   (make-string 257 #\[)
   "0"
   (make-string 257 #\])))
 #t)

(define over-node-bound
  (let-values ([(port extract) (open-string-output-port)])
    (put-char port #\[)
    (do ([index 0 (+ index 1)])
        ((= index 10001))
      (when (positive? index) (put-char port #\,))
      (put-char port #\0))
    (put-char port #\])
    (extract)))
(check 'node-bound (rejects? over-node-bound) #t)

;; The depth and node bounds above count decoded values, which does not bound
;; the work a single value costs. `string->number` converts a decimal integer
;; to an exact bignum in time quadratic in its digit count: through the real
;; provider path, a 500 KB body -- well inside the 16 MiB default response
;; bound -- spent 16 s converting a `prompt_tokens` that was then discarded as
;; out of range. The bound has to apply to the encoded text, before the
;; conversion that is doing the allocating.
(check 'number-spelling-bound (rejects? (make-string 4097 #\9)) #t)
(check 'number-spelling-at-the-bound
       (= (json-read (make-string 4096 #\9))
          (string->number (make-string 4096 #\9)))
       #t)
;; A long spelling is refused for its length whether or not it would have
;; parsed, so the bound cannot be stepped around with fraction or exponent
;; syntax that decodes to a small flonum.
(check 'long-fraction-bound
       (rejects? (string-append "0." (make-string 4096 #\1)))
       #t)

(printf "PASS json: ~d checks\n" checks)
