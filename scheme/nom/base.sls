(library (nom base)
  (export ensure
          match-tagged-list
          canonical-datum?
          canonical-cost
          canonical-node-limit
          canonical-string
          canonical-bytes
          canonical-byte-limit
          read-canonical
          valid-id?
          require-id
          table-ref
          table-has?
          table-put
          table-remove
          table-values
          table-keys
          canonical-table
          sha256
          sha256-hex
          domain-hash
          bytevector->hex
          hex->bytevector
          utf8->text
          string-prefix?
          string-suffix?
          string-join
          filter-map
          exactly-one?
          take-up-to
          drop-up-to)
  (import (chezscheme))

  (define (ensure who condition message . irritants)
    (unless condition
      (apply error who message irritants)))

  ;; `utf8->string` repairs an invalid sequence with U+FFFD instead of refusing
  ;; it, so code that guards a decode against binary input never sees the
  ;; failure it was written to catch. Any decode whose caller needs to know that
  ;; the bytes were not text has to use this one, which raises. (nom json)
  ;; builds the same transcoder for the same reason; it does not import this
  ;; library.
  (define strict-utf8-transcoder
    (make-transcoder
     (utf-8-codec)
     (eol-style none)
     (error-handling-mode raise)))

  (define (utf8->text bytes)
    (bytevector->string bytes strict-utf8-transcoder))

  ;; Durable values use small, versioned tagged lists so they remain portable
  ;; across Scheme implementations and storage formats.  Modules match that
  ;; representation once at their boundary and immediately construct records;
  ;; positional access does not leak into the computation.
  (define-syntax match-tagged-list/candidate
    (syntax-rules (else)
      [(_ candidate [else fallback ...])
       (begin fallback ...)]
      [(_ candidate
          [(tag fields ...) body ...]
          remaining ...)
       (if (and (list? candidate)
                (= (length candidate) (length '(tag fields ...)))
                (eq? (car candidate) 'tag))
           (apply
            (lambda (ignored fields ...)
              body ...)
            candidate)
           (match-tagged-list/candidate
            candidate remaining ...))]))

  (define-syntax match-tagged-list
    (syntax-rules ()
      [(_ value clauses ...)
       (let ([candidate value])
         (match-tagged-list/candidate candidate clauses ...))]))

  ;; Durable values are deliberately smaller than Scheme's reader language.
  ;; Events never contain procedures, ports, cycles, vectors, mutable records,
  ;; floating-point values, or reader-evaluated data.
  (define (canonical-symbol-character? character)
    (or (char-alphabetic? character)
        (char-numeric? character)
        (memv character '(#\- #\_ #\. #\/ #\: #\? #\! #\+ #\*))))

  (define (canonical-symbol? value)
    (and (symbol? value)
         (let ([name (symbol->string value)])
           (and (positive? (string-length name))
                (for-all canonical-symbol-character? (string->list name))))))

  ;; These are denial-of-service bounds on each durable datum. Large content
  ;; belongs in the separately bounded artifact store; control values remain
  ;; small enough to decode, hash, persist, and replay predictably.
  (define canonical-node-limit 100000)
  (define canonical-depth-limit 1024)
  (define canonical-byte-limit (* 1024 1024))
  (define canonical-integer-digit-limit 4096)

  ;; What a datum costs against the two bounds that decide whether it can be
  ;; durable data at all: `(values NODES BYTES)`, or `(values #f #f)` when the
  ;; value is not canonical.
  ;;
  ;; Both numbers are returned because both bind, and neither predicts the
  ;; other. A list spine claims a node per element and two bytes for the
  ;; whole list, so `(1 1 1 ...)` runs out of nodes at a fortieth of the byte
  ;; limit, while one long string runs out of bytes having spent one node.
  ;; Anything assembling a page out of entries has to spend from both purses,
  ;; which is what `bounded-tail' does.
  (define (canonical-cost value)
    (let ([active (make-eq-hashtable)]
          [nodes 0]
          [bytes 0])
      (define (claim-node!)
        (set! nodes (+ nodes 1))
        (<= nodes canonical-node-limit))
      (define (claim-bytes! count)
        (set! bytes (+ bytes count))
        (<= bytes canonical-byte-limit))
      (define (visit value depth)
        (and
         (<= depth canonical-depth-limit)
         (claim-node!)
         (cond
          [(boolean? value) (claim-bytes! 2)]
          [(string? value)
           (and
            (<= (string-length value) canonical-byte-limit)
            (claim-bytes!
             (+ 2 (bytevector-length (string->utf8 value)))))]
          [(canonical-symbol? value)
           (claim-bytes!
            (bytevector-length
             (string->utf8 (symbol->string value))))]
          [(and (integer? value) (exact? value))
           (let ([digits (number->string value)])
             (and
              (<= (string-length digits)
                  canonical-integer-digit-limit)
              (claim-bytes! (string-length digits))))]
          [(null? value) (claim-bytes! 2)]
          [(pair? value)
           (and
            (claim-bytes! 2)
            (let list-loop ([rest value])
              (cond
               [(null? rest) #t]
               [(not (pair? rest)) #f]
               ;; Only pairs on the current recursion path are forbidden.
               ;; Shared, completed subtrees are ordinary value semantics;
               ;; a pair reached while still active is a true cycle.
               [(hashtable-ref active rest #f) #f]
               [else
                (hashtable-set! active rest #t)
                (let ([valid?
                       (and
                        (visit (car rest) (+ depth 1))
                        (or (null? (cdr rest))
                            (and (claim-node!)
                                 (list-loop (cdr rest)))))])
                  (hashtable-delete! active rest)
                  valid?)])))]
          [else #f])))
      (if (visit value 0)
          (values nodes bytes)
          (values #f #f))))

  (define (canonical-datum? value)
    (let-values ([(nodes ignored-bytes) (canonical-cost value)])
      (and nodes #t)))

  (define (canonical-string value)
    (ensure 'canonical-string
            (canonical-datum? value)
            "value is not canonical durable data"
            value)
    (let-values ([(port extract) (open-string-output-port)])
      (write value port)
      (extract)))

  (define (canonical-bytes value)
    (string->utf8 (canonical-string value)))

  ;; Escapes `write` emits inside a string literal, other than the numeric
  ;; `\xHH...;` form handled separately.
  (define canonical-string-escapes
    (list (cons #\a (integer->char 7))
          (cons #\b (integer->char 8))
          (cons #\t (integer->char 9))
          (cons #\n (integer->char 10))
          (cons #\v (integer->char 11))
          (cons #\f (integer->char 12))
          (cons #\r (integer->char 13))
          (cons #\" #\")
          (cons #\\ #\\)))

  (define (hex-digit-value character)
    (let ([code (char->integer character)])
      (cond
       [(and (char<=? #\0 character) (char<=? character #\9)) (- code 48)]
       [(and (char<=? #\a character) (char<=? character #\f)) (- code 87)]
       [(and (char<=? #\A character) (char<=? character #\F)) (- code 55)]
       [else #f])))

  (define (ascii-digit? character)
    (and (char<=? #\0 character) (char<=? character #\9)))

  ;; A token is an integer only when its encoded text is a plain ASCII decimal
  ;; numeral. Every other numeric syntax the reader would accept -- exponents,
  ;; radix and exactness prefixes, ratios, decimals -- is not a canonical
  ;; encoding of anything, so the parser has no reason to recognize it, and
  ;; exponent syntax in particular is the one construct whose decoded size is
  ;; not bounded by the size of the text.
  (define (integer-token? text)
    (let* ([length (string-length text)]
           [start (if (and (positive? length)
                           (char=? (string-ref text 0) #\-))
                      1
                      0)])
      (and (> length start)
           (let loop ([index start])
             (or (= index length)
                 (and (ascii-digit? (string-ref text index))
                      (loop (+ index 1))))))))

  ;; Canonical data is decoded by this parser rather than by Scheme's reader.
  ;; The reader is the allocator, so bounds applied to the decoded value run
  ;; too late to bound the work: `#e1e999999999` is thirteen stored bytes that
  ;; the reader expands into a bignum with a billion digits before
  ;; canonical-datum? can reject it, which wedges replay, every `nom serve`
  ;; protocol line, and artifact text. The reader also accepts record syntax,
  ;; datum labels, and `#!` directives that are outside the durable language.
  ;;
  ;; This parser recognizes exactly the output grammar of `write` restricted to
  ;; canonical values, and enforces every bound against the encoded text before
  ;; the corresponding value is constructed. It stays deliberately stricter
  ;; than the reader: anything it would decode differently is caught by the
  ;; byte-exact re-serialization check that read-canonical already applied.
  (define (parse-canonical text)
    (define limit (string-length text))
    (define nodes 0)

    (define (fail message)
      (ensure 'read-canonical #f message text))

    (define (peek index)
      (and (< index limit) (string-ref text index)))

    (define (claim-node!)
      (set! nodes (+ nodes 1))
      (when (> nodes canonical-node-limit)
        (fail "canonical input exceeds the node bound")))

    ;; Returns the decoded scalar and the index just past the closing `;`.
    (define (parse-hex-escape index)
      (let loop ([index index] [value 0] [digits 0])
        (let ([character (peek index)])
          (cond
           [(not character) (fail "canonical input ended inside a hex escape")]
           [(char=? character #\;)
            (when (zero? digits)
              (fail "canonical hex escape has no digits"))
            (unless (and (<= value #x10FFFF)
                         (not (and (<= #xD800 value) (<= value #xDFFF))))
              (fail "canonical hex escape is not a unicode scalar value"))
            (values (integer->char value) (+ index 1))]
           [(hex-digit-value character)
            => (lambda (digit)
                 ;; `write` never pads, so six digits covers every scalar and
                 ;; the loop cannot be driven by a long run of leading zeros.
                 (when (>= digits 6)
                   (fail "canonical hex escape is too long"))
                 (loop (+ index 1) (+ (* value 16) digit) (+ digits 1)))]
           [else (fail "invalid digit in canonical hex escape")]))))

    (define (parse-string index)
      (let-values ([(port extract) (open-string-output-port)])
        (let loop ([index index])
          (let ([character (peek index)])
            (cond
             [(not character) (fail "canonical input ended inside a string")]
             [(char=? character #\") (values (extract) (+ index 1))]
             [(char=? character #\\)
              (let ([escape (peek (+ index 1))])
                (cond
                 [(not escape)
                  (fail "canonical input ended inside a string escape")]
                 [(assv escape canonical-string-escapes)
                  => (lambda (entry)
                       (write-char (cdr entry) port)
                       (loop (+ index 2)))]
                 [(char=? escape #\x)
                  (let-values ([(decoded next) (parse-hex-escape (+ index 2))])
                    (write-char decoded port)
                    (loop next))]
                 [else (fail "unsupported escape in canonical string")]))]
             [else
              (write-char character port)
              (loop (+ index 1))])))))

    ;; Symbols and integers share one token syntax. The text is scanned whole
    ;; before it is interpreted, so the digit bound below is a bound on the
    ;; encoded characters and not on an already-allocated number.
    (define (scan-token index)
      (let-values ([(port extract) (open-string-output-port)])
        (let loop ([index index] [count 0] [escaped? #f])
          (let ([character (peek index)])
            (cond
             [(or (not character)
                  (char=? character #\space)
                  (char=? character #\)))
              (when (zero? count)
                (fail "canonical input has an empty token"))
              (values (extract) index escaped?)]
             [(char=? character #\\)
              (unless (eqv? (peek (+ index 1)) #\x)
                (fail "unsupported escape in canonical symbol"))
              (let-values ([(decoded next) (parse-hex-escape (+ index 2))])
                (write-char decoded port)
                (loop next (+ count 1) #t))]
             [(canonical-symbol-character? character)
              (write-char character port)
              (loop (+ index 1) (+ count 1) escaped?)]
             [else (fail "invalid character in canonical token")])))))

    (define (parse-token index)
      (let-values ([(token next escaped?) (scan-token index)])
        (cond
         ;; An escape means `write` had to quote the name, so the token is a
         ;; symbol however its decoded characters read.
         [(and (not escaped?) (integer-token? token))
          (ensure 'read-canonical
                  (<= (string-length token) canonical-integer-digit-limit)
                  "canonical integer exceeds the digit bound")
          (values (string->number token 10) next)]
         [else (values (string->symbol token) next)])))

    (define (parse-boolean index)
      (case (peek (+ index 1))
        [(#\t) (values #t (+ index 2))]
        [(#\f) (values #f (+ index 2))]
        [else (fail "unsupported # syntax in canonical input")]))

    (define (parse-list index depth)
      (let loop ([index index] [elements '()])
        (let ([character (peek index)])
          (cond
           [(not character) (fail "canonical input ended inside a list")]
           [(char=? character #\)) (values (reverse elements) (+ index 1))]
           [else
            (let ([index
                   (cond
                    [(null? elements) index]
                    [(char=? character #\space) (+ index 1)]
                    [else
                     (fail "canonical list elements take exactly one space")])])
              (let-values ([(element next) (parse index (+ depth 1))])
                (loop next (cons element elements))))]))))

    (define (parse index depth)
      (when (> depth canonical-depth-limit)
        (fail "canonical input exceeds the depth bound"))
      (claim-node!)
      (let ([character (peek index)])
        (cond
         [(not character) (fail "canonical input ended inside a datum")]
         [(char=? character #\() (parse-list (+ index 1) depth)]
         [(char=? character #\") (parse-string (+ index 1))]
         [(char=? character #\#) (parse-boolean index)]
         [else (parse-token index)])))

    (let-values ([(value next) (parse 0 0)])
      (ensure 'read-canonical
              (= next limit)
              "trailing data after canonical datum"
              text)
      value))

  (define (read-canonical string)
    (ensure 'read-canonical (string? string) "expected a string" string)
    ;; Bound encoded input before parsing. The parser allocates nothing larger
    ;; than the text it has already read, so this is also the bound on decoded
    ;; size; the structural validator below applies the tighter integer and
    ;; aggregate limits.
    (ensure 'read-canonical
            (<= (string-length string) canonical-byte-limit)
            "canonical input exceeds the character bound")
    (ensure 'read-canonical
            (<= (bytevector-length (string->utf8 string))
                canonical-byte-limit)
            "canonical input exceeds the encoded byte bound")
    (let ([value (parse-canonical string)])
      (ensure 'read-canonical
              (canonical-datum? value)
              "decoded value is outside the durable data language"
              value)
      (ensure 'read-canonical
              (string=? string (canonical-string value))
              "input is not in canonical form")
      value))

  (define (id-character? character)
    (or (char-alphabetic? character)
        (char-numeric? character)
        (memv character '(#\- #\_ #\. #\/ #\:))))

  (define (contains-string? value needle)
    (let ([value-length (string-length value)]
          [needle-length (string-length needle)])
      (let loop ([index 0])
        (cond
         [(> (+ index needle-length) value-length) #f]
         [(string=? needle
                    (substring value index (+ index needle-length)))
          #t]
         [else (loop (+ index 1))]))))

  (define (valid-id? value)
    (and (string? value)
         (positive? (string-length value))
         (<= (string-length value) 200)
         (for-all id-character? (string->list value))
         (not (char=? (string-ref value 0) #\/))
         (not (char=? (string-ref value (- (string-length value) 1)) #\/))
         (not (contains-string? value ".."))
         (not (contains-string? value "//"))))

  (define (require-id who value)
    (ensure who (valid-id? value) "invalid identifier" value)
    value)

  ;; Reducer state is immutable, but association lists made every lookup and
  ;; update linear in the lifetime of a session.  This persistent AVL map
  ;; shares untouched branches between states and keeps lookup/update at
  ;; O(log n) without introducing mutation into reducer semantics.
  (define-record-type persistent-table
    (fields root count))

  (define-record-type table-node
    (fields key value left right height))

  (define (key->sort-string key)
    (cond
     [(string? key) (string-append "s:" key)]
     [(symbol? key) (string-append "y:" (symbol->string key))]
     [else (string-append "d:" (canonical-string key))]))

  (define (key-compare left right)
    (let ([left-key (key->sort-string left)]
          [right-key (key->sort-string right)])
      (cond
       [(string<? left-key right-key) -1]
       [(string<? right-key left-key) 1]
       [else
        (ensure 'table
                (equal? left right)
                "distinct table keys have the same canonical ordering key"
                left
                right)
        0])))

  (define (node-height node)
    (if node (table-node-height node) 0))

  (define (node key value left right)
    (make-table-node
     key
     value
     left
     right
     (+ 1 (max (node-height left) (node-height right)))))

  (define (table-rotate-left root)
    (let* ([right (table-node-right root)]
           [middle (table-node-left right)])
      (node
       (table-node-key right)
       (table-node-value right)
       (node
        (table-node-key root)
        (table-node-value root)
        (table-node-left root)
        middle)
       (table-node-right right))))

  (define (table-rotate-right root)
    (let* ([left (table-node-left root)]
           [middle (table-node-right left)])
      (node
       (table-node-key left)
       (table-node-value left)
       (table-node-left left)
       (node
        (table-node-key root)
        (table-node-value root)
        middle
        (table-node-right root)))))

  (define (rebalance root)
    (let ([balance
           (- (node-height (table-node-left root))
              (node-height (table-node-right root)))])
      (cond
       [(> balance 1)
        (let ([left (table-node-left root)])
          (if (>= (node-height (table-node-left left))
                  (node-height (table-node-right left)))
              (table-rotate-right root)
              (table-rotate-right
               (node
                (table-node-key root)
                (table-node-value root)
                (table-rotate-left left)
                (table-node-right root)))))]
       [(< balance -1)
        (let ([right (table-node-right root)])
          (if (>= (node-height (table-node-right right))
                  (node-height (table-node-left right)))
              (table-rotate-left root)
              (table-rotate-left
               (node
                (table-node-key root)
                (table-node-value root)
                (table-node-left root)
                (table-rotate-right right)))))]
       [else root])))

  (define (tree-put root key value)
    (if (not root)
        (values (node key value #f #f) #t)
        (case (key-compare key (table-node-key root))
          [(-1)
           (let-values
               ([(next added?)
                 (tree-put (table-node-left root) key value)])
             (values
              (rebalance
               (node
                (table-node-key root)
                (table-node-value root)
                next
                (table-node-right root)))
              added?))]
          [(1)
           (let-values
               ([(next added?)
                 (tree-put (table-node-right root) key value)])
             (values
              (rebalance
               (node
                (table-node-key root)
                (table-node-value root)
                (table-node-left root)
                next))
              added?))]
          [else
           (values
            (node
             key value
             (table-node-left root)
             (table-node-right root))
            #f)])))

  (define (tree-minimum root)
    (if (table-node-left root)
        (tree-minimum (table-node-left root))
        root))

  (define (tree-remove root key)
    (if (not root)
        (values #f #f)
        (case (key-compare key (table-node-key root))
          [(-1)
           (let-values
               ([(next removed?)
                 (tree-remove (table-node-left root) key)])
             (values
              (if removed?
                  (rebalance
                   (node
                    (table-node-key root)
                    (table-node-value root)
                    next
                    (table-node-right root)))
                  root)
              removed?))]
          [(1)
           (let-values
               ([(next removed?)
                 (tree-remove (table-node-right root) key)])
             (values
              (if removed?
                  (rebalance
                   (node
                    (table-node-key root)
                    (table-node-value root)
                    (table-node-left root)
                    next))
                  root)
              removed?))]
          [else
           (cond
            [(not (table-node-left root))
             (values (table-node-right root) #t)]
            [(not (table-node-right root))
             (values (table-node-left root) #t)]
            [else
             (let ([successor
                    (tree-minimum (table-node-right root))])
               (let-values
                   ([(next ignored)
                     (tree-remove
                      (table-node-right root)
                      (table-node-key successor))])
                 (values
                  (rebalance
                   (node
                    (table-node-key successor)
                    (table-node-value successor)
                    (table-node-left root)
                    next))
                  #t)))])])))

  (define (tree-ref root key)
    (and
     root
     (case (key-compare key (table-node-key root))
       [(-1) (tree-ref (table-node-left root) key)]
       [(1) (tree-ref (table-node-right root) key)]
       [else (table-node-value root)])))

  (define (tree->alist root tail)
    (if (not root)
        tail
        (tree->alist
         (table-node-left root)
         (cons
          (cons (table-node-key root) (table-node-value root))
          (tree->alist (table-node-right root) tail)))))

  (define (list->persistent-table table)
    (fold-left
     (lambda (result entry)
       (let-values
           ([(root added?)
             (tree-put
              (persistent-table-root result)
              (car entry)
              (cdr entry))])
         (make-persistent-table
          root
          (if added?
              (+ (persistent-table-count result) 1)
              (persistent-table-count result)))))
     (make-persistent-table #f 0)
     table))

  (define (as-persistent-table table)
    (cond
     [(persistent-table? table) table]
     [(list? table) (list->persistent-table table)]
     [else (error 'table "invalid table representation" table)]))

  (define (table-ref table key)
    (if (persistent-table? table)
        (tree-ref (persistent-table-root table) key)
        (cond
         [(assoc key table) => cdr]
         [else #f])))

  (define (table-has? table key)
    (if (persistent-table? table)
        (let search ([root (persistent-table-root table)])
          (and
           root
           (case (key-compare key (table-node-key root))
             [(-1) (search (table-node-left root))]
             [(1) (search (table-node-right root))]
             [else #t])))
        (and (assoc key table) #t)))

  (define (table-put table key value)
    (let ([persistent (as-persistent-table table)])
      (let-values
          ([(root added?)
            (tree-put (persistent-table-root persistent) key value)])
        (make-persistent-table
         root
         (if added?
             (+ (persistent-table-count persistent) 1)
             (persistent-table-count persistent))))))

  (define (table-remove table key)
    (let ([persistent (as-persistent-table table)])
      (let-values
          ([(root removed?)
            (tree-remove (persistent-table-root persistent) key)])
        (make-persistent-table
         root
         (if removed?
             (- (persistent-table-count persistent) 1)
             (persistent-table-count persistent))))))

  (define (table-values table)
    (map cdr (canonical-table table)))

  (define (table-keys table)
    (map car (canonical-table table)))

  (define (canonical-table table)
    (if (persistent-table? table)
        (tree->alist (persistent-table-root table) '())
        (list-sort
         (lambda (left right)
           (< (key-compare (car left) (car right)) 0))
         table)))

  (define hex-digits "0123456789abcdef")

  (define (bytevector->hex bytes)
    (ensure 'bytevector->hex
            (bytevector? bytes)
            "expected a bytevector"
            bytes)
    (let* ([length (bytevector-length bytes)]
           [result (make-string (* length 2))])
      (do ([index 0 (+ index 1)])
          ((= index length) result)
        (let ([byte (bytevector-u8-ref bytes index)])
          (string-set!
           result
           (* index 2)
           (string-ref hex-digits
                       (bitwise-arithmetic-shift-right byte 4)))
          (string-set!
           result
           (+ (* index 2) 1)
           (string-ref hex-digits (bitwise-and byte #x0f)))))))

  (define (hex-value character)
    (cond
     [(char<=? #\0 character #\9)
      (- (char->integer character) (char->integer #\0))]
     [(char<=? #\a character #\f)
      (+ 10 (- (char->integer character) (char->integer #\a)))]
     [(char<=? #\A character #\F)
      (+ 10 (- (char->integer character) (char->integer #\A)))]
     [else #f]))

  (define (hex->bytevector string)
    (ensure 'hex->bytevector
            (and (string? string)
                 (even? (string-length string)))
            "expected an even-length hexadecimal string"
            string)
    (let* ([length (quotient (string-length string) 2)]
           [result (make-bytevector length)])
      (do ([index 0 (+ index 1)])
          ((= index length) result)
        (let ([high (hex-value (string-ref string (* index 2)))]
              [low (hex-value (string-ref string (+ (* index 2) 1)))])
          (ensure 'hex->bytevector
                  (and high low)
                  "invalid hexadecimal string"
                  string)
          (bytevector-u8-set!
           result
           index
           (+ (bitwise-arithmetic-shift-left high 4) low))))))

  (define mask32-value #xffffffff)

  (define (u32 value)
    (bitwise-and value mask32-value))

  (define (u32+ . values)
    (u32 (apply + values)))

  (define (rotate-right value count)
    (u32
     (bitwise-ior
      (bitwise-arithmetic-shift-right value count)
      (bitwise-arithmetic-shift-left value (- 32 count)))))

  (define (choose x y z)
    (bitwise-xor
     (bitwise-and x y)
     (bitwise-and (bitwise-not x) z)))

  (define (majority x y z)
    (bitwise-xor
     (bitwise-and x y)
     (bitwise-and x z)
     (bitwise-and y z)))

  (define (big-sigma-0 value)
    (bitwise-xor
     (rotate-right value 2)
     (rotate-right value 13)
     (rotate-right value 22)))

  (define (big-sigma-1 value)
    (bitwise-xor
     (rotate-right value 6)
     (rotate-right value 11)
     (rotate-right value 25)))

  (define (small-sigma-0 value)
    (bitwise-xor
     (rotate-right value 7)
     (rotate-right value 18)
     (bitwise-arithmetic-shift-right value 3)))

  (define (small-sigma-1 value)
    (bitwise-xor
     (rotate-right value 17)
     (rotate-right value 19)
     (bitwise-arithmetic-shift-right value 10)))

  (define sha256-constants
    '#(#x428a2f98 #x71374491 #xb5c0fbcf #xe9b5dba5
                  #x3956c25b #x59f111f1 #x923f82a4 #xab1c5ed5
                  #xd807aa98 #x12835b01 #x243185be #x550c7dc3
                  #x72be5d74 #x80deb1fe #x9bdc06a7 #xc19bf174
                  #xe49b69c1 #xefbe4786 #x0fc19dc6 #x240ca1cc
                  #x2de92c6f #x4a7484aa #x5cb0a9dc #x76f988da
                  #x983e5152 #xa831c66d #xb00327c8 #xbf597fc7
                  #xc6e00bf3 #xd5a79147 #x06ca6351 #x14292967
                  #x27b70a85 #x2e1b2138 #x4d2c6dfc #x53380d13
                  #x650a7354 #x766a0abb #x81c2c92e #x92722c85
                  #xa2bfe8a1 #xa81a664b #xc24b8b70 #xc76c51a3
                  #xd192e819 #xd6990624 #xf40e3585 #x106aa070
                  #x19a4c116 #x1e376c08 #x2748774c #x34b0bcb5
                  #x391c0cb3 #x4ed8aa4a #x5b9cca4f #x682e6ff3
                  #x748f82ee #x78a5636f #x84c87814 #x8cc70208
                  #x90befffa #xa4506ceb #xbef9a3f7 #xc67178f2))

  (define (padded-message bytes)
    (let* ([length (bytevector-length bytes)]
           [bit-length (* length 8)]
           [total
            (* 64
               (ceiling (/ (+ length 9) 64)))]
           [result (make-bytevector total 0)])
      (bytevector-copy! bytes 0 result 0 length)
      (bytevector-u8-set! result length #x80)
      (do ([offset 0 (+ offset 1)])
          ((= offset 8) result)
        (bytevector-u8-set!
         result
         (- total 1 offset)
         (bitwise-and
          (bitwise-arithmetic-shift-right bit-length (* offset 8))
          #xff)))))

  (define (read-u32-be bytes offset)
    (u32
     (+ (bitwise-arithmetic-shift-left
         (bytevector-u8-ref bytes offset)
         24)
        (bitwise-arithmetic-shift-left
         (bytevector-u8-ref bytes (+ offset 1))
         16)
        (bitwise-arithmetic-shift-left
         (bytevector-u8-ref bytes (+ offset 2))
         8)
        (bytevector-u8-ref bytes (+ offset 3)))))

  (define (write-u32-be! bytes offset value)
    (bytevector-u8-set!
     bytes offset
     (bitwise-and (bitwise-arithmetic-shift-right value 24) #xff))
    (bytevector-u8-set!
     bytes (+ offset 1)
     (bitwise-and (bitwise-arithmetic-shift-right value 16) #xff))
    (bytevector-u8-set!
     bytes (+ offset 2)
     (bitwise-and (bitwise-arithmetic-shift-right value 8) #xff))
    (bytevector-u8-set! bytes (+ offset 3) (bitwise-and value #xff)))

  (define (sha256 bytes)
    (ensure 'sha256 (bytevector? bytes) "expected a bytevector" bytes)
    (let ([message (padded-message bytes)]
          [hash
           (vector
            #x6a09e667 #xbb67ae85 #x3c6ef372 #xa54ff53a
            #x510e527f #x9b05688c #x1f83d9ab #x5be0cd19)])
      (do ([chunk 0 (+ chunk 64)])
          ((= chunk (bytevector-length message)))
        (let ([words (make-vector 64 0)])
          (do ([index 0 (+ index 1)])
              ((= index 16))
            (vector-set!
             words index
             (read-u32-be message (+ chunk (* index 4)))))
          (do ([index 16 (+ index 1)])
              ((= index 64))
            (vector-set!
             words index
             (u32+
              (small-sigma-1 (vector-ref words (- index 2)))
              (vector-ref words (- index 7))
              (small-sigma-0 (vector-ref words (- index 15)))
              (vector-ref words (- index 16)))))
          (let round ([index 0]
                      [a (vector-ref hash 0)]
                      [b (vector-ref hash 1)]
                      [c (vector-ref hash 2)]
                      [d (vector-ref hash 3)]
                      [e (vector-ref hash 4)]
                      [f (vector-ref hash 5)]
                      [g (vector-ref hash 6)]
                      [h (vector-ref hash 7)])
            (if (= index 64)
                (begin
                  (vector-set! hash 0 (u32+ (vector-ref hash 0) a))
                  (vector-set! hash 1 (u32+ (vector-ref hash 1) b))
                  (vector-set! hash 2 (u32+ (vector-ref hash 2) c))
                  (vector-set! hash 3 (u32+ (vector-ref hash 3) d))
                  (vector-set! hash 4 (u32+ (vector-ref hash 4) e))
                  (vector-set! hash 5 (u32+ (vector-ref hash 5) f))
                  (vector-set! hash 6 (u32+ (vector-ref hash 6) g))
                  (vector-set! hash 7 (u32+ (vector-ref hash 7) h)))
                (let* ([temporary-1
                        (u32+
                         h
                         (big-sigma-1 e)
                         (choose e f g)
                         (vector-ref sha256-constants index)
                         (vector-ref words index))]
                       [temporary-2
                        (u32+ (big-sigma-0 a) (majority a b c))])
                  (round
                   (+ index 1)
                   (u32+ temporary-1 temporary-2)
                   a
                   b
                   c
                   (u32+ d temporary-1)
                   e
                   f
                   g))))))
      (let ([result (make-bytevector 32)])
        (do ([index 0 (+ index 1)])
            ((= index 8) result)
          (write-u32-be!
           result
           (* index 4)
           (vector-ref hash index))))))

  (define (sha256-hex bytes)
    (bytevector->hex (sha256 bytes)))

  (define (domain-hash domain . values)
    (ensure 'domain-hash
            (symbol? domain)
            "domain must be a symbol"
            domain)
    (sha256-hex
     (canonical-bytes `(nom-domain-hash 1 ,domain ,@values))))

  (define (string-prefix? prefix value)
    (and (string? prefix)
         (string? value)
         (<= (string-length prefix) (string-length value))
         (string=?
          prefix
          (substring value 0 (string-length prefix)))))

  (define (string-suffix? suffix value)
    (and (string? suffix)
         (string? value)
         (<= (string-length suffix) (string-length value))
         (string=?
          suffix
          (substring
           value
           (- (string-length value) (string-length suffix))
           (string-length value)))))

  (define (string-join values separator)
    (ensure 'string-join
            (and (list? values)
                 (for-all string? values)
                 (string? separator))
            "expected strings and a separator")
    (if (null? values)
        ""
        (let loop ([rest (cdr values)] [result (car values)])
          (if (null? rest)
              result
              (loop
               (cdr rest)
               (string-append result separator (car rest)))))))

  (define (filter-map procedure values)
    (let loop ([rest values] [result '()])
      (if (null? rest)
          (reverse result)
          (let ([value (procedure (car rest))])
            (loop
             (cdr rest)
             (if value (cons value result) result))))))

  (define (exactly-one? predicate values)
    (= 1
       (let loop ([rest values] [count 0])
         (cond
          [(null? rest) count]
          [(> count 1) count]
          [else
           (loop
            (cdr rest)
            (if (predicate (car rest)) (+ count 1) count))]))))

  (define (take-up-to count values)
    (let loop ([remaining count] [rest values] [result '()])
      (if (or (zero? remaining) (null? rest))
          (reverse result)
          (loop (- remaining 1) (cdr rest) (cons (car rest) result)))))

  (define (drop-up-to count values)
    (let loop ([remaining count] [rest values])
      (if (or (zero? remaining) (null? rest))
          rest
          (loop (- remaining 1) (cdr rest))))))
