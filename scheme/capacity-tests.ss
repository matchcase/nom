#! /usr/bin/env chez --program
(import (chezscheme)
        (nom base)
        (nom context)
        (nom domain)
        (nom policy)
        (nom provider)
        (nom runtime)
        (nom store))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'capacity-tests "check failed" label actual 'expected expected)))

(define arguments (cdr (command-line)))
(define path
  (if (null? arguments)
      (error 'capacity-tests "expected temporary database path")
      (car arguments)))

(define provider-adapter
  '(provider-adapter
    "provider:fake" "provider:fake:v1" "deployment:local" "configuration:test"))

;; The BONE-19 shape: a context window big enough that the fold byte bounds sit
;; comfortably under half, but a history that accumulates many nodes. The fold
;; arithmetic refuses on node counts; a bounded selection does not care.
(define context-policy
  (make-context-policy
   "context:capacity" 65536 1 2 (make-fold-limits 40000 20000 6000)))

(define (capacity-route id kind selection)
  (make-route
   id kind "provider:fake" provider-adapter "endpoint:test" "model:test"
   "nom-canonical-v1" context-policy '(read-file) 8192
   '(pricing 1000000 100000 1250000 2000000 10) '(never) 1 selection))

(define full-route (capacity-route "route:full" 'coding 'selection-full-history))
(define recent-route (capacity-route "route:recent" 'research 'selection-recent))

(define store (create-store path "session:capacity"))
(define runtime (make-runtime store '()))

(define init (runtime-publish-text! runtime "Trusted init."))
(define policy (make-default-policy))
(define budget (make-budget "budget:capacity" 10000000 'usd-micros))
(runtime-submit!
 runtime "input:initialize"
 `(initialize
   "workspace:capacity" ,init ,policy
   ,(list full-route recent-route) ,budget
   "lineage:main" "scope:root"))

(check 'initialized
       (entity? (state-entity (runtime-state runtime) 'session "session:capacity"))
       #t)

(define (pub text)
  (publish-artifact! store "text/plain" (string->utf8 text)))

;; Each node's content must be unique: the renderer deduplicates a repeated
;; artifact by digest, so identical nodes would collapse to one rendered body
;; and full-history would not grow.
(define (node-text i)
  (string-append
   (make-string 100 #\x)
   "node-"
   (number->string i)
   " "
   (make-string 1700 #\x)))

(define (append-node state input-id lineage node)
  (apply-batch
   state
   (materialize-transition
    state
    input-id
    (make-transition
     '(appended)
     (append-context-payloads state lineage node)
     '()))))

(define (build-lineage lineage n)
  (let loop ([i 0] [state (runtime-state runtime)] [parent #f] [nodes '()])
    (if (= i n)
        (values state (reverse nodes))
        (let* ([node
                (make-context-node
                 lineage parent 'user-message (pub (node-text i))
                 '(principal "user:one") 'user '(user) '() 1800
                 `((protocol-closed #t)
                   (closure-certificate (root))
                   (batch ,(string-append "batch:" (number->string i)))))]
               [next
                (append-node state (string-append "input:" (number->string i))
                             lineage node)])
          (loop (+ i 1) next (entity-id node) (cons node nodes))))))

(define usable (context-policy-usable-input context-policy 8192))

(let-values ([(state40 nodes40) (build-lineage "lineage:main" 40)])
  (let ([head (state-context-head state40 "lineage:main")])
    (define full-size
      (provider-context-size store state40 full-route "scope:root"
                             "lineage:main" head))
    (define recent-size
      (provider-context-size store state40 recent-route "scope:root"
                             "lineage:main" head))
    (check 'full-history-exhausts-context (> full-size usable) #t)
    (check 'bounded-selection-fits (< recent-size usable) #t)
    ;; The projection is independent of history length: 80 nodes render the
    ;; same 16-node window, byte-for-byte, while full-history grows.
    (let-values ([(state80 nodes80) (build-lineage "lineage:main" 80)])
      (let ([head80 (state-context-head state80 "lineage:main")])
        (check 'bounded-selection-independent-of-history
               (provider-context-size store state80 recent-route "scope:root"
                                      "lineage:main" head80)
               recent-size)
        (check 'full-history-grows
               (> (provider-context-size store state80 full-route "scope:root"
                                         "lineage:main" head80)
                  full-size)
               #t)))))


;; --- selection requirements as coeffects ------------------------------------
;;
;; The summary arithmetic is a coeffect of `selection-summarized' and of
;; nothing else. A route that renders a bounded window never compacts its own
;; history, so refusing it for fold bounds under which no legal split exists is
;; BONE-18's refusal levied on a configuration that cannot suffer BONE-18.
;;
;; Both routes below carry the same unusable summary bounds. The one that
;; promises to summarise must still be refused; the one that does not must be
;; admitted, and this is the check that would have caught the over-constraint.

(define starved
  (make-context-policy
   "context:starved" 65536 1 2 (make-fold-limits 3000 1000 2000)))

(define (starved-route id kind selection)
  (make-route
   id kind "provider:fake" provider-adapter "endpoint:test" "model:test"
   "nom-canonical-v1" starved '(read-file) 8192
   '(pricing 1000000 100000 1250000 2000000 10) '(never) 1 selection))

(define (initialize-with route database)
  (let* ([target (create-store database "session:starved")]
         [runtime (make-runtime target '())]
         [artifact (runtime-publish-text! runtime "Trusted init.")]
         [result
          (guard [condition (else (list 'raised (condition-message condition)))]
            (let ([submission
                   (runtime-submit!
                    runtime "input:initialize"
                    `(initialize
                      "workspace:starved" ,artifact ,(make-default-policy)
                      (,route)
                      ,(make-budget "budget:starved" 10000000 'usd-micros)
                      "lineage:main" "scope:root"))])
              (list (submission-status submission)
                    (submission-result submission))))])
    (close-store! target)
    result))

;; Every selection, not a chosen two. Testing only `selection-recent` against
;; `selection-summarized` is what let the first version of this gate ship with
;; `selection-full-history` exempt -- and at the time `route-selection-selector`
;; mapped full-history and summarized to the *identical* procedure, so the
;; exempted route was byte-for-byte the refused one. A table over
;; `known-selections` cannot have that hole: a new selection must state which
;; side it is on.
;;
;; They are distinct procedures since A3 step 5(a) and render differently since
;; 5(c) -- full-history keeps what a summary covers, summarized drops it -- so
;; the byte-for-byte coincidence is gone, and the declaration follows the
;; render: a fold shrinks the summarized view and cannot shrink the
;; full-history one, so only the selection a summary relieves owes the
;; arithmetic that pays for summaries. A full-history route is admitted
;; whatever its fold bounds say, is never folded for
;; (`pending-fold-pressure` skips routes with no `summary-capacity`
;; declaration), and is stopped by the room check refusing `context-exhausted`
;; against the bytes it actually renders. See `research/REVIEW_FINDINGS.md`.
(define selection-owes-summary-capacity
  '((selection-full-history . #f)
    (selection-recent . #f)
    (selection-retrieval . #f)
    (selection-summarized . #t)))

(check 'the-expectation-table-covers-every-selection
       (filter
        (lambda (selection) (not (assq selection selection-owes-summary-capacity)))
        known-selections)
       '())

(for-each
 (lambda (entry)
   (let* ([selection (car entry)]
          [owes (cdr entry)]
          [outcome
           (initialize-with
            (starved-route
             (string-append "route:starved:" (symbol->string selection))
             'coding selection)
            (string-append path "." (symbol->string selection)))])
     (check (string->symbol
             (string-append (symbol->string selection)
                            (if owes "-owes-summary-capacity"
                                "-does-not-owe-summary-capacity")))
            outcome
            (if owes
                '(raised "fold source bound cannot reach the first split point")
                '(accepted (initialized "session:starved"))))
     ;; The declaration and the enforcement must say the same thing. This is
     ;; the check that binds the table above to observed behaviour rather than
     ;; to itself.
     (check (string->symbol
             (string-append (symbol->string selection) "-declaration-matches"))
            (selection-requires? selection 'summary-capacity)
            owes)))
 selection-owes-summary-capacity)

;; The declarations themselves.
(check 'retrieval-requires-a-store
       (selection-requirements 'selection-retrieval)
       '(stimulus-store))
(check 'recent-requires-nothing
       (selection-requirements 'selection-recent)
       '())
;; `selection-requires?` refuses a requirement outside the vocabulary rather
;; than quietly answering #f, which would make a typo read as "not required".
(check 'an-unknown-requirement-is-refused
       (guard [condition (else (condition-message condition))]
         (selection-requires? 'selection-recent 'invented-requirement)
         'answered)
       "unknown selection requirement")

(printf "PASS capacity: ~d checks\n" checks)
