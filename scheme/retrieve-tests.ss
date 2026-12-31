#! /usr/bin/env chez --program
(import (chezscheme)
        (nom base)
        (nom artifact)
        (nom domain)
        (nom context)
        (nom store)
        (nom retrieve)
        (nom policy))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'retrieve-tests "check failed" label actual 'expected expected)))

(define arguments (cdr (command-line)))
(define path
  (if (null? arguments)
      (error 'retrieve-tests "expected temporary database path")
      (car arguments)))

;; --- embedder ---
(check 'embed-dimensions
       (vector-length (embed-text "hello"))
       retrieve-dimensions)
(check 'identical-similarity
       (> (cosine-similarity
           (embed-text "the quick brown fox")
           (embed-text "the quick brown fox"))
          0.999)
       #t)
(check 'empty-similarity
       (= (cosine-similarity (embed-text "") (embed-text "anything")) 0.0)
       #t)
(check 'related-beats-unrelated
       (> (cosine-similarity (embed-text "database") (embed-text "databases"))
          (cosine-similarity (embed-text "database") (embed-text "ocean")))
       #t)

;; --- selectors ---
(define store (create-store path "session:retrieve"))

(define (pub text)
  (publish-artifact! store "text/plain" (string->utf8 text)))

(define state0 (make-empty-state "session:retrieve"))
(define (append-node state input-id node)
  (apply-batch
   state
   (materialize-transition
    state
    input-id
    (make-transition
     '(appended)
     (append-context-payloads state "lineage:main" node)
     '()))))

(define (append-node-on state input-id lineage node)
  (apply-batch
   state
   (materialize-transition
    state
    input-id
    (make-transition
     '(appended)
     (append-context-payloads state lineage node)
     '()))))

;; Builds a fresh lineage of n synthetic nodes. Returns (values state nodes)
;; with nodes in lineage (oldest-first) order.
(define (build-lineage lineage n)
  (let loop ([i 0] [state (make-empty-state "session:retrieve")]
             [parent #f] [nodes '()])
    (if (= i n)
        (values state (reverse nodes))
        (let* ([node
                (make-context-node
                 lineage parent 'user-message
                 (pub (string-append "node-" (number->string i)))
                 '(principal "user:one") 'user '(user) '() 20
                 `((protocol-closed #t)
                   (closure-certificate (root))
                   (batch ,(string-append "batch:" (number->string i)))))]
               [next
                (append-node-on
                 state (string-append "input:" (number->string i)) lineage node)])
          (loop (+ i 1) next (entity-id node) (cons node nodes))))))

(define node-a
  (make-context-node
   "lineage:main" #f 'user-message (pub "the red apple")
   '(principal "user:one") 'user '(user) '() 20
   '((protocol-closed #t)
     (closure-certificate (root))
     (batch "batch:a"))))
(define state-a (append-node state0 "input:a" node-a))
(define node-b
  (make-context-node
   "lineage:main" (entity-id node-a) 'user-message (pub "blue sky ocean")
   '(principal "user:one") 'user '(user) '() 20
   '((protocol-closed #t)
     (closure-certificate (root))
     (batch "batch:b"))))
(define state-b (append-node state-a "input:b" node-b))
(define node-c
  (make-context-node
   "lineage:main" (entity-id node-b) 'user-message (pub "green forest trees")
   '(principal "user:one") 'user '(user) '() 20
   '((protocol-closed #t)
     (closure-certificate (root))
     (batch "batch:c"))))
(define state-c (append-node state-b "input:c" node-c))
(define head (state-context-head state-c "lineage:main"))

(check 'full-history-all
       (length (selection-full-history store state-c "lineage:main" head #f))
       3)
(check 'recent-small-lineage
       (length (selection-recent store state-c "lineage:main" head #f))
       3)

(define stimulus-ref (pub "red apple fruit"))
(define retrieved
  (selection-retrieval store state-c "lineage:main" head stimulus-ref))
(check 'retrieval-ranks-match-first
       (entity-id (car retrieved))
       (entity-id node-a))
(check 'retrieval-length
       (length retrieved)
       3)
(check 'retrieval-no-stimulus-falls-back
       (length (selection-retrieval store state-c "lineage:main" head #f))
       3)

;; selection-retrieval must re-sort its top-K into lineage order: the node-view
;; stays chronological even when the most-similar node is mid-lineage.
(define ocean-stimulus (pub "blue sky"))
(check 'retrieval-lineage-order
       (map entity-id
            (selection-retrieval store state-c "lineage:main" head ocean-stimulus))
       (map entity-id (list node-a node-b node-c)))

;; selection-recent truncates at the window boundary (16), not before it.
(let-values ([(state16 nodes16) (build-lineage "lineage:recent" 16)])
  (check 'recent-window-at-boundary
         (length
          (selection-recent
           store state16 "lineage:recent"
           (state-context-head state16 "lineage:recent") #f))
         16))
(let-values ([(state17 nodes17) (build-lineage "lineage:recent17" 17)])
  (let ([recent
         (selection-recent
          store state17 "lineage:recent17"
          (state-context-head state17 "lineage:recent17") #f)])
    (check 'recent-window-truncates (length recent) 16)
    ;; The window keeps the newest 16 and drops the oldest node.
    (check 'recent-drops-oldest
           (entity-id (car recent))
           (entity-id (cadr nodes17)))))

;; A route names its context selection, and `compile-context-spec' honors it.
(define context-policy
  (make-context-policy
   "context:retrieve" 32768 1 2 (make-fold-limits 19000 10000 3000)))
(define provider-adapter
  '(provider-adapter
    "provider:fake" "provider:fake:v1" "deployment:local" "configuration:test"))
(define route-retrieval
  (make-route
   "route:retrieve"
   'coding
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '(read-file)
   4096
   '(pricing 1000000 100000 1250000 2000000 10)
   '(never)
   1
   'selection-retrieval))
(check 'route-selection-field
       (route-selection route-retrieval)
       'selection-retrieval)
(define spec
  (compile-context-spec
   store state-c "lineage:main" head "scope:root"
   route-retrieval stimulus-ref '()))
(check 'route-selection-drives-retrieval
       (cadr (car (list-ref spec 4)))
       (entity-id node-a))

;; A horizon may not overstate what it admits. `known-selections-horizon' says
;; four shapes are expressible; if any of the four names a symbol that no
;; selector implements, the horizon lies -- the vocabulary would claim to
;; represent a region of task space it silently drops. Each is compiled for
;; real, through the same public route path a caller uses.
(check 'every-known-selection-compiles
       (filter
        (lambda (symbol)
          (guard [condition (else symbol)]
            (compile-context-spec
             store state-c "lineage:main" head "scope:root"
             (make-route
              (string-append "route:" (symbol->string symbol))
              'coding "provider:fake" provider-adapter
              "endpoint:test" "model:test" "nom-canonical-v1"
              context-policy '(read-file) 4096
              '(pricing 1000000 100000 1250000 2000000 10)
              '(never) 1 symbol)
             stimulus-ref '())
            #f))
        known-selections)
       '())

;; The `stimulus-store' coeffect. Given no store, node-text guards its reads
;; and yields "", every node embeds identically, every similarity ties, and the
;; tie-break by entity id decides the prompt -- K nodes in hash order, neither
;; similar nor recent, and able to drop the newest node the stimulus split
;; needs. Declaring the requirement turns that silent degradation into a
;; refusal.
(check 'retrieval-refuses-without-a-store
       (guard [condition (else (condition-message condition))]
         (compile-context-spec
          #f state-c "lineage:main" head "scope:root"
          route-retrieval stimulus-ref '())
         'compiled)
       "selection requires a store to rank nodes")

;; A selection that needs nothing is unaffected: the coeffect binds to the
;; selection that declared it, not to the seam.
(check 'recent-still-compiles-without-a-store
       (list? (compile-context-spec
               #f state-c "lineage:main" head "scope:root"
               (make-route
                "route:recent-nostore" 'coding "provider:fake"
                provider-adapter "endpoint:test" "model:test"
                "nom-canonical-v1" context-policy '(read-file) 4096
                '(pricing 1000000 100000 1250000 2000000 10)
                '(never) 1 'selection-recent)
               stimulus-ref '()))
       #t)

;; An explicitly passed selection procedure carries no symbol and so declares
;; nothing -- requirements bind to configuration, not to callers. This is the
;; seam's own horizon, and it must stay true or the exemption is a hole.
(check 'an-explicit-selection-is-exempt
       (list? (compile-context-spec
               #f state-c "lineage:main" head "scope:root"
               route-retrieval stimulus-ref '()
               selection-recent))
       #t)

(printf "PASS retrieve: ~d checks\n" checks)
