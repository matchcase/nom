(library (nom json)
  (export json-null
          json-null?
          make-json-object
          json-object?
          json-object-members
          json-object-ref
          json-object-has?
          make-json-array
          json-array?
          json-array-values
          json-read
          json-read-bytes
          json-write
          json-write-bytes)
  (import (chezscheme) (nom base))

  ;; Objects and arrays are distinct records so an empty JSON object cannot be
  ;; confused with an empty array. They never cross the durable event boundary;
  ;; adapters translate them into the smaller canonical domain language.
  (define json-null '(json-null))

  (define (json-null? value)
    (eq? value json-null))

  (define-record-type (json-object raw-make-json-object json-object?)
    (fields members))

  (define-record-type (json-array raw-make-json-array json-array?)
    (fields values))

  (define (valid-member? member)
    (and (pair? member)
         (string? (car member))
         (not (assoc (car member) (cdr member)))))

  (define (make-json-object members)
    (ensure 'make-json-object
            (and (list? members)
                 (for-all
                  (lambda (member)
                    (and (list? member)
                         (= (length member) 2)
                         (string? (car member))))
                  members))
            "JSON object members must be key/value pairs"
            members)
    (let ([sorted
           (list-sort
            (lambda (left right)
              (string<? (car left) (car right)))
            members)])
      (ensure 'make-json-object
              (let loop ([rest sorted] [prior #f])
                (cond
                 [(null? rest) #t]
                 [(and prior (string=? prior (caar rest))) #f]
                 [else (loop (cdr rest) (caar rest))]))
              "duplicate JSON object key"
              members)
      (raw-make-json-object sorted)))

  (define (make-json-array values)
    (ensure 'make-json-array (list? values) "JSON array needs a list" values)
    (raw-make-json-array values))

  (define missing-json-value (list 'missing-json-value))

  (define (json-object-ref object key . maybe-default)
    (ensure 'json-object-ref (json-object? object) "expected JSON object")
    (ensure 'json-object-ref (string? key) "expected string key" key)
    (ensure 'json-object-ref
            (or (null? maybe-default) (null? (cdr maybe-default)))
            "expected at most one default")
    (let ([entry (assoc key (json-object-members object))])
      (cond
       [entry (cadr entry)]
       [(pair? maybe-default) (car maybe-default)]
       [else (error 'json-object-ref "missing JSON object key" key)])))

  (define (json-object-has? object key)
    (and (json-object? object)
         (string? key)
         (assoc key (json-object-members object))
         #t))

  (define (hex-digit-value character)
    (cond
     [(char<=? #\0 character #\9)
      (- (char->integer character) (char->integer #\0))]
     [(char<=? #\a character #\f)
      (+ 10 (- (char->integer character) (char->integer #\a)))]
     [(char<=? #\A character #\F)
      (+ 10 (- (char->integer character) (char->integer #\A)))]
     [else #f]))

  (define (json-read text)
    (ensure 'json-read (string? text) "expected JSON text" text)
    (let ([length (string-length text)]
          [index 0]
          [nodes 0])
      (define maximum-depth 256)
      (define maximum-nodes 10000)
      ;; `string->number` is the allocator, so a bound on the decoded value runs
      ;; too late to bound the work. Converting a plain decimal integer to an
      ;; exact bignum costs time quadratic in its digit count: 100k digits took
      ;; 0.66 s and 500k digits took 16 s, and a response body may be 16 MiB by
      ;; default, which is hours of pegged CPU inside the process holding the
      ;; exclusive write lease. Nothing legitimate needs a longer spelling, and
      ;; the value would be discarded as out of range anyway. This is the same
      ;; bound, for the same reason, that the canonical parser applies as
      ;; `canonical-integer-digit-limit`.
      (define maximum-number-characters 4096)
      (define (claim-value! depth)
        (ensure 'json-read
                (<= depth maximum-depth)
                "JSON nesting depth exceeds limit"
                depth
                maximum-depth)
        (set! nodes (+ nodes 1))
        (ensure 'json-read
                (<= nodes maximum-nodes)
                "JSON value count exceeds limit"
                nodes
                maximum-nodes))
      (define (peek)
        (and (< index length) (string-ref text index)))
      (define (take!)
        (let ([character (peek)])
          (when character (set! index (+ index 1)))
          character))
      (define (skip-space!)
        (let loop ()
          (when (and (peek)
                     (memv
                      (peek)
                      '(#\space #\tab #\return #\newline)))
            (take!)
            (loop))))
      (define (expect! character)
        (ensure 'json-read
                (and (peek) (char=? (take!) character))
                "unexpected JSON character"
                index
                character))
      (define (read-hex4!)
        (ensure 'json-read
                (<= (+ index 4) length)
                "truncated JSON Unicode escape"
                index)
        (let loop ([count 0] [value 0])
          (if (= count 4)
              value
              (let ([digit (hex-digit-value (take!))])
                (ensure 'json-read
                        digit
                        "invalid JSON Unicode escape"
                        index)
                (loop (+ count 1) (+ (* value 16) digit))))))
      (define (append-codepoint! port codepoint)
        (ensure 'json-read
                (and (<= 0 codepoint #x10ffff)
                     (not (<= #xd800 codepoint #xdfff)))
                "invalid JSON Unicode scalar"
                codepoint)
        (put-char port (integer->char codepoint)))
      (define (read-string!)
        (expect! #\")
        (let-values ([(port extract) (open-string-output-port)])
          (let loop ()
            (let ([character (take!)])
              (ensure 'json-read character "unterminated JSON string")
              (cond
               [(char=? character #\") (extract)]
               [(char=? character #\\)
                (let ([escape (take!)])
                  (ensure 'json-read escape "truncated JSON escape")
                  (case escape
                    [(#\") (put-char port #\")]
                    [(#\\) (put-char port #\\)]
                    [(#\/) (put-char port #\/)]
                    [(#\b) (put-char port #\backspace)]
                    [(#\f) (put-char port #\page)]
                    [(#\n) (put-char port #\newline)]
                    [(#\r) (put-char port #\return)]
                    [(#\t) (put-char port #\tab)]
                    [(#\u)
                     (let ([first (read-hex4!)])
                       (if (<= #xd800 first #xdbff)
                           (begin
                             (expect! #\\)
                             (expect! #\u)
                             (let ([second (read-hex4!)])
                               (ensure 'json-read
                                       (<= #xdc00 second #xdfff)
                                       "invalid JSON surrogate pair"
                                       first second)
                               (append-codepoint!
                                port
                                (+ #x10000
                                   (* (- first #xd800) #x400)
                                   (- second #xdc00)))))
                           (append-codepoint! port first)))]
                    [else
                     (error 'json-read "invalid JSON escape" escape)]))
                (loop)]
               [else
                (ensure 'json-read
                        (>= (char->integer character) #x20)
                        "unescaped control character in JSON string")
                (put-char port character)
                (loop)])))))
      (define (literal! literal value)
        (let ([end (+ index (string-length literal))])
          (ensure 'json-read
                  (and (<= end length)
                       (string=?
                        (substring text index end)
                        literal))
                  "invalid JSON literal"
                  index)
          (set! index end)
          value))
      (define (number-character? character)
        (and character
             (or (char-numeric? character)
                 (memv character '(#\- #\+ #\. #\e #\E)))))
      ;; RFC 8259 number = [ minus ] int [ frac ] [ exp ].  Chez accepts
      ;; several useful Scheme spellings that are not JSON (for example 1.
      ;; and 1.e2), so validate the wire spelling before converting it.
      (define (json-number-spelling? spelling)
        (let ([end (string-length spelling)])
          (define (at index)
            (and (< index end) (string-ref spelling index)))
          (define (digits-from index)
            (let loop ([cursor index])
              (if (and (at cursor) (char-numeric? (at cursor)))
                  (loop (+ cursor 1))
                  cursor)))
          (let* ([start
                  (if (and (at 0) (char=? (at 0) #\-)) 1 0)]
                 [integer-end
                  (cond
                   [(not (at start)) #f]
                   [(char=? (at start) #\0) (+ start 1)]
                   [(and (char-numeric? (at start))
                         (not (char=? (at start) #\0)))
                    (digits-from (+ start 1))]
                   [else #f])])
            (and
             integer-end
             ;; A zero integer part cannot be followed by another digit.
             (not
              (and (= integer-end (+ start 1))
                   (char=? (at start) #\0)
                   (at integer-end)
                   (char-numeric? (at integer-end))))
             (let* ([fraction-end
                     (if (and (at integer-end)
                              (char=? (at integer-end) #\.))
                         (let ([after (digits-from (+ integer-end 1))])
                           (and (> after (+ integer-end 1)) after))
                         integer-end)])
               (and
                fraction-end
                (let ([exponent
                       (and (at fraction-end)
                            (memv (at fraction-end) '(#\e #\E)))])
                  (if exponent
                      (let* ([first (+ fraction-end 1)]
                             [digits
                              (if (and (at first)
                                       (memv (at first) '(#\+ #\-)))
                                  (+ first 1)
                                  first)]
                             [after (digits-from digits)])
                        (and (> after digits) (= after end)))
                      (= fraction-end end)))))))))
      (define (read-number!)
        (let ([start index])
          (let loop ()
            (when (number-character? (peek))
              (take!)
              (loop)))
          (let ([spelling (substring text start index)])
            (ensure 'json-read
                    (<= (string-length spelling) maximum-number-characters)
                    "JSON number spelling exceeds limit"
                    (string-length spelling)
                    maximum-number-characters)
            (let ([number (string->number spelling)])
              (ensure 'json-read
                      (and (json-number-spelling? spelling)
                           number
                           (real? number)
                           (= number number)
                           (not (= number +inf.0))
                           (not (= number -inf.0)))
                      "invalid JSON number"
                      spelling)
              number))))
      (define (read-array! depth)
        (expect! #\[)
        (skip-space!)
        (if (and (peek) (char=? (peek) #\]))
            (begin (take!) (make-json-array '()))
            (let loop ([values '()])
              (let ([value (read-value! (+ depth 1))])
                (skip-space!)
                (cond
                 [(and (peek) (char=? (peek) #\,))
                  (take!)
                  (skip-space!)
                  (loop (cons value values))]
                 [(and (peek) (char=? (peek) #\]))
                  (take!)
                  (make-json-array (reverse (cons value values)))]
                 [else
                  (error 'json-read
                         "expected comma or closing bracket"
                         index)])))))
      (define (read-object! depth)
        (expect! #\{)
        (skip-space!)
        (if (and (peek) (char=? (peek) #\}))
            (begin (take!) (make-json-object '()))
            (let loop ([members '()])
              (ensure 'json-read
                      (and (peek) (char=? (peek) #\"))
                      "JSON object key must be a string"
                      index)
              (let ([key (read-string!)])
                (skip-space!)
                (expect! #\:)
                (skip-space!)
                (let ([value (read-value! (+ depth 1))])
                  (skip-space!)
                  (cond
                   [(and (peek) (char=? (peek) #\,))
                    (take!)
                    (skip-space!)
                    (loop (cons (list key value) members))]
                   [(and (peek) (char=? (peek) #\}))
                    (take!)
                    (make-json-object
                     (reverse (cons (list key value) members)))]
                   [else
                    (error 'json-read
                           "expected comma or closing brace"
                           index)]))))))
      (define (read-value! depth)
        (claim-value! depth)
        (skip-space!)
        (let ([character (peek)])
          (ensure 'json-read character "expected JSON value")
          (cond
           [(char=? character #\") (read-string!)]
           [(char=? character #\{) (read-object! depth)]
           [(char=? character #\[) (read-array! depth)]
           [(char=? character #\t) (literal! "true" #t)]
           [(char=? character #\f) (literal! "false" #f)]
           [(char=? character #\n) (literal! "null" json-null)]
           [(or (char=? character #\-)
                (char-numeric? character))
            (read-number!)]
           [else (error 'json-read "invalid JSON value" character index)])))
      (let ([value (read-value! 0)])
        (skip-space!)
        (ensure 'json-read (= index length) "trailing JSON data" index)
        value)))

  ;; `utf8->string` repairs invalid sequences with U+FFFD instead of rejecting
  ;; them, so a provider response containing raw bytes was silently corrupted
  ;; into legal JSON text. The decode must fail closed: an adapter can only
  ;; express what the wire actually carried, never the repaired form. The
  ;; transcoder with `error-handling-mode raise` rejects the same byte strings
  ;; `utf8->string` would have rewritten -- overlong forms, stray
  ;; continuations, truncated sequences, surrogates, and out-of-range leads.
  (define json-utf8-transcoder
    (make-transcoder
     (utf-8-codec)
     (eol-style none)
     (error-handling-mode raise)))

  (define (json-read-bytes bytes)
    (ensure 'json-read-bytes
            (bytevector? bytes)
            "expected UTF-8 JSON bytes"
            bytes)
    (json-read (bytevector->string bytes json-utf8-transcoder)))

  (define hex-digits "0123456789abcdef")

  (define (put-hex4 port value)
    (do ([shift 12 (- shift 4)])
        ((< shift 0))
      (put-char
       port
       (string-ref
        hex-digits
        (bitwise-and
         (bitwise-arithmetic-shift-right value shift)
         #xf)))))

  (define (write-string value port)
    (put-char port #\")
    (for-each
     (lambda (character)
       (case character
         [(#\") (put-string port "\\\"")]
         [(#\\) (put-string port "\\\\")]
         [(#\backspace) (put-string port "\\b")]
         [(#\page) (put-string port "\\f")]
         [(#\newline) (put-string port "\\n")]
         [(#\return) (put-string port "\\r")]
         [(#\tab) (put-string port "\\t")]
         [else
          (let ([codepoint (char->integer character)])
            (if (< codepoint #x20)
                (begin
                  (put-string port "\\u")
                  (put-hex4 port codepoint))
                (put-char port character)))]))
     (string->list value))
    (put-char port #\"))

  (define (json-number? value)
    (or (and (integer? value) (exact? value))
        (and (real? value)
             (inexact? value)
             (= value value)
             (not (= value +inf.0))
             (not (= value -inf.0)))))

  (define (write-value value port)
    (cond
     [(json-null? value) (put-string port "null")]
     [(eq? value #t) (put-string port "true")]
     [(eq? value #f) (put-string port "false")]
     [(string? value) (write-string value port)]
     [(json-number? value) (put-string port (number->string value))]
     [(json-array? value)
      (put-char port #\[)
      (let loop ([rest (json-array-values value)] [first? #t])
        (unless (null? rest)
          (unless first? (put-char port #\,))
          (write-value (car rest) port)
          (loop (cdr rest) #f)))
      (put-char port #\])]
     [(json-object? value)
      (put-char port #\{)
      (let loop ([rest (json-object-members value)] [first? #t])
        (unless (null? rest)
          (unless first? (put-char port #\,))
          (write-string (caar rest) port)
          (put-char port #\:)
          (write-value (cadar rest) port)
          (loop (cdr rest) #f)))
      (put-char port #\})]
     [else (error 'json-write "value is not JSON" value)]))

  (define (json-write value)
    (let-values ([(port extract) (open-string-output-port)])
      (write-value value port)
      (extract)))

  (define (json-write-bytes value)
    (string->utf8 (json-write value)))
  )
