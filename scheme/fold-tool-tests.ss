#!r6rs
;; Regression: the nom_fold tool schema must advertise the CANDIDATE byte
;; bound -- the limit activate-fold actually enforces on the summary
;; artifact. It previously advertised tail-reserve (a larger, unrelated
;; bound), so every schema-obeying model produced summaries that failed
;; activation: found live, where ox-alpha's 2.1-2.5 KB candidates were
;; rejected six times in one forced-fold session.
(import
 (chezscheme)
 (nom context)
 (nom domain)
 (nom json)
 (nom policy)
 (nom provider))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'fold-tool-tests "check failed" label actual 'expected expected)))

(define (jref obj key)
  (let loop ((rest (json-object-members obj)))
    (cond
     ((null? rest) (error 'jref "missing member" key))
     ((string=? (car (car rest)) key) (cadr (car rest)))
     (else (loop (cdr rest))))))

(define context-policy
  (make-context-policy "context:ft" 131072 1 8
                       (make-fold-limits 16000 2000 24000)))

(define adapter
  (make-callback-provider-adapter "p:a" "i:1" "d:1" #f #f
                                  (lambda (s st p r c)
                                    (make-provider-execution (entity-field p 'adapter)
                                                             '(terminal (failed x) unknown)))))

(define route
  (make-route "route:x" 'coding "p:a"
              (provider-adapter-identity adapter)
              "e" "m" "openai-chat-v1"
              context-policy '(read-file) 4096
              '(pricing 0 0 0 0 0) '(never) 1))

;; fold?=#t is what puts nom_fold in the wire's tool bundle.
(define tools-json (route-tools-json route #t))

(define (find-nom-fold)
  (let loop ((rest (json-array-values tools-json)))
    (cond
     ((null? rest) (error 'fold-tool-tests "nom_fold not advertised"))
     (else
      (let* ((tool (car rest))
             (fn (jref tool "function")))
        (if (string=? (jref fn "name") "nom_fold")
            fn
            (loop (cdr rest))))))))

(define nom-fold-fn (find-nom-fold))
(check 'fold-tool-advertised
       (jref nom-fold-fn "name")
       "nom_fold")

(define parameters
  (jref nom-fold-fn "parameters"))
(define properties
  (jref parameters "properties"))
(define props-list
  (map car (json-object-members properties)))

(check 'fold-tool-properties
       props-list
       '("summary" "token_estimate"))

;; The whole point of the suite. The fixture's limits are
;; (source 16000, candidate 2000, tail-reserve 24000): three distinct
;; numbers, so reading the wrong one is unambiguous rather than
;; coincidentally equal. Both sides read the same policy through the
;; same named readers, so the check states the invariant -- advertise
;; what activate-fold enforces -- and not a literal that could drift.
(define fold-limits
  (context-policy-fold-limits
   (entity-field route 'context-policy)))
(define candidate-bytes (fold-limits-candidate-bytes fold-limits))
(define tail-reserve-bytes (fold-limits-tail-reserve-bytes fold-limits))

(check 'summary-maxlength-is-the-candidate-bound
       (jref (jref properties "summary") "maxLength")
       candidate-bytes)

;; Named for the bug: advertising tail-reserve (6000 live, 24000 here)
;; while activate-fold enforced candidate-bytes made compaction
;; arithmetically impossible for any schema-obeying model.
(check 'summary-maxlength-is-not-tail-reserve
       (equal? (jref (jref properties "summary") "maxLength")
               tail-reserve-bytes)
       #f)

;; token_estimate must equal the artifact's byte bound: activate-fold
;; refuses a candidate whose estimate is not exactly its length, so an
;; estimate ceiling above the summary ceiling advertises an unusable pair.
(check 'token-estimate-maximum-is-the-candidate-bound
       (jref (jref properties "token_estimate") "maximum")
       candidate-bytes)

;; --- what a fold carries about files --------------------------------------
;;
;; The file-operation block appended to a fold summary is bounded by what is
;; left of the candidate limit after the model's own bytes: paths are added
;; until they no longer fit, then the tags are closed, and a section whose
;; tags alone do not fit is omitted. research/FOLD-FILE-OPERATIONS.md.

(define (byte-length text)
  (bytevector-length (string->utf8 text)))

(check 'the-block-names-both-lists
       (fold-file-operation-block '("src/a.ts") '("src/b.ts") 4096)
       (string-append
        "<read-files>\nsrc/a.ts\n</read-files>\n"
        "<modified-files>\nsrc/b.ts\n</modified-files>\n"))

(check 'an-absent-list-leaves-no-section
       (fold-file-operation-block '() '("src/b.ts") 4096)
       "<modified-files>\nsrc/b.ts\n</modified-files>\n")

(check 'a-budget-too-small-for-a-path-keeps-the-tags
       (fold-file-operation-block '("src/very-long-name.ts") '() 30)
       "<read-files>\n</read-files>\n")

(check 'a-budget-too-small-for-the-tags-omits-the-section
       (fold-file-operation-block '("src/a.ts") '() 4)
       "")

(check 'a-budget-spent-on-reads-omits-the-writes-section
       (fold-file-operation-block
        '("src/a.ts") '("src/b.ts")
        (byte-length "<read-files>\nsrc/a.ts\n</read-files>\n"))
       "<read-files>\nsrc/a.ts\n</read-files>\n")

(check 'a-zero-budget-omits-everything
       (fold-file-operation-block '("src/a.ts") '("src/b.ts") 0)
       "")

(printf "PASS fold-tool: ~d checks~n" checks)
