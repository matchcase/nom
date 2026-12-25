#!r6rs
(import (chezscheme)
        (nom base)
        (nom client)
        (nom context)
        (nom domain)
        (nom platform)
        (nom policy)
        (nom provider)
        (nom reducer)
        (nom runtime)
        (nom store))

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'architecture-tests "check failed" name actual 'expected expected)))

(define (contains? haystack needle)
  (let ([limit (- (string-length haystack) (string-length needle))])
    (let loop ([index 0])
      (and
       (<= index limit)
       (or
        (string=?
         (substring
          haystack index (+ index (string-length needle)))
         needle)
        (loop (+ index 1)))))))

(define (occurrences haystack needle)
  (let ([needle-length (string-length needle)]
        [haystack-length (string-length haystack)])
    (let loop ([index 0] [count 0])
      (if (> (+ index needle-length) haystack-length)
          count
          (loop
           (+ index 1)
           (if
            (string=?
             (substring
              haystack index (+ index needle-length))
             needle)
            (+ count 1)
            count))))))

(define arguments (command-line))
(define root (cadr arguments))

(define (make-workspace name)
  (let ([path (string-append root "/" name)])
    (mkdir path)
    path))

(define limits
  (make-fold-limits 100000 10000 62432))

(define (callback-adapter . maybe-fold-length)
  (let ([fold-length
         (if (null? maybe-fold-length)
             9000
             (car maybe-fold-length))])
    (make-callback-provider-adapter
     "provider:callback"
     "provider:callback:v1"
     "deployment:local"
     #f
     #f
     (lambda (store state provider request-bytes cancellation?)
       (let* ([provider-id (entity-id provider)]
              [consumer (entity-field provider 'consumer-kind)]
              [text
               (if (eq? consumer 'fold-generation)
                   (let* ([prefix
                           (string-append
                            "summary-for:"
                            provider-id
                            ":")]
                          [kept
                           (substring
                            prefix
                            0
                            (min
                             fold-length
                             (string-length prefix)))])
                     (string-append
                      kept
                      (make-string
                       (- fold-length
                          (string-length kept))
                       #\s)))
                   (string-append "Completed " provider-id "."))]
              [_fold-source-visible
               (when (eq? consumer 'fold-generation)
                 (let ([request-text (utf8->string request-bytes)])
                   (ensure 'architecture-tests
                           (contains? request-text "purpose fold-source")
                           "fold request did not label its exact source")
                   (ensure 'architecture-tests
                           (or
                            (contains?
                             request-text
                             (make-string 100 #\x))
                            (contains?
                             request-text
                             (make-string 100 #\y))
                            (contains?
                             request-text
                             (make-string 100 #\s)))
                           "fold request omitted source artifact content")))]
              [artifact
               (publish-artifact!
                store
                "text/plain; charset=utf-8"
                (string->utf8 text))]
              [response
               (if (eq? consumer 'fold-generation)
                   `(fold-candidate ,artifact ,fold-length)
                   `(answer
                     ,(derived-id 'message provider-id)
                     ,artifact
                     ()))]
              [input (bytevector-length request-bytes)]
              [output (string-length text)])
         (make-provider-execution
          (entity-field provider 'adapter)
          `(terminal
            (completed ,response)
            (usage ,input 0 0 ,output 0 1 (callback)))))))))

(define (route id kind context-policy split . maybe-adapter)
  (apply route/selection id kind context-policy split 'selection-summarized
         maybe-adapter))

(define (route/selection id kind context-policy split selection
                         . maybe-adapter)
  (let ([adapter
         (if (null? maybe-adapter)
             (callback-adapter)
             (car maybe-adapter))])
    (make-route
     id
     kind
     "provider:callback"
     (provider-adapter-identity adapter)
     "endpoint:test"
     "model:test"
     "nom-canonical-v1"
     context-policy
     '(read-file git-status)
     1024
     '(pricing 0 0 0 0 0)
     split
     1
     selection)))

(define (initialize-runtime/clock database workspace routes adapter clock
                                  init-text)
  (let* ([store (create-store database
                              (string-append "session:" workspace))]
         [runtime
          (make-runtime
           store
           (list adapter)
           (make-default-verifier)
           clock)]
         [init
          (runtime-publish-text!
           runtime init-text)]
         [policy (make-default-policy)]
         [budget
          (make-budget
           (string-append "budget:" workspace)
           10000000
           'usd-micros)])
    (runtime-submit!
     runtime
     "input:initialize"
     `(initialize
       ,workspace
       ,init
       ,policy
       ,routes
       ,budget
       "lineage:main"
       "scope:root"))
    runtime))

(define (initialize-runtime database workspace routes adapter . maybe-init)
  (initialize-runtime/clock
   database
   workspace
   routes
   adapter
   (lambda () 1000)
   (if (null? maybe-init)
       "Trusted init."
       (car maybe-init))))

(define (drive-terminal runtime request-id)
  (let loop ([attempts 100])
    (when (zero? attempts)
      (error 'architecture-tests
             "drive did not terminate"
             (runtime-blockers runtime)))
    (let ([request
           (state-entity
            (runtime-state runtime)
            'work-request
            request-id)])
      (if (and request
               (memq
                (entity-state request)
                '(completed failed cancelled)))
          (runtime-state runtime)
          (begin
            (runtime-drive-until-blocked! runtime 200)
            (runtime-wait! runtime 1000)
            (loop (- attempts 1)))))))

;; Onion folding runs beside the original work. The same fold operation handles
;; raw history now and summary inputs later; raw nodes remain addressable.
(define fold-workspace (make-workspace "fold"))
(define fold-policy
  (make-context-policy "context:fold" 131072 1 8 limits))
(define fold-route
  (route "route:fold" 'coding fold-policy '(never)))
(define fold-runtime
  (initialize-runtime
   (string-append root "/fold.sqlite3")
   fold-workspace
   (list fold-route)
   (callback-adapter)))
(define long-message (make-string 15000 #\x))
(define long-ref (runtime-publish-text! fold-runtime long-message))
(runtime-submit!
 fold-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:fold"
   ,long-ref
   "request:fold"
   "work:fold"
   "continuation:fold"
   "provider:fold-work"
   coding
   (verification-contract none)
   1000000
   500000
   10))
(drive-terminal fold-runtime "request:fold")
(define fold-final
  (let loop ([attempts 100])
    (when (zero? attempts)
      (error 'architecture-tests
             "fold did not terminate"
             (runtime-blockers fold-runtime)))
    (let* ([state (runtime-state fold-runtime)]
           [folds (state-entities state 'fold-request)])
      (if (and (pair? folds)
               (memq
                (entity-state (car folds))
                '(activated rejected failed superseded)))
          state
          (begin
            (runtime-drive-until-blocked! fold-runtime 200)
            (runtime-wait! fold-runtime 1000)
            (loop (- attempts 1)))))))
(define folds (state-entities fold-final 'fold-request))
(check 'fold-created (length folds) 1)
(check 'fold-activated (entity-state (car folds)) 'activated)
(define fold-path
  (context-path
   fold-final
   "lineage:main"
   (state-context-head fold-final "lineage:main")))
;; The summary is appended at the head, not spliced in at the anchor. Under
;; the rebase this was `(car fold-path)`; step 5(c) leaves the folded nodes
;; where they are and puts the summary behind them, and the drop happens in
;; the view rather than in the lineage.
(check 'summary-at-head
       (entity-field (car (reverse fold-path)) 'segment-kind)
       'summary)
(check 'the-folded-nodes-are-still-on-the-lineage
       (> (length fold-path) 1)
       #t)
(check 'the-view-drops-what-the-summary-covers
       (map (lambda (node) (entity-field node 'segment-kind))
            (selection-summarized
             #f fold-final "lineage:main"
             (state-context-head fold-final "lineage:main") #f))
       '(summary))
(check 'raw-provenance-retained
       (and
        (state-entity
         fold-final
         'context-node
         (car (entity-field (car folds) 'nodes)))
        #t)
       #t)

;; The next fold consumes the prior summary as ordinary input. Gigafolding is
;; therefore recursion in the data, not a second compaction engine.
(define first-fold (car folds))
(define second-ref
  (runtime-publish-text!
   fold-runtime
   (make-string 12000 #\y)))
(runtime-submit!
 fold-runtime
 "input:message:second"
 `(send-message
   "scope:root"
   "message:fold:second"
   ,second-ref
   "request:fold:second"
   "work:fold:second"
   "continuation:fold:second"
   "provider:fold-work:second"
   coding
   (verification-contract none)
   1000000
   500000
   10))
(drive-terminal fold-runtime "request:fold:second")
(define second-fold-final
  (let loop ([attempts 100])
    (when (zero? attempts)
      (error 'architecture-tests
             "recursive fold did not terminate"
             (runtime-blockers fold-runtime)))
    (let* ([state (runtime-state fold-runtime)]
           [values (state-entities state 'fold-request)]
           [second
            (find
             (lambda (fold)
               (not
                (string=?
                 (entity-id fold)
                 (entity-id first-fold))))
             values)])
      (if (and
           second
           (memq
            (entity-state second)
            '(activated rejected failed superseded)))
          state
          (begin
            (runtime-drive-until-blocked! fold-runtime 200)
            (runtime-wait! fold-runtime 1000)
            (loop (- attempts 1)))))))
(define second-fold
  (find
   (lambda (fold)
     (not
      (string=?
       (entity-id fold)
       (entity-id first-fold))))
   (state-entities second-fold-final 'fold-request)))
(check 'second-fold-activated (entity-state second-fold) 'activated)
(define (summary-source-fold state)
  (find
   (lambda (fold)
     (let ([nodes (entity-field fold 'nodes)])
       (and
        (eq? (entity-state fold) 'activated)
        (>= (length nodes) 2)
        (for-all
         (lambda (node-id)
           (eq?
            (entity-field
             (state-entity state 'context-node node-id)
             'segment-kind)
            'summary))
         nodes))))
   (state-entities state 'fold-request)))
(define gigafold-final
  (let loop ([attempts 100])
    (when (zero? attempts)
      (error 'architecture-tests
             "summary-level fold did not terminate"
             (runtime-blockers fold-runtime)))
    (let* ([state (runtime-state fold-runtime)]
           [recursive (summary-source-fold state)])
      (if recursive
          state
          (begin
            (runtime-drive-until-blocked! fold-runtime 200)
            (runtime-wait! fold-runtime 1000)
            (loop (- attempts 1)))))))
(define gigafold (summary-source-fold gigafold-final))
(check 'gigafold-activated (entity-state gigafold) 'activated)
(check 'gigafold-consumed-summaries
       (>= (length (entity-field gigafold 'nodes)) 2)
       #t)
(define folded-chat
  (canonical-string (client-chat fold-runtime)))
(check
 'folded-chat-retains-first-user-message
 (contains? folded-chat "message:fold")
 #t)
(check
 'folded-chat-retains-second-user-message
 (contains? folded-chat "message:fold:second")
 #t)

;; A stalled drive has to be able to say why it is not folding. Skipping a
;; refused fold is what keeps the drive alive, and it is also why a live audit
;; could spend every correction it had on `context-exhausted` while each fold
;; attempt was refused on its first try without one line of it reaching the
;; log. Selection and validation are pure functions of state, so the report is
;; recomputed rather than recorded: below, pressure is submitted and left
;; undriven, and the blockers say how far over the trigger the route is and
;; what stopped the fold that should be relieving it. Here that is the other
;; half of the same defect -- the history is past its mark and carries no
;; protocol-closed node to split at, so there is nothing to request.
(define pressure-ref
  (runtime-publish-text! fold-runtime (make-string 15000 #\w)))
(runtime-submit!
 fold-runtime
 "input:message:pressure"
 `(send-message
   "scope:root"
   "message:fold:pressure"
   ,pressure-ref
   "request:fold:pressure"
   "work:fold:pressure"
   "continuation:fold:pressure"
   "provider:fold-work:pressure"
   coding
   (verification-contract none)
   1000000
   500000
   10))
(define pressured-blockers
  (canonical-string (runtime-blockers fold-runtime)))
(check 'a-stalled-drive-says-how-far-past-the-trigger-it-is
       (and
        (contains? pressured-blockers "(fold (route \"route:fold\")")
        ;; Not the pressure figure itself: it is the size of the compiled
        ;; request, and the static half of that carries the session id, which
        ;; is the store path. Asserting it would pin the length of the
        ;; directory the suite happens to run in.
        (contains? pressured-blockers "(size ")
        (contains? pressured-blockers "(trigger 16256)")
        (contains? pressured-blockers "(path 24000 2)"))
       #t)
(check 'and-what-stopped-the-fold-that-would-relieve-it
       (contains?
        pressured-blockers
        "(unselectable (fold-unavailable no-protocol-closed-source))")
       #t)
(runtime-close! fold-runtime)

;; BONE-17. A fold request carries more than the fold it names: its retry spec
;; carries the clock, and the clock moves between attempts. An input id derived
;; from the fold id alone therefore re-submits a changed payload under an id the
;; store has already bound, which is `idempotency-conflict`. And a refused fold
;; leaves no entity behind, so the next step re-derives the same source and
;; re-submits under that same bound id, forever: one occupied id wedges folding
;; for the rest of the session, silently, because skipping a refused fold is
;; what keeps the drive alive.
;;
;; The id is discovered rather than hardcoded, as for BONE-4 in the runtime
;; suite. An oracle session runs the script until it creates a fold, and the id
;; is read back off the event that created it. A second session runs the same
;; script in its own store, with the same session id -- `driver-id` derives from
;; that, not from the database -- and the id is occupied before the drive
;; starts, by a submission the reducer rejects honestly. The poison is on the
;; driver's path rather than beside it: a rejection leaves the head unchanged,
;; and nothing on the submission path reads the clock, so every step up to the
;; first fold attempt is the step the oracle took.
(define wedge-workspace (make-workspace "wedge"))
(define wedge-policy
  (make-context-policy "context:wedge" 131072 1 8 limits))
(define wedge-route
  (route "route:wedge" 'coding wedge-policy '(never)))

;; The constant clock the rest of this suite runs on cannot show the defect:
;; with a fixed `now` the re-submitted payload is byte-identical, so the store
;; answers `duplicate` rather than `idempotency-conflict`. A clock that moves is
;; what makes the id and the payload disagree, and every real clock moves.
(define (stepping-clock)
  (let ([now 1000])
    (lambda ()
      (set! now (+ now 1))
      now)))

(define (wedge-runtime database)
  (initialize-runtime/clock
   database
   wedge-workspace
   (list wedge-route)
   (callback-adapter)
   (stepping-clock)
   "Trusted init."))

(define (wedge-press! runtime)
  (let ([ref (runtime-publish-text! runtime (make-string 15000 #\z))])
    (runtime-submit!
     runtime
     "input:message"
     `(send-message
       "scope:root"
       "message:wedge"
       ,ref
       "request:wedge"
       "work:wedge"
       "continuation:wedge"
       "provider:wedge-work"
       coding
       (verification-contract none)
       1000000
       500000
       10))
    (drive-terminal runtime "request:wedge")))

;; Returns the folds, or `()` if none appeared within the attempts given. A
;; wedged session legitimately produces none, so this reports rather than
;; raises.
(define (wedge-folds runtime attempts)
  (let loop ([attempts attempts])
    (let ([folds
           (state-entities (runtime-state runtime) 'fold-request)])
      (cond
       [(pair? folds) folds]
       [(zero? attempts) '()]
       [else
        (runtime-drive-until-blocked! runtime 200)
        (runtime-wait! runtime 1000)
        (loop (- attempts 1))]))))

;; `wedge-folds` returns the moment a fold exists, which is mid-drive: the wait
;; that produced it has queued a completion nobody has applied, and closing on
;; that raises rather than losing it. Drain before closing.
(define (wedge-settle! runtime)
  (let loop ([attempts 20])
    (unless (zero? attempts)
      (runtime-drive-until-blocked! runtime 200)
      (loop (- attempts 1)))))

(define (fold-creating-input runtime)
  (let loop ([batches (store-batches (runtime-store runtime))])
    (and
     (pair? batches)
     (or
      (let scan ([events (batch-events (car batches))])
        (and
         (pair? events)
         (if (contains?
              (canonical-string (event-payload (car events)))
              "(entity fold-request")
             (cadr (assq 'input (event-causes (car events))))
             (scan (cdr events)))))
      (loop (cdr batches))))))

(define wedge-oracle
  (wedge-runtime (string-append root "/wedge-oracle.sqlite3")))
(wedge-press! wedge-oracle)
(check 'the-oracle-folds (length (wedge-folds wedge-oracle 100)) 1)
(define wedge-input (fold-creating-input wedge-oracle))
(wedge-settle! wedge-oracle)
(runtime-close! wedge-oracle)

;; The control is the arrival check. It runs the same script in its own store
;; with nothing poisoned, and must request its fold under the same id -- which
;; is what makes the poisoned run below evidence rather than a coincidence. If
;; the derivation ever stops being reproducible across stores, this fails here
;; instead of the poison quietly missing and the next check passing vacuously.
(define wedge-control
  (wedge-runtime (string-append root "/wedge-control.sqlite3")))
(wedge-press! wedge-control)
(check 'the-control-folds (length (wedge-folds wedge-control 100)) 1)
(check 'and-under-the-id-the-oracle-used
       (equal? (fold-creating-input wedge-control) wedge-input)
       #t)
(wedge-settle! wedge-control)
(runtime-close! wedge-control)

(define wedge-poisoned
  (wedge-runtime (string-append root "/wedge-poisoned.sqlite3")))
(define wedge-poison
  (runtime-submit! wedge-poisoned wedge-input '(retry-fold "fold:absent")))
(check 'the-poison-occupies-the-id-without-corrupting-anything
       (list
        (submission-status wedge-poison)
        (rejection? (submission-result wedge-poison)))
       '(rejected #t))
(wedge-press! wedge-poisoned)
(define wedge-poisoned-folds (wedge-folds wedge-poisoned 100))
(check 'an-occupied-id-does-not-wedge-folding-for-the-session
       (length wedge-poisoned-folds)
       1)
(check 'and-the-refused-fold-is-re-requested-under-a-fresh-id
       (and
        (fold-creating-input wedge-poisoned)
        (not
         (equal? (fold-creating-input wedge-poisoned) wedge-input)))
       #t)
(wedge-settle! wedge-poisoned)
(runtime-close! wedge-poisoned)

;; Fold generation has a bounded, durable retry state machine. Automatic
;; retries wake a quiescent runtime; deterministic failures require an
;; explicit principal continuation.
(define-record-type test-fold-script
  (fields mode failures (mutable calls)))

(define-record-type test-clock
  (fields (mutable now)))

(define (make-advancing-clock start step)
  (let ([clock (make-test-clock start)])
    (lambda ()
      (test-clock-now-set!
       clock (+ (test-clock-now clock) step))
      (test-clock-now clock))))

(define (retry-fold-adapter mode failures)
  (let ([script (make-test-fold-script mode failures 0)])
    (make-callback-provider-adapter
     "provider:callback"
     "provider:callback:retry:v1"
     "deployment:local"
     #f
     #f
     (lambda (store state provider request-bytes cancellation?)
       (let* ([fold?
               (eq?
                (entity-field provider 'consumer-kind)
                'fold-generation)]
              [input (bytevector-length request-bytes)])
         (if (not fold?)
             (let* ([text "Work completed before fold retry."]
                    [artifact
                     (publish-artifact!
                      store
                      "text/plain; charset=utf-8"
                      (string->utf8 text))])
               (make-provider-execution
                (entity-field provider 'adapter)
                `(terminal
                  (completed
                   (answer
                    ,(derived-id
                      'message (entity-id provider))
                    ,artifact
                    ()))
                  (usage
                   ,input 0 0 ,(string-length text) 0 1
                   (retry-test)))))
             (begin
               (test-fold-script-calls-set!
                script (+ 1 (test-fold-script-calls script)))
               (if
                (<=
                 (test-fold-script-calls script)
                 (test-fold-script-failures script))
                (case (test-fold-script-mode script)
                  [(transient)
                   (make-provider-execution
                    (entity-field provider 'adapter)
                    '(terminal
                      (failed temporary-fold-provider)
                      unknown))]
                  [(deterministic)
                   (make-provider-execution
                    (entity-field provider 'adapter)
                    `(terminal
                      (completed
                       (malformed-fold-candidate deterministic))
                      (usage
                       ,input 0 0 1 0 1
                       (retry-test))))]
                  [else
                   (error
                    'architecture-tests
                    "unknown fold failure mode"
                    mode)])
                (let* ([text (make-string 9000 #\r)]
                       [artifact
                        (publish-artifact!
                         store
                         "text/plain; charset=utf-8"
                         (string->utf8 text))])
                  (make-provider-execution
                   (entity-field provider 'adapter)
                   `(terminal
                     (completed
                      (fold-candidate ,artifact 9000))
                     (usage
                      ,input 0 0 9000 0 1
                      (retry-test)))))))))))))

(define (submit-fold-pressure! runtime prefix)
  (let ([artifact
         (runtime-publish-text!
          runtime (make-string 15000 #\p))])
    (runtime-submit!
     runtime
     (string-append "input:" prefix)
     `(send-message
       "scope:root"
       ,(string-append "message:" prefix)
       ,artifact
       ,(string-append "request:" prefix)
       ,(string-append "work:" prefix)
       ,(string-append "continuation:" prefix)
       ,(string-append "provider:" prefix)
       coding
       (verification-contract none)
       1000000
       500000
       10))))

(define (drive-until-fold runtime predicate)
  (let loop ([remaining 200])
    (when (zero? remaining)
      (error
       'architecture-tests
       "fold retry did not reach expected state"
       (runtime-blockers runtime)))
    (let ([match
              (find
               predicate
               (state-entities
                (runtime-state runtime) 'fold-request))])
      (if match
          match
          (begin
            (runtime-drive-until-blocked! runtime 200)
            (runtime-wait! runtime 1000)
            (loop (- remaining 1)))))))

(define automatic-workspace (make-workspace "automatic-fold-retry"))
(define automatic-adapter
  (retry-fold-adapter 'transient 2))
(define automatic-route
  (route
   "route:automatic-fold-retry"
   'coding
   fold-policy
   '(never)
   automatic-adapter))
(define automatic-runtime
  (initialize-runtime/clock
   (string-append root "/automatic-fold-retry.sqlite3")
   automatic-workspace
   (list automatic-route)
   automatic-adapter
   (make-advancing-clock 1000 25)
   "Trusted init."))
(submit-fold-pressure! automatic-runtime "automatic-fold-retry")
(drive-until-fold
 automatic-runtime
 (lambda (fold)
   (eq? (entity-state fold) 'activated)))
(define automatic-folds
  (list-sort
   (lambda (left right)
     (< (entity-field left 'attempt)
        (entity-field right 'attempt)))
   (state-entities
    (runtime-state automatic-runtime) 'fold-request)))
(check 'automatic-fold-attempts
       (map
        (lambda (fold) (entity-field fold 'attempt))
        automatic-folds)
       '(0 1 2))
(check 'automatic-fold-retry-classes
       (map
        (lambda (fold) (entity-field fold 'retry-class))
        automatic-folds)
       '(transient transient succeeded))
(check 'completed-retry-chain-not-blocking
       (contains?
        (canonical-string (runtime-blockers automatic-runtime))
        "(fold-retries ())")
       #t)
(runtime-close! automatic-runtime)

(define manual-workspace (make-workspace "manual-fold-retry"))
(define manual-adapter
  (retry-fold-adapter 'deterministic 1))
(define manual-route
  (route
   "route:manual-fold-retry"
   'coding
   fold-policy
   '(never)
   manual-adapter))
(define manual-runtime
  (initialize-runtime/clock
   (string-append root "/manual-fold-retry.sqlite3")
   manual-workspace
   (list manual-route)
   manual-adapter
   (make-advancing-clock 1000 25)
   "Trusted init."))
(submit-fold-pressure! manual-runtime "manual-fold-retry")
(define deterministic-fold
  (drive-until-fold
   manual-runtime
   (lambda (fold)
     (eq?
      (entity-field fold 'retry-class)
      'deterministic))))
(check 'deterministic-fold-blocker-has-command
       (contains?
        (canonical-string (runtime-blockers manual-runtime))
        "(retry-fold ")
       #t)
(client-retry-fold!
 manual-runtime
 "input:manual-fold-retry:action"
 (entity-id deterministic-fold))
(drive-until-fold
 manual-runtime
 (lambda (fold)
   (eq? (entity-state fold) 'activated)))
(define manual-folds
  (list-sort
   (lambda (left right)
     (< (entity-field left 'attempt)
        (entity-field right 'attempt)))
   (state-entities
    (runtime-state manual-runtime) 'fold-request)))
(check 'manual-fold-attempts
       (map
        (lambda (fold) (entity-field fold 'attempt))
        manual-folds)
       '(0 1))
(check 'manual-fold-generation
       (entity-field (cadr manual-folds) 'manual-generation)
       1)
(runtime-close! manual-runtime)

;; Typed cell division is a durable CPS split/All-join, not a hidden supervisor.
(define cell-workspace (make-workspace "cells"))
(define cell-policy
  (make-context-policy "context:cells" 131072 1 8 limits))
(define coding-route
  (route
   "route:coding"
   'coding
   cell-policy
   '(cellular 1 1 (research verification) 3 1)))
(define research-route
  (route "route:research" 'research cell-policy '(never)))
(define verification-route
  (route "route:verification" 'verification cell-policy '(never)))
(define cell-runtime
  (initialize-runtime
   (string-append root "/cells.sqlite3")
   cell-workspace
   (list coding-route research-route verification-route)
   (callback-adapter)))
(define cell-message
  (runtime-publish-text! cell-runtime "Investigate and implement."))
(runtime-submit!
 cell-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:cells"
   ,cell-message
   "request:cells"
   "work:cells"
   "continuation:cells"
   "provider:cells"
   coding
   (verification-contract none)
   1000000
   500000
   10))
(define cell-final (drive-terminal cell-runtime "request:cells"))
(define join (car (state-entities cell-final 'join)))
(check 'join-released (entity-state join) 'released)
(check 'exact-membership (length (entity-field join 'children)) 2)
(check 'all-outcomes (length (entity-field join 'outcomes)) 2)
(check 'children-complete
       (for-all
        (lambda (child)
          (eq? (entity-state child) 'completed))
        (filter
         (lambda (work)
           (not (string=? (entity-id work) "work:cells")))
         (state-entities cell-final 'work-attempt)))
       #t)
(check 'parent-complete
       (entity-state
        (state-entity cell-final 'work-attempt "work:cells"))
       'completed)
;; --- the stack pops ---------------------------------------------------------
;;
;; A delegated cell is a call, so its working history belongs to its own
;; frame. It did not: every cell wrote into the session's lineage, so a
;; caller's context ended up holding every child's whole transcript. Measured
;; on a live fanout run before the fix: 31,377 of 36,566 model-authored bytes
;; in the parent's compiled context -- 86% -- were child transcript. What a
;; call keeps is the results, and the join has always carried those back as
;; `join-outcomes'.

(define parent-cell
  (state-entity cell-final 'work-attempt "work:cells"))
(define child-cells
  (filter
   (lambda (work) (not (string=? (entity-id work) "work:cells")))
   (state-entities cell-final 'work-attempt)))

(check 'a-child-cell-has-its-own-frame
       (for-all
        (lambda (child)
          (not (string=? (entity-field child 'lineage)
                         (entity-field parent-cell 'lineage))))
        child-cells)
       #t)
(check 'and-the-children-do-not-share-one-either
       (let ([frames (map (lambda (c) (entity-field c 'lineage)) child-cells)])
         (= (length frames)
            (length
             (let loop ([rest frames] [seen '()])
               (cond
                [(null? rest) seen]
                [(member (car rest) seen) (loop (cdr rest) seen)]
                [else (loop (cdr rest) (cons (car rest) seen))])))))
       #t)

;; A call returns a value, and the value is in the log.
;;
;; The children's results reached the caller only as `((join-outcomes ...))`
;; on the synthesis turn's compile obligation -- a transient payload, seen
;; once. A correction turn compiled `rejected-response` instead, a following
;; tool turn compiled `resume-outcome`, and the durable record held nothing
;; about what the call produced. The caller's frame after a completed
;; two-child join was four nodes: the stimulus, the delegate announcement,
;; the synthesis, the verification. Nothing said what came back.
(check 'the-callers-frame-records-what-came-back
       (let* ([parent-frame (entity-field parent-cell 'lineage)]
              [path
               (context-path
                cell-final parent-frame
                (state-context-head cell-final parent-frame))]
              [returns
               (filter
                (lambda (node)
                  (let ([author (entity-field node 'author)])
                    (and (pair? author) (eq? (car author) 'join))))
                path)])
         (length returns))
       (length child-cells))

;; ...and each cites the artifact its child actually produced, rather than
;; a copy of the bytes or a bare id.
(check 'and-each-return-cites-its-childs-artifact
       (let* ([parent-frame (entity-field parent-cell 'lineage)]
              [path
               (context-path
                cell-final parent-frame
                (state-context-head cell-final parent-frame))]
              [child-artifacts
               (apply append
                      (map (lambda (c) (entity-field c 'artifacts))
                           child-cells))])
         (for-all
          (lambda (node)
            (let ([author (entity-field node 'author)])
              (or (not (and (pair? author) (eq? (car author) 'join)))
                  (and (member (entity-field node 'artifact)
                               child-artifacts)
                       #t))))
          path))
       #t)

;; The point of the frames: the caller's compiled path holds only its own.
;;
;; This was written as `exists (in child-frames) over (filter (= parent-frame))`
;; -- two predicates that partition, so it evaluated to #f for every possible
;; state including total regression. It asserted nothing. What it should have
;; said is that the caller's PATH, the thing a request is compiled from, does
;; not contain a node any child wrote.
(check 'no-child-node-reaches-the-callers-path
       (let* ([parent-frame (entity-field parent-cell 'lineage)]
              [child-frames
               (map (lambda (c) (entity-field c 'lineage)) child-cells)]
              [path
               (context-path
                cell-final parent-frame
                (state-context-head cell-final parent-frame))])
         (exists
          (lambda (node)
            (and (member (entity-field node 'lineage) child-frames) #t))
          path))
       #f)

;; ...and the children really did work, so the check above is not vacuous.
(check 'the-children-wrote-into-their-own-frames
       (let ([child-frames
              (map (lambda (c) (entity-field c 'lineage)) child-cells)])
         (positive?
          (length
           (filter
            (lambda (node)
              (and (member (entity-field node 'lineage) child-frames) #t))
            (state-entities cell-final 'context-node)))))
       #t)

;; A child gets its own FRAME. It also gets its caller's world, which this
;; fixture cannot check -- `parent-cell` was opened by `send-message`, so its
;; world is #f and comparing #f to #f passes either way. That half is pinned
;; against the splitting fork in the authority fixture instead.
(check 'a-child-gets-its-own-frame
       (for-all
        (lambda (child)
          (not (string=? (entity-field child 'lineage)
                         (entity-field parent-cell 'lineage))))
        child-cells)
       #t)

;; A stack you cannot look at is a worse deal than no stack. Delegated cells
;; got their own frames and promptly became invisible -- durable, replayable,
;; and unreachable from every projection, because `client-context` walked the
;; session's lineage and nothing else. It now lists one frame per cell and
;; takes the frame to walk.
;; Every growing part of the report is a bounded section now -- `(KEY (window
;; KEPT DROPPED) ENTRIES)`, the shape chat and development already use -- so
;; the entries are the second element, not the first.
(define (context-entry datum key)
  (caddr (assq key (cddr datum))))

(define (context-window datum key)
  (cadr (assq key (cddr datum))))

(define cell-context (client-context cell-runtime))
(define listed-frames (context-entry cell-context 'frames))

(check 'every-cell-is-a-listed-frame
       (length listed-frames)
       (length (state-entities cell-final 'work-attempt)))
(check 'the-listing-names-each-frames-cell
       (let ([cells
              (map (lambda (frame) (cadr (assq 'cell (cddr frame))))
                   listed-frames)])
         (for-all
          (lambda (work) (and (member (entity-id work) cells) #t))
          (state-entities cell-final 'work-attempt)))
       #t)

;; Walking a child's frame yields that child's nodes, and the caller's yields
;; only the caller's -- which is the whole property frames exist for, read
;; back through the projection an operator actually has.
(define a-child-frame
  (entity-field (car child-cells) 'lineage))
;; Walking a child's frame must yield the CHILD's nodes. Asserting the path
;; is merely non-empty passed with the argument ignored, because the
;; session's path is non-empty too.
(check 'a-child-frame-walk-yields-that-childs-nodes
       (let ([path
              (context-entry
               (client-context cell-runtime a-child-frame) 'path)])
         (and (positive? (length path))
              (for-all
               (lambda (entry)
                 (let ([node
                        (state-entity
                         cell-final 'context-node (cadr entry))])
                   (and node
                        (string=?
                         (entity-field node 'lineage)
                         a-child-frame))))
               path)))
       #t)
;; This compared `cell-context` against a second `(client-context
;; cell-runtime)` -- the same call, on a quiesced runtime. `(equal? f(x)
;; f(x))`, under a name claiming an exclusion property it never touched. It
;; passed with the lineage argument entirely ignored. What it should assert
;; is that the caller's walk contains none of the child's nodes.
(check 'and-the-callers-walk-excludes-the-childs-nodes
       (let ([caller-ids
              (map (lambda (entry) (cadr entry))
                   (context-entry cell-context 'path))]
             [child-ids
              (map (lambda (entry) (cadr entry))
                   (context-entry
                    (client-context cell-runtime a-child-frame)
                    'path))])
         (exists (lambda (id) (and (member id caller-ids) #t)) child-ids))
       #f)
(check 'the-two-walks-differ
       (equal?
        (context-entry cell-context 'path)
        (context-entry (client-context cell-runtime a-child-frame) 'path))
       #f)

(define divided-work
  (state-entities cell-final 'work-attempt))
(check 'allocation-conserved
       (apply + (map
                 (lambda (work)
                   (entity-field work 'allocation))
                 divided-work))
       500000)
(check 'every-continuation-funded
       (for-all
        (lambda (work)
          (positive? (entity-field work 'allocation)))
        divided-work)
       #t)
(define cell-chat-entries
  (list-ref (client-chat cell-runtime) 3))
(define cell-development
  (client-development cell-runtime))
(define cell-development-entries
  (list-ref cell-development 3))
(define (entity-lifecycle-event? event)
  (match-tagged-list
   (event-payload event)
   [(entity-created entity) (and (datum->entity entity) #t)]
   [(entity-transitioned expected-revision entity)
    (and (datum->entity entity) #t)]
   [else #f]))
(define (development-entries-of-category entries category)
  (filter
   (lambda (entry)
     (and
      (list? entry)
      (>= (length entry) 4)
      (eq? (list-ref entry 3) category)))
   entries))
(check 'cell-chat-keeps-only-relationship-messages
       (length cell-chat-entries)
       2)
(check 'development-projection-version
       (cadr cell-development)
       4)
(check 'cell-results-go-to-development
       (length
        (development-entries-of-category
         cell-development-entries 'cell))
       2)
(check 'development-covers-every-entity-lifecycle-event
       (length cell-development-entries)
       (length
        (filter
         entity-lifecycle-event?
         (state-events cell-final))))
(check 'development-includes-session
       (pair?
        (development-entries-of-category
         cell-development-entries 'session))
       #t)
(check 'development-includes-active-scope
       (exists
        (lambda (entry)
          (and
           (eq? (list-ref entry 3) 'scope)
           (eq? (list-ref entry 7) 'active)))
        cell-development-entries)
       #t)
(check 'development-includes-context
       (pair?
        (development-entries-of-category
         cell-development-entries 'context))
       #t)
(check 'development-includes-work
       (pair?
        (development-entries-of-category
         cell-development-entries 'work))
       #t)
(check 'development-includes-provider
       (pair?
        (development-entries-of-category
         cell-development-entries 'provider))
       #t)
(check 'development-includes-cost
       (pair?
        (development-entries-of-category
         cell-development-entries 'cost))
       #t)
(client-react!
 cell-runtime
 "input:reaction"
 "reaction:cells:thumb"
 "message:cells"
 "👍")
(define reacted-chat (client-chat cell-runtime))
(define reacted-entry
  (find
   (lambda (entry)
     (string=? (list-ref entry 1) "message:cells"))
   (list-ref reacted-chat 3)))
(check 'chat-reaction-durable
       (cadr (list-ref reacted-entry 11))
       '((reaction
          "reaction:cells:thumb"
          "👍"
          "principal:local"
          active
          #f)))
(client-remove-reaction!
 cell-runtime
 "input:reaction:remove"
 "reaction:cells:thumb"
 'user-removed)
(check 'chat-reaction-removal-durable
       (entity-state
        (state-entity
         (runtime-state cell-runtime)
         'reaction
         "reaction:cells:thumb"))
       'removed)
;; The fork checks run last because they add frames and events to this
;; runtime, and the projection checks above count both.

;; --- fork: a second future from one past -------------------------------
;;
;; The decisive test of context-as-continuation. nom could only ever resume
;; the frontier: `recover` re-invokes the latest continuation after a crash,
;; and nothing took a stored one and invoked it with a different successor.
;; That single missing verb is the whole distance between having a stack and
;; having continuations -- backtracking, tree search and debate are all
;; "invoke an older continuation", or "invoke one continuation twice".
;;
;; A fork opens work in a fresh frame rooted at an existing node. Because a
;; lineage is a named position in the parent chain rather than a set of
;; nodes, the new frame inherits everything up to that node and nothing
;; after it.

(define caller-path
  (context-path
   cell-final
   (entity-field parent-cell 'lineage)
   (state-context-head
    cell-final (entity-field parent-cell 'lineage))))

;; The MIDDLE of the caller's record, not its root. Forking at the root left
;; exactly one node on the inherited side, so "inherits the record up to the
;; fork point" could not be told apart from "inherits the fork point", and
;; "nothing after it" tested only that the caller's head was absent -- every
;; node between could have leaked in and both checks would have passed.
(define fork-index (div (length caller-path) 2))
(define fork-point (entity-id (list-ref caller-path fork-index)))
(define nodes-before-the-fork
  (map entity-id (list-head caller-path (+ fork-index 1))))
(define nodes-after-the-fork
  (map entity-id (list-tail caller-path (+ fork-index 1))))

(check 'the-fork-point-has-record-on-both-sides
       (and (> (length nodes-before-the-fork) 1)
            (> (length nodes-after-the-fork) 1))
       #t)

;; Two forks differ in five identifiers and nothing else. Spelled out twice
;; the difference was the thing hardest to see.
(define (fork-at node input-id suffix prompt)
  (runtime-submit!
   cell-runtime
   input-id
   `(fork-context
     ,node
     #f
     #f
     "scope:root"
     ,(string-append "message:" suffix)
     ,prompt
     ,(string-append "request:" suffix)
     ,(string-append "work:" suffix)
     ,(string-append "continuation:" suffix)
     ,(string-append "provider:" suffix)
     coding
     (verification-contract none)
     1000000
     500000
     10)))

(define (frame-node-ids state work-id)
  (let* ([cell (state-entity state 'work-attempt work-id)]
         [frame (entity-field cell 'lineage)])
    (map entity-id
         (context-path state frame (state-context-head state frame)))))

(define fork-prompt
  (runtime-publish-text! cell-runtime "Try this differently."))
(define fork-submission
  (fork-at fork-point "input:fork" "forked" fork-prompt))
(define forked (runtime-state cell-runtime))

(check 'the-fork-was-accepted
       (submission-status fork-submission)
       'accepted)

(check 'a-fork-opens-work-in-a-new-frame
       (let ([cell (state-entity forked 'work-attempt "work:forked")])
         (and cell
              (not (string=? (entity-field cell 'lineage)
                             (entity-field parent-cell 'lineage)))))
       #t)

;; It inherits the past: the WHOLE record up to the fork point, in order, is
;; the head of the forked frame's own path.
(check 'and-inherits-the-record-up-to-the-fork-point
       (list-head
        (frame-node-ids forked "work:forked")
        (length nodes-before-the-fork))
       nodes-before-the-fork)

;; ...and nothing after it. Not merely that the caller's head is absent --
;; that every one of the caller's later nodes is. This is what makes a fork a
;; second future rather than a copy.
(check 'and-nothing-after-it
       (filter
        (lambda (id) (member id (frame-node-ids forked "work:forked")))
        nodes-after-the-fork)
       '())

;; The forked frame is the inherited prefix plus its own new node, and no
;; more: the two checks above would both pass if it also carried nodes from
;; somewhere else entirely.
(check 'and-adds-exactly-its-own-node
       (length (frame-node-ids forked "work:forked"))
       (+ (length nodes-before-the-fork) 1))


;; Two forks at one node are two futures from one past -- multi-shot
;; invocation of one continuation, which is the thing a stack cannot do.
(define fork-prompt-b
  (runtime-publish-text! cell-runtime "And try this."))
(define fork-submission-b
  (fork-at fork-point "input:fork-b" "forked-b" fork-prompt-b))
(define forked-twice (runtime-state cell-runtime))

(check 'one-continuation-invoked-twice-gives-two-frames
       (let ([a (state-entity forked-twice 'work-attempt "work:forked")]
             [b (state-entity forked-twice 'work-attempt "work:forked-b")])
         (and a b
              (not (string=? (entity-field a 'lineage)
                             (entity-field b 'lineage)))))
       #t)

;; ...and neither branch can see the other. Two futures from one past, not
;; one future written twice.
(check 'and-neither-branch-sees-the-other
       (let ([a (frame-node-ids forked-twice "work:forked")]
             [b (frame-node-ids forked-twice "work:forked-b")])
         (list
          (filter (lambda (id) (member id b)) a)
          (filter (lambda (id) (member id a)) b)))
       (list nodes-before-the-fork nodes-before-the-fork))

;; The safety property, and the one that had been pinned by nothing. A fork
;; rewinds the CONTEXT and not the STATE. The obvious other implementation --
;; "replay to sequence N and continue" -- would resurrect spent authority: a
;; single-use authorization consumed before the fork point would be
;; `available` again on the other side, and the second branch could re-execute
;; an effect the first had already performed.
;;
;; This check ran against `cell-runtime`, which never proposes a tool. Its
;; authorization table is empty, so the check was `(equal? '() '())` -- it
;; passed with `fork-context` deleted, and it would have passed on the very
;; implementation it names. A property about spent authority needs a session
;; that has spent some, so it gets one.
(define authority-workspace (make-workspace "fork-authority"))
;; A real repository, because a world is a git tree and a workspace that is
;; not one honestly reports `world-unavailable` -- which is the right answer
;; and not the one this fixture is here to exercise.
(check 'the-authority-workspace-is-a-repository
       (process-result-exit-code
        (run-argv
         "sh"
         '("-c"
           "git init -q -b main . && git config user.email t@nom.local && \
              git config user.name nom && printf 'seed\n' > seed.txt && \
              git add seed.txt && git commit -q -m seed")
         authority-workspace 20000 65536))
       0)
(define authority-adapter
  (make-scripted-provider-adapter
   "provider:callback"
   '((tool run-process
           ((program "true")
            (argv ("true"))
            (cwd ".")
            (network #f)
            (timeout-ms 1000)
            (output-max 1024)))
     (answer "Ran the process.")
     ;; The fork opens a second turn, which needs a script entry of its own.
     (answer "Answered the fork.")
     ;; ...and the world-fork below opens on a route that SPLITS, so it needs
     ;; one answer for its child and one for the synthesis that joins it.
     (answer "Child answered.")
     (answer "Synthesis answered."))))
(define authority-runtime
  (initialize-runtime
   (string-append root "/fork-authority.sqlite3")
   authority-workspace
   (list
    (make-route
     "route:authority"
     'coding
     "provider:callback"
     (provider-adapter-identity authority-adapter)
     "endpoint:test"
     "model:test"
     "nom-canonical-v1"
     cell-policy
     '(read-file run-process)
     1024
     '(pricing 0 0 0 0 0)
     '(never)
     1)
    ;; A route that SPLITS, for the world-inheritance check further down: a
    ;; child's world can only be compared with its caller's when the caller
    ;; has one, and only a fork can give a cell a world.
    (make-route
     "route:authority-split"
     'research
     "provider:callback"
     (provider-adapter-identity authority-adapter)
     "endpoint:test"
     "model:test"
     "nom-canonical-v1"
     cell-policy
     '(read-file run-process)
     1024
     '(pricing 0 0 0 0 0)
     '(cellular 1 1 (verification) 3 1)
     1)
    (make-route
     "route:authority-child"
     'verification
     "provider:callback"
     (provider-adapter-identity authority-adapter)
     "endpoint:test"
     "model:test"
     "nom-canonical-v1"
     cell-policy
     '(read-file)
     1024
     '(pricing 0 0 0 0 0)
     '(never)
     1))
   authority-adapter))
(define authority-goal
  (runtime-publish-text! authority-runtime "Run it."))
(runtime-submit!
 authority-runtime
 "input:authority"
 `(send-message
   "scope:root"
   "message:authority"
   ,authority-goal
   "request:authority"
   "work:authority"
   "continuation:authority"
   "provider:authority"
   coding
   (verification-contract none)
   1000000
   500000
   10))

;; `run-process` decides `approval` under the default policy, so this parks
;; until a principal grants it. Granting is the whole point: the authorization
;; that results is single-use, and consuming it is the act a fork must not
;; undo.
(let loop ([attempts 100])
  (when (zero? attempts)
    (error 'architecture-tests
           "authority session did not terminate"
           (runtime-blockers authority-runtime)))
  (for-each
   (lambda (approval)
     (when (eq? (entity-state approval) 'waiting)
       (client-grant!
        authority-runtime
        (string-append "input:grant:" (entity-id approval))
        (entity-id approval)
        (entity-field approval 'execution-digest))))
   (state-entities (runtime-state authority-runtime) 'approval))
  (let ([request
         (state-entity
          (runtime-state authority-runtime)
          'work-request "request:authority")])
    (unless (and request
                 (memq (entity-state request)
                       '(completed failed cancelled)))
      (runtime-drive-until-blocked! authority-runtime 200)
      (runtime-wait! authority-runtime 1000)
      (loop (- attempts 1)))))

(define (authority-states runtime)
  (list-sort
   (lambda (left right) (string<? (car left) (car right)))
   (map (lambda (a) (cons (entity-id a) (entity-state a)))
        (state-entities (runtime-state runtime) 'authorization))))

(define spent-authority (authority-states authority-runtime))

;; Without this the rest of the section is `(equal? '() '())` again, which is
;; exactly how the old check came to say nothing.
(check 'the-authority-fixture-actually-spent-authority
       (and (pair? spent-authority)
            (for-all (lambda (a) (eq? (cdr a) 'consumed)) spent-authority))
       #t)

(define authority-fork-point
  (let* ([state (runtime-state authority-runtime)]
         [path
          (context-path
           state "lineage:main" (state-context-head state "lineage:main"))])
    (entity-id (car path))))
(define authority-fork-prompt
  (runtime-publish-text! authority-runtime "Do it another way."))

(check 'the-authority-fork-was-accepted
       (submission-status
        (runtime-submit!
         authority-runtime
         "input:authority-fork"
         `(fork-context
           ,authority-fork-point
           #f
           #f
           "scope:root" "message:af" ,authority-fork-prompt
           "request:af" "work:af" "continuation:af" "provider:af"
           coding (verification-contract none) 1000000 500000 10)))
       'accepted)

;; The fork point is BEFORE the tool call, so a context rewind reaches back
;; past the grant. Every authorization keeps the state it already had.
;;
;; Worth stating exactly how strong this is, since the commit that added the
;; verb overclaimed it: `consumed -> available` is not in `legal-transition?`
;; at all, so even a fork that tried to rewind authority could not, and the
;; property is defended a level below this verb. What this check guards is a
;; future fork that rewinds by replaying to a sequence rather than by naming
;; a frame -- the implementation that would sidestep `legal-transition?`
;; entirely by never emitting a transition.
(check 'a-fork-does-not-resurrect-spent-authority
       (authority-states authority-runtime)
       spent-authority)

;; A cell's VERDICT belongs in the cell's own frame. `verification-finished`
;; read `(session-lineage state)`, so every verification node -- the fork's
;; included -- landed in the root frame. The fork then never recorded the
;; outcome of its own work, and the frame it forked FROM accumulated the
;; verdicts of everything forked out of it: the past collecting the futures.
;; This is the same defect `0ac5c13` named -- every write site parameterised,
;; a read site left behind -- at one site the frames work missed.
(drive-terminal authority-runtime "request:af")
(define forked-cell-frame
  (entity-field
   (state-entity (runtime-state authority-runtime) 'work-attempt "work:af")
   'lineage))
(define (verification-frames runtime)
  (map (lambda (node) (entity-field node 'lineage))
       (filter
        (lambda (node)
          (eq? (entity-field node 'segment-kind) 'verification))
        (state-entities (runtime-state runtime) 'context-node))))

(check 'a-forked-cells-verdict-lands-in-the-forked-cells-frame
       (and (member forked-cell-frame
                    (verification-frames authority-runtime))
            #t)
       #t)

;; ...and the caller's frame carries exactly its own verdict, not the fork's
;; as well. Membership alone would pass on a node written to both.
(check 'and-the-callers-frame-does-not-collect-it
       (length
        (filter
         (lambda (frame) (string=? frame "lineage:main"))
         (verification-frames authority-runtime)))
       1)

;; The world rule, end to end through a real session rather than at the
;; reducer's door. This fixture ran `run-process`, which declares write-fs, so
;; its receipt records the world that effect left -- and that world, and only
;; that world, is one a fork here may name.
(define recorded-worlds
  (filter
   (lambda (world) (and world (eq? (car world) 'world)))
   (map (lambda (receipt) (entity-field receipt 'world))
        (state-entities (runtime-state authority-runtime) 'receipt))))

(check 'the-session-recorded-a-world
       (and (pair? recorded-worlds) #t)
       #t)

(check 'a-fork-may-name-a-world-this-session-produced
       (submission-status
        (runtime-submit!
         authority-runtime
         "input:world-fork"
         `(fork-context
           ,authority-fork-point
           ,(car recorded-worlds)
           #f
           "scope:root" "message:wf" ,authority-fork-prompt
           "request:wf" "work:wf" "continuation:wf" "provider:wf"
           coding (verification-contract none) 1000000 500000 10)))
       'accepted)

;; ...and the cell it opened carries it, which is what makes the cell run
;; somewhere other than the session's workspace.
(check 'and-the-cell-it-opens-carries-that-world
       (entity-field
        (state-entity (runtime-state authority-runtime)
                      'work-attempt "work:wf")
        'world)
       (car recorded-worlds))

;; A tree oid that is a perfectly good oid and that this session never
;; produced is refused. Mounting is otherwise an unaudited bulk write.
(check 'and-may-not-name-one-it-did-not
       (submission-result
        (runtime-submit!
         authority-runtime
         "input:world-fork-bad"
         `(fork-context
           ,authority-fork-point
           (world "0123456789abcdef0123456789abcdef01234567")
           #f
           "scope:root" "message:wfb" ,authority-fork-prompt
           "request:wfb" "work:wfb" "continuation:wfb" "provider:wfb"
           coding (verification-contract none) 1000000 500000 10)))
       '(rejected invalid-fork "world was not produced by this session"))

;; A child gets its caller's WORLD and its own FRAME. That split is what makes
;; delegation a call: the child works on the caller's tree -- that is the work
;; -- and keeps its own history, so its reasoning does not land in the
;; caller's context. Inheriting the frame would weld the two histories
;; together, which is the defect `0ac5c13` fixed; not inheriting the world
;; would send a child to edit a different tree than the one it was asked
;; about, which is what it did until a moment ago.
;;
;; This needs a caller that HAS a world, which only a fork can produce, on a
;; route that splits. The `cell-runtime` fixture has the split and no world,
;; so the same check there compared #f to #f and passed either way.
(define world-split-fork
  (runtime-submit!
   authority-runtime
   "input:world-split"
   `(fork-context
     ,authority-fork-point
     ,(car recorded-worlds)
     #f
     "scope:root" "message:ws" ,authority-fork-prompt
     "request:ws" "work:ws" "continuation:ws" "provider:ws"
     research (verification-contract none) 1000000 500000 10)))

(check 'the-splitting-fork-was-accepted
       (submission-status world-split-fork)
       'accepted)

(drive-terminal authority-runtime "request:ws")

(define world-split-parent
  (state-entity (runtime-state authority-runtime) 'work-attempt "work:ws"))

;; The join names its own children, which is the only identification here that
;; does not smuggle the answer into the question: filtering the cells by the
;; world they carry and then asserting something about that world would be
;; circular.
(define world-split-delegates
  (let* ([state (runtime-state authority-runtime)]
         [join
          (find
           (lambda (join)
             (equal? (entity-field join 'parent-attempt) "work:ws"))
           (state-entities state 'join))])
    (if (not join)
        '()
        (map
         (lambda (child)
           (state-entity state 'work-attempt (list-ref child 3)))
         (entity-field join 'children)))))

;; Without this the two checks below are `(for-all p '())`, which is #t.
(check 'the-splitting-fork-delegated
       (and (pair? world-split-delegates) #t)
       #t)

(check 'a-child-inherits-its-callers-world
       (for-all
        (lambda (child)
          (equal? (entity-field child 'world)
                  (entity-field world-split-parent 'world)))
        world-split-delegates)
       #t)

(check 'and-keeps-a-frame-of-its-own
       (for-all
        (lambda (child)
          (not (string=? (entity-field child 'lineage)
                         (entity-field world-split-parent 'lineage))))
        world-split-delegates)
       #t)

(runtime-close! authority-runtime)

;; The third read site, and the last: `steer` corrected the session's frame
;; whatever frame the cell being corrected was running in, so a delegated or
;; forked cell could not be steered at all -- the correction landed where that
;; cell never reads. It names the frame now.
(check 'a-forked-cell-can-be-steered
       (let* ([frame
               (entity-field
                (state-entity forked-twice 'work-attempt "work:forked")
                'lineage)]
              [result
               (runtime-submit!
                cell-runtime
                "input:steer-fork"
                `(steer
                  "scope:root" "message:steer-fork" ,fork-prompt
                  ,frame))]
              [state (runtime-state cell-runtime)])
         (list
          (submission-status result)
          ;; ...and THE CORRECTION is in that frame. Asserting that the
          ;; frame's head carries the frame's lineage passes either way --
          ;; the fork's own node satisfies it -- so this names the steering
          ;; message and asks which frame it landed in.
          (map (lambda (node) (entity-field node 'lineage))
               (filter
                (lambda (node)
                  (equal?
                   (assq 'steering (entity-field node 'source))
                   '(steering "message:steer-fork")))
                (state-entities state 'context-node)))))
       (list
        'accepted
        (list
         (entity-field
          (state-entity forked-twice 'work-attempt "work:forked")
          'lineage))))

;; A frame nobody runs in is a typo, not a destination. Without this a
;; mistyped lineage opens a frame no cell compiles -- silently, and reported
;; as success.
(check 'steering-a-frame-no-cell-runs-in-is-refused
       (submission-result
        (runtime-submit!
         cell-runtime
         "input:steer-nowhere"
         `(steer
           "scope:root" "message:steer-nowhere" ,fork-prompt
           "lineage:nobody")))
       '(rejected invalid-steering "no cell runs in that frame"))

;; A fork point must be a real node, and the refusal must say so under the
;; fork's own name. `open-work' raised every shared check as `send-message'
;; and the guard around it tagged them `invalid-message', so the fork's tag
;; was reachable only for the handful of checks made before that call -- a
;; principal reading a refusal was told the wrong verb had failed.
(check 'a-fork-at-a-node-that-does-not-exist-is-refused
       (submission-result
        (fork-at "node:missing" "input:fork-missing" "missing" fork-prompt))
       '(rejected invalid-fork "fork point is not a context node"))

;; A check `open-work' makes on behalf of BOTH verbs -- reached only through
;; the shared body, so it is the one that proves the tag threads all the way
;; down rather than being applied by the four checks `fork-context' makes
;; before it calls. An attempt may not be allocated more than its request.
;; The two restrictions research/FORK-AUTHORITY.md refuses, pinned so that
;; refusing them is a decision this suite records rather than an omission
;; nobody noticed. A fork point is any context node that exists.
;;
;; A prompt is a protocol-OPEN node -- `make-user-node` writes
;; `(protocol-closed #f)` on every one -- so the rule `fold` uses for its
;; anchor would forbid forking at a prompt, which is the most useful thing
;; the verb does. A fold replaces the nodes it covers and would destroy the
;; call/result pairing; a fork replaces nothing.
(check 'a-fork-at-a-protocol-open-node-is-accepted
       (list
        (let ([node
               (state-entity
                forked-twice 'context-node (car nodes-before-the-fork))])
          (cadr (assq 'protocol-closed (entity-field node 'source))))
        (submission-status
         (fork-at
          (car nodes-before-the-fork)
          "input:fork-open" "open" fork-prompt)))
       '(#f accepted))

;; ...and a node belonging to a delegated child's private frame is legal too.
;; Every frame is readable session-wide already, and authority does not travel
;; with context -- a fork inherits nodes, never authorizations.
(check 'a-fork-at-another-frames-node-is-accepted
       (let* ([child-frame (entity-field (car child-cells) 'lineage)]
              [child-node
               (entity-id
                (car
                 (context-path
                  forked-twice
                  child-frame
                  (state-context-head forked-twice child-frame))))])
         (submission-status
          (fork-at child-node "input:fork-child" "child" fork-prompt)))
       'accepted)

;; A frame is named by the invocation, so reusing a work identifier is a
;; reused identifier and nothing more. It used to be caught a step earlier, by
;; a `fork frame already exists` check that could only ever mean this, and a
;; principal was told two forks had collided on a frame when what they had
;; done was reuse an id.
(check 'a-fork-reusing-a-work-identifier-says-so
       (submission-result
        (fork-at fork-point "input:fork-dup" "forked" fork-prompt))
       '(rejected invalid-fork "duplicate domain identifier"))

(check 'and-a-fork-refused-inside-the-shared-body-is-still-a-fork
       (submission-result
        (runtime-submit!
         cell-runtime
         "input:fork-overallocated"
         `(fork-context
           ,fork-point
           #f
           #f
           "scope:root" "message:over" ,fork-prompt "request:over"
           "work:over" "continuation:over" "provider:over" coding
           (verification-contract none) 1000 500000 10)))
       '(rejected invalid-fork "invalid work allocation"))

(runtime-close! cell-runtime)

;; A user answer resumes the same CPS work identity. The original goal,
;; blocking question, and response may each be referenced by history and the
;; invocation-local continuation, but the prompt renderer emits their bytes
;; exactly once.
(define question-workspace (make-workspace "question-resume"))
(define question-adapter
  (make-scripted-provider-adapter
   "provider:callback"
   '((question "UNIQUE-QUESTION-4c89")
     (answer "Question flow completed.")
     ;; The forked cell's turn, and the turn that resumes it. Both must be
     ;; scripted, or the fork below fails instead of asking.
     (question "UNIQUE-FORK-QUESTION-51ab")
     (answer "Forked question flow completed."))))
(define question-route
  (route
   "route:question"
   'coding
   cell-policy
   '(never)
   question-adapter))
(define question-runtime
  (initialize-runtime
   (string-append root "/question-resume.sqlite3")
   question-workspace
   (list question-route)
   question-adapter))
(define question-goal
  (runtime-publish-text!
   question-runtime
   "UNIQUE-GOAL-85d1"))
(runtime-submit!
 question-runtime
 "input:question"
 `(send-message
   "scope:root"
   "message:question-goal"
   ,question-goal
   "request:question"
   "work:question"
   "continuation:question"
   "provider:question"
   coding
   (verification-contract none)
   1000000
   500000
   1))
(define open-question
  (let loop ([remaining 40])
    (when (zero? remaining)
      (error 'architecture-tests
             "question did not open"
             (runtime-blockers question-runtime)))
    (let ([question
           (find
            (lambda (candidate)
              (eq? (entity-state candidate) 'open))
            (state-entities
             (runtime-state question-runtime)
             'question))])
      (if question
          question
          (begin
            (runtime-drive-until-blocked! question-runtime 100)
            (runtime-wait! question-runtime 1000)
            (loop (- remaining 1)))))))
(client-respond!
 question-runtime
 "input:question-response"
 (entity-field open-question 'await)
 (entity-id open-question)
 "UNIQUE-RESPONSE-a72e")
(define question-final
  (drive-terminal question-runtime "request:question"))
(define resumed-question-provider
  (find
   (lambda (provider)
     (and
      (not
       (string=?
        (entity-id provider)
        "provider:question"))
      (entity-field provider 'request-artifact)))
   (state-entities question-final 'provider-attempt)))
(define question-resume-request
  (utf8->string
   (read-artifact
    (runtime-store question-runtime)
    (entity-field
     resumed-question-provider
     'request-artifact))))
(check 'question-resume-goal-rendered-once
       (occurrences
        question-resume-request
        "UNIQUE-GOAL-85d1")
       1)
(check 'question-rendered-once
       (occurrences
        question-resume-request
        "UNIQUE-QUESTION-4c89")
       1)
(check 'user-response-rendered-once
       (occurrences
        question-resume-request
        "UNIQUE-RESPONSE-a72e")
       1)

;; The same flow one frame over. A cell that is not in the session's frame
;; asks a question; `respond-user-wait` wrote the answer to
;; `(session-lineage state)` while the question node went to the cell's frame
;; and `continue-after-user` plans the resumed turn against the CELL's head --
;; so the cell resumed without ever seeing the answer. In the root frame the
;; two lineages are the same string, which is why the checks above could not
;; see it.
(define question-fork-point
  (entity-id
   (car
    (context-path
     question-final
     "lineage:main"
     (state-context-head question-final "lineage:main")))))
(define question-fork-prompt
  (runtime-publish-text! question-runtime "UNIQUE-FORK-GOAL-9d02"))
(runtime-submit!
 question-runtime
 "input:question-fork"
 `(fork-context
   ,question-fork-point
   #f
   #f
   "scope:root" "message:qf" ,question-fork-prompt
   "request:qf" "work:qf" "continuation:qf" "provider:qf"
   coding (verification-contract none) 1000000 500000 1))
(define forked-question
  (let loop ([remaining 40])
    (when (zero? remaining)
      (error 'architecture-tests
             "forked question did not open"
             (runtime-blockers question-runtime)))
    (let ([question
           (find
            (lambda (candidate)
              (eq? (entity-state candidate) 'open))
            (state-entities
             (runtime-state question-runtime)
             'question))])
      (if question
          question
          (begin
            (runtime-drive-until-blocked! question-runtime 100)
            (runtime-wait! question-runtime 1000)
            (loop (- remaining 1)))))))
(client-respond!
 question-runtime
 "input:question-fork-response"
 (entity-field forked-question 'await)
 (entity-id forked-question)
 "UNIQUE-FORK-RESPONSE-6b13")
(define question-fork-final
  (drive-terminal question-runtime "request:qf"))
(define forked-question-frame
  (entity-field
   (state-entity question-fork-final 'work-attempt "work:qf")
   'lineage))

(check 'a-forked-cells-answer-lands-in-the-forked-cells-frame
       (map (lambda (node) (entity-field node 'lineage))
            (filter
             (lambda (node)
               (let ([source (entity-field node 'source)])
                 (and (assq 'response source) #t)))
             (state-entities question-fork-final 'context-node)))
       (list "lineage:main" forked-question-frame))

;; ...and the cell actually reads it. The frame check alone would pass on a
;; node written to a frame nothing compiles.
(define resumed-fork-provider
  (find
   (lambda (provider)
     (and (eq? (entity-field provider 'consumer-kind) 'work-turn)
          (string=? (entity-field provider 'consumer-id) "work:qf")
          (entity-field provider 'request-artifact)
          (contains?
           (utf8->string
            (read-artifact
             (runtime-store question-runtime)
             (entity-field provider 'request-artifact)))
           "UNIQUE-FORK-QUESTION-51ab")))
   (state-entities question-fork-final 'provider-attempt)))
(check 'and-the-forked-cell-resumes-having-read-it
       (occurrences
        (utf8->string
         (read-artifact
          (runtime-store question-runtime)
          (entity-field resumed-fork-provider 'request-artifact)))
        "UNIQUE-FORK-RESPONSE-6b13")
       1)

(runtime-close! question-runtime)

;; Configuration is an immutable generation. A continuation already owned by
;; version 1 compiles against that superseded route, while work created after
;; the atomic revision observes version 2.
(define configuration-workspace
  (make-workspace "configuration-revision"))
(define configuration-adapter
  (make-scripted-provider-adapter
   "provider:callback"
   '((answer "Version one continuation completed.")
     (answer "Version two continuation completed."))))
(define configuration-route-v1
  (route
   "route:configuration:v1"
   'coding
   cell-policy
   '(never)
   configuration-adapter))
(define configuration-policy-template
  (make-default-policy))
(define configuration-policy-v2
  (make-policy
   "policy:configuration:v2"
   2
   (entity-field configuration-policy-template 'rules)
   (entity-field configuration-policy-template 'adapters)
   (entity-field configuration-policy-template 'approval-defaults)))
(define configuration-route-v2
  (make-route
   "route:configuration:v2"
   'coding
   "provider:callback"
   (provider-adapter-identity configuration-adapter)
   "endpoint:test"
   "model:test:v2"
   "nom-canonical-v1"
   cell-policy
   '(read-file git-status)
   1024
   '(pricing 0 0 0 0 0)
   '(never)
   2))
(define configuration-runtime
  (initialize-runtime
   (string-append root "/configuration-revision.sqlite3")
   configuration-workspace
   (list configuration-route-v1)
   configuration-adapter))
(define configuration-first-goal
  (runtime-publish-text!
   configuration-runtime
   "VERSION-ONE-OWNED-GOAL"))
(runtime-submit!
 configuration-runtime
 "input:configuration:first"
 `(send-message
   "scope:root"
   "message:configuration:first"
   ,configuration-first-goal
   "request:configuration:first"
   "work:configuration:first"
   "continuation:configuration:first"
   "provider:configuration:first"
   coding
   (verification-contract none)
   1000000
   500000
   1))
(check 'configuration-revision-accepted
       (submission-status
        (client-revise-configuration!
         configuration-runtime
         "input:configuration:revise"
         1
         configuration-policy-v2
         (list configuration-route-v2)))
       'accepted)
(define configuration-first-final
  (drive-terminal
   configuration-runtime
   "request:configuration:first"))
(check 'owned-continuation-keeps-version-one
       (entity-field
        (state-entity
         configuration-first-final
         'provider-attempt
         "provider:configuration:first")
        'route)
       "route:configuration:v1")
(define configuration-second-goal
  (runtime-publish-text!
   configuration-runtime
   "VERSION-TWO-NEW-GOAL"))
(runtime-submit!
 configuration-runtime
 "input:configuration:second"
 `(send-message
   "scope:root"
   "message:configuration:second"
   ,configuration-second-goal
   "request:configuration:second"
   "work:configuration:second"
   "continuation:configuration:second"
   "provider:configuration:second"
   coding
   (verification-contract none)
   1000000
   500000
   1))
(define configuration-second-final
  (drive-terminal
   configuration-runtime
   "request:configuration:second"))
(check 'new-work-observes-version-two
       (entity-field
        (state-entity
         configuration-second-final
         'provider-attempt
         "provider:configuration:second")
        'route)
       "route:configuration:v2")
(check 'superseded-route-remains-addressable
       (entity-state
        (state-entity
         configuration-second-final
         'route
         "route:configuration:v1"))
       'superseded)
(runtime-close! configuration-runtime)

;; A provider can request the same typed division. The reducer validates route
;; membership and divides only the unspent allocation before starting children.
(define dynamic-workspace (make-workspace "dynamic-cells"))
(define dynamic-policy
  (make-context-policy "context:dynamic-cells" 131072 1 8 limits))
(define delegation-entry
  '(delegate "Investigate through typed cells." (research verification)))
(define delegation-digest
  (domain-hash
   'nom.script-response.v1
   "provider:dynamic"
   delegation-entry))
(define dynamic-join-id
  (derived-id 'join "provider:dynamic" delegation-digest))
(define dynamic-research-provider
  (derived-id 'provider dynamic-join-id 'research))
(define dynamic-verification-provider
  (derived-id 'provider dynamic-join-id 'verification))
(define dynamic-synthesis-provider
  (derived-id 'provider dynamic-join-id 'synthesis))
(define dynamic-adapter
  (make-scripted-provider-adapter
   "provider:callback"
   `((for "provider:dynamic" ,delegation-entry)
     (for ,dynamic-research-provider
          (answer "Research cell complete."))
     (for ,dynamic-verification-provider
          (answer "Verification cell complete."))
     (for ,dynamic-synthesis-provider
          (answer "Synthesis complete.")))))
(define dynamic-coding-route
  (route
   "route:dynamic-coding"
   'coding
   dynamic-policy
   '(never)
   dynamic-adapter))
(define dynamic-research-route
  (route
   "route:dynamic-research"
   'research
   dynamic-policy
   '(never)
   dynamic-adapter))
(define dynamic-verification-route
  (route
   "route:dynamic-verification"
   'verification
   dynamic-policy
   '(never)
   dynamic-adapter))
(define dynamic-runtime
  (initialize-runtime
   (string-append root "/dynamic-cells.sqlite3")
   dynamic-workspace
   (list
    dynamic-coding-route
    dynamic-research-route
    dynamic-verification-route)
   dynamic-adapter))
(define dynamic-message
  (runtime-publish-text! dynamic-runtime "Delegate this request."))
(runtime-submit!
 dynamic-runtime
 "input:dynamic"
 `(send-message
   "scope:root"
   "message:dynamic"
   ,dynamic-message
   "request:dynamic"
   "work:dynamic"
   "continuation:dynamic"
   "provider:dynamic"
   coding
   (verification-contract none)
   1000000
   500000
   1))
(define dynamic-final
  (drive-terminal dynamic-runtime "request:dynamic"))
(define dynamic-join
  (state-entity dynamic-final 'join dynamic-join-id))
(check 'dynamic-join-released
       (entity-state dynamic-join)
       'released)
(check 'dynamic-all-outcomes
       (length (entity-field dynamic-join 'outcomes))
       2)
(check 'dynamic-allocation-conserved
       (apply
        +
        (map
         (lambda (work)
           (entity-field work 'allocation))
         (state-entities dynamic-final 'work-attempt)))
       500000)
(check 'dynamic-request-completed
       (entity-state
        (state-entity
         dynamic-final 'work-request "request:dynamic"))
       'completed)
(check 'dynamic-chat-keeps-only-user-and-synthesis
       (length (list-ref (client-chat dynamic-runtime) 3))
       2)
(check 'dynamic-child-results-are-development
       (length
        (development-entries-of-category
         (list-ref (client-development dynamic-runtime) 3)
         'cell))
       2)
(define dynamic-synthesis-request
  (utf8->string
   (read-artifact
    (runtime-store dynamic-runtime)
    (entity-field
     (state-entity
      dynamic-final
      'provider-attempt
      dynamic-synthesis-provider)
     'request-artifact))))
(check 'join-goal-rendered-once
       (occurrences
        dynamic-synthesis-request
        "Delegate this request.")
       1)
(check 'join-research-result-rendered-once
       (occurrences
        dynamic-synthesis-request
        "Research cell complete.")
       1)
(check 'join-verification-result-rendered-once
       (occurrences
        dynamic-synthesis-request
        "Verification cell complete.")
       1)
(runtime-close! dynamic-runtime)


;; A request whose history has filled the route's allowance. There is no fold
;; available inside a request -- every node it could pick is protocol-open
;; until the request itself is terminal -- so a tool call admitted here has
;; nowhere to put its result, and the window check at compile is too late to
;; do anything but kill the cell. The model is told instead, out of the same
;; supply of corrections a malformed response spends, and the cell ends with
;; the reason on the record if it never stops asking for tools.
(define exhausted-workspace (make-workspace "exhausted"))
(define exhausted-source
  (string-append exhausted-workspace "/big.txt"))
(call-with-port
    (open-file-output-port
     exhausted-source
     (file-options no-fail)
     'block
     (native-transcoder))
  (lambda (port)
    (put-string port (make-string 60000 #\x))))
(define exhausted-policy
  (make-context-policy
   "context:exhausted"
   200000
   1
   2
   ;; Source bound above this route's 65536-byte segment limit, which the
   ;; capacity check requires: a bound under one segment cannot fold a
   ;; history whose first foldable node is a whole tool result.
   (make-fold-limits 150000 10000 147120)))
(define exhausted-adapter
  (make-callback-provider-adapter
   "provider:callback"
   "provider:callback:v1"
   "deployment:local"
   #f
   #f
   (lambda (store state provider request-bytes cancellation?)
     (let* ([provider-id (entity-id provider)]
            [artifact
             (publish-artifact!
              store
              "text/plain; charset=utf-8"
              (string->utf8 "read the big file"))])
       (make-provider-execution
        (entity-field provider 'adapter)
        `(terminal
          (completed
           (tool
            ,(derived-id 'proposal provider-id)
            read-file
            1
            ,artifact
            ((path "big.txt") (max-bytes 65536))))
          (usage
           ,(bytevector-length request-bytes)
           0 0 8 0 1 (callback))))))))
(define exhausted-route
  (route "route:exhausted" 'coding exhausted-policy '(never) exhausted-adapter))
;; The allowance reserves everything the path itself does not count: the static
;; half (bounded by the fold trigger), the turn the model is about to write,
;; and the one segment that can still arrive after the last check passed.
(check 'an-allowance-leaves-room-for-what-it-does-not-count
       (<=
        (+ (route-context-allowance exhausted-route)
           (route-segment-limit exhausted-route)
           (context-policy-fold-trigger exhausted-policy 1024)
           1024)
        (context-policy-usable-input exhausted-policy 1024))
       #t)
(define exhausted-runtime
  (initialize-runtime
   (string-append root "/exhausted.sqlite3")
   exhausted-workspace
   (list exhausted-route)
   exhausted-adapter))
(define exhausted-ref
  (runtime-publish-text! exhausted-runtime "Read it until you cannot."))
(runtime-submit!
 exhausted-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:exhausted"
   ,exhausted-ref
   "request:exhausted"
   "work:exhausted"
   "continuation:exhausted"
   "provider:exhausted-work"
   coding
   (verification-contract none)
   100000000
   50000000
   10))
(define exhausted-final (drive-terminal exhausted-runtime "request:exhausted"))
(define exhausted-request
  (state-entity exhausted-final 'work-request "request:exhausted"))
;; One 65536-byte result fits under the 32928-byte allowance check on the way
;; in and puts the path over it on the way out, which is the whole point: the
;; bound has to be checked before a result whose size it cannot know.
(check 'a-full-context-stops-running-tools
       (length (state-entities exhausted-final 'effect-attempt))
       1)
(check 'and-says-so-rather-than-dying-at-compile
       (car
        (entity-field
         (state-entity exhausted-final 'work-attempt "work:exhausted")
         'terminal-reason))
       'context-exhausted)
;; The first turn, the turn resumed after its one tool result, and then the
;; four corrections the cell is allowed before the reason becomes terminal.
;; Correction providers carry derived ids, so they are counted rather than
;; named.
;; Six work turns -- the first, the one resumed after its single tool result,
;; and four corrections -- beside one fold. The fold is expected and expected
;; to fail: this adapter answers every request with a tool call, including the
;; fold's, so the scenario isolates what happens when compaction is not
;; available to rescue the cell. `inflight` below covers the case where it is.
(check 'after-spending-every-correction-it-was-given
       (length
        (filter
         (lambda (provider)
           (eq? (entity-field provider 'consumer-kind) 'work-turn))
         (state-entities exhausted-final 'provider-attempt)))
       6)
(check 'even-with-no-usable-fold-to-rescue-it
       (map entity-state (state-entities exhausted-final 'fold-request))
       '(failed))
(runtime-close! exhausted-runtime)

;; The same shape with a provider that could fold, on a route that cannot be
;; helped by one. `selection-full-history` renders the lineage as the store
;; holds it, and step 5(c) leaves the nodes a summary covers exactly where
;; they are -- so a summary would land, compact nothing, and make the render
;; *larger* than before. This scenario used to pin exactly that waste (a
;; summary bought and relieving nothing); now it pins the refusal to buy it:
;; `pending-fold-pressure` folds only for routes whose selection declares
;; `summary-capacity`, so no fold is ever scheduled here. What makes the
;; unbounded selection honest rather than silent is the room check reading the
;; route's own selection -- measured against a compacted view no prompt of
;; this route ever carries, the cell would be told it had room it does not
;; have and would keep running tools until the endpoint refused the request.
(define unbounded-workspace (make-workspace "unbounded"))
(call-with-port
    (open-file-output-port
     (string-append unbounded-workspace "/big.txt")
     (file-options no-fail)
     'block
     (native-transcoder))
  (lambda (port)
    (put-string port (make-string 60000 #\x))))
(define unbounded-policy
  (make-context-policy
   "context:unbounded"
   200000
   1
   2
   (make-fold-limits 150000 10000 147120)))
(define unbounded-adapter
  (make-callback-provider-adapter
   "provider:callback"
   "provider:callback:v1"
   "deployment:local"
   #f
   #f
   (lambda (store state provider request-bytes cancellation?)
     (let* ([provider-id (entity-id provider)]
            [fold?
             (eq? (entity-field provider 'consumer-kind) 'fold-generation)]
            [text
             (if fold?
                 (string-append "summary-for:" provider-id)
                 "read the big file")]
            [artifact
             (publish-artifact!
              store "text/plain; charset=utf-8" (string->utf8 text))])
       (make-provider-execution
        (entity-field provider 'adapter)
        `(terminal
          (completed
           ,(if fold?
                `(fold-candidate ,artifact ,(string-length text))
                `(tool
                  ,(derived-id 'proposal provider-id)
                  read-file
                  1
                  ,artifact
                  ((path "big.txt") (max-bytes 65536)))))
          (usage
           ,(bytevector-length request-bytes)
           0 0 ,(string-length text) 0 1 (callback))))))))
(define unbounded-route
  (route/selection
   "route:unbounded" 'coding unbounded-policy '(never)
   'selection-full-history unbounded-adapter))
(define unbounded-runtime
  (initialize-runtime
   (string-append root "/unbounded.sqlite3")
   unbounded-workspace
   (list unbounded-route)
   unbounded-adapter))
(runtime-submit!
 unbounded-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:unbounded"
   ,(runtime-publish-text! unbounded-runtime "Read it until you cannot.")
   "request:unbounded"
   "work:unbounded"
   "continuation:unbounded"
   "provider:unbounded"
   coding
   (verification-contract none)
   100000000
   50000000
   10))
(define unbounded-final (drive-terminal unbounded-runtime "request:unbounded"))
(check 'no-summary-is-bought-for-a-route-it-cannot-relieve
       (state-entities unbounded-final 'fold-request)
       '())
;; The route still ends, and ends honestly: the room check refuses the turn
;; against the bytes this selection actually renders, instead of letting the
;; cell run on a figure that describes a different route's prompt.
(check 'and-the-room-check-still-refuses-the-turn
       (car
        (entity-field
         (state-entity unbounded-final 'work-attempt "work:unbounded")
         'terminal-reason))
       'context-exhausted)
(runtime-close! unbounded-runtime)

;; A request that outgrows its allowance while it is still running, with a
;; provider that can actually fold. Before the effect certificate the only node
;; ever minted closed was the verification node a request emits when it
;; finishes, so `select-fold-source` could never find a closed prefix inside a
;; live request and the cell had nothing to do but spend its corrections. Here
;; the fold runs beside the work, compacts the results already collected, and
;; the same request goes on to answer.
(define inflight-workspace (make-workspace "inflight"))
(call-with-port
    (open-file-output-port
     (string-append inflight-workspace "/big.txt")
     (file-options no-fail)
     'block
     (native-transcoder))
  (lambda (port)
    (put-string port (make-string 60000 #\x))))
(define inflight-policy
  (make-context-policy
   "context:inflight"
   200000
   1
   2
   (make-fold-limits 150000 10000 147120)))
(define inflight-reads 0)
(define inflight-adapter
  (make-callback-provider-adapter
   "provider:callback"
   "provider:callback:v1"
   "deployment:local"
   #f
   #f
   (lambda (store state provider request-bytes cancellation?)
     (let* ([provider-id (entity-id provider)]
            [fold?
             (eq? (entity-field provider 'consumer-kind) 'fold-generation)]
            [read?
             (and (not fold?)
                  (begin
                    (set! inflight-reads (+ inflight-reads 1))
                    (<= inflight-reads 3)))]
            [text
             (cond
              [fold? (string-append "summary-for:" provider-id)]
              [read? "read the big file"]
              [else "Read them all."])]
            [artifact
             (publish-artifact!
              store "text/plain; charset=utf-8" (string->utf8 text))])
       (make-provider-execution
        (entity-field provider 'adapter)
        `(terminal
          (completed
           ,(cond
             [fold? `(fold-candidate ,artifact ,(string-length text))]
             [read?
              `(tool
                ,(derived-id 'proposal provider-id)
                read-file
                1
                ,artifact
                ((path "big.txt") (max-bytes 65536)))]
             [else
              `(answer
                ,(derived-id 'message provider-id)
                ,artifact
                ())]))
          (usage
           ,(bytevector-length request-bytes)
           0 0 ,(string-length text) 0 1 (callback))))))))
(define inflight-route
  (route "route:inflight" 'coding inflight-policy '(never) inflight-adapter))
(define inflight-runtime
  (initialize-runtime
   (string-append root "/inflight.sqlite3")
   inflight-workspace
   (list inflight-route)
   inflight-adapter))
(runtime-submit!
 inflight-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:inflight"
   ,(runtime-publish-text! inflight-runtime "Read the big file three times.")
   "request:inflight"
   "work:inflight"
   "continuation:inflight"
   "provider:inflight"
   coding
   (verification-contract none)
   100000000
   50000000
   10))
(define inflight-final (drive-terminal inflight-runtime "request:inflight"))
(check 'a-request-can-now-fold-without-finishing-first
       (positive?
        (length
         (filter
          (lambda (fold) (eq? (entity-state fold) 'activated))
          (state-entities inflight-final 'fold-request))))
       #t)
;; The evidence that this is the new certificate and not the old one: a fold
;; source may now end at a tool result. Every previously closable node was the
;; verification node of a finished request.
(check 'on-a-boundary-a-tool-result-is-allowed-to-be
       (exists
        (lambda (fold)
          (and
           (eq? (entity-state fold) 'activated)
           (let ([head
                  (state-entity
                   inflight-final
                   'context-node
                   (entity-field fold 'source-head))])
             (and head
                  (eq? (entity-field head 'segment-kind) 'tool-result)))))
        (state-entities inflight-final 'fold-request))
       #t)
(check 'and-the-same-request-still-answers
       (entity-state
        (state-entity inflight-final 'work-request "request:inflight"))
       'completed)
(check 'having-run-every-tool-it-asked-for
       (length
        (filter
         (lambda (effect) (eq? (entity-state effect) 'observed))
         (state-entities inflight-final 'effect-attempt)))
       3)
(runtime-close! inflight-runtime)

;; The same in-request fold, with the round trip a summary actually costs.
;; `inflight` above cannot see this and never could: its callback returns before
;; the drive takes another step, so nothing is ever appended while a summary is
;; written and the race does not exist in-process. Against a real endpoint the
;; summary takes seconds, and the request behind it keeps going -- it takes more
;; turns and it runs the tools it has already asked for, each one a node the
;; fold has to rebase. Every in-request fold in a live audit ended
;; `rebase-bound-exceeded` this way. The two scenarios below hold a summary open
;; and watch what happens behind it: one for the tools a turn has already asked
;; for, one for the turns a cell takes while it waits.
(define (holding-adapter get-runtime appended files calls-of)
  (let ([pause (make-time 'time-duration 10000000 0)])
    (define (results)
      (length
       (filter
        (lambda (node)
          (eq? (entity-field node 'segment-kind) 'tool-result))
        (state-entities (runtime-state (get-runtime)) 'context-node))))
    ;; Hold the summary open the way a real endpoint does. Returning the moment
    ;; a result lands keeps the failing case quick -- it has already proved the
    ;; point -- and the bounded wait is what the passing case costs.
    (define (hold!)
      (let ([baseline (results)])
        (let loop ([ticks 60])
          (cond
           [(> (results) baseline) (set-car! appended #t)]
           [(zero? ticks) (void)]
           [else
            (sleep pause)
            (loop (- ticks 1))]))))
    (define (calls provider-id artifact count)
      (let loop ([index 0])
        (if (= index count)
            '()
            (cons
             `(tool
               ,(derived-id 'proposal provider-id (number->string index))
               read-file
               1
               ,artifact
               ((path ,(list-ref files index)) (max-bytes 65536)))
             (loop (+ index 1))))))
    (make-callback-provider-adapter
     "provider:callback"
     "provider:callback:v1"
     "deployment:local"
     #f
     #f
     (lambda (store state provider request-bytes cancellation?)
       (let* ([provider-id (entity-id provider)]
              [fold?
               (eq? (entity-field provider 'consumer-kind) 'fold-generation)]
              [count (if fold? 0 (calls-of state))]
              [text
               (cond
                [fold? (string-append "summary-for:" provider-id)]
                [(positive? count) "read the files"]
                [else "Read them all."])]
              [artifact
               (publish-artifact!
                store "text/plain; charset=utf-8" (string->utf8 text))])
         (when fold? (hold!))
         (make-provider-execution
          (entity-field provider 'adapter)
          `(terminal
            (completed
             ,(cond
               [fold? `(fold-candidate ,artifact ,(string-length text))]
               [(positive? count)
                `(tools ,@(calls provider-id artifact count))]
               [else
                `(answer
                  ,(derived-id 'message provider-id)
                  ,artifact
                  ())]))
            (usage
             ,(bytevector-length request-bytes)
             0 0 ,(string-length text) 0 1 (callback)))))))))

;; Wait for the request to settle and the fold with it. A request can answer
;; while its summary is still being written -- folding runs beside the work, not
;; in front of it -- so reading fold state at the request's terminal step would
;; read it mid-flight.
(define (drive-fold-terminal runtime request-id)
  (let loop ([attempts 100])
    (when (zero? attempts)
      (error 'architecture-tests
             "in-request fold never settled"
             (runtime-blockers runtime)))
    (let* ([state (runtime-state runtime)]
           [request (state-entity state 'work-request request-id)]
           [folds (state-entities state 'fold-request)])
      (if (and request
               (memq (entity-state request) '(completed failed cancelled))
               (pair? folds)
               (for-all
                (lambda (fold)
                  (memq
                   (entity-state fold)
                   '(activated rejected failed superseded)))
                folds))
          state
          (begin
            (runtime-drive-until-blocked! runtime 200)
            (runtime-wait! runtime 1000)
            (loop (- attempts 1)))))))

;; First: the tools a turn has already asked for. One tool on the opening turn,
;; three on the next. That is what a turn of parallel tool calls looks like
;; against a real endpoint, and it is the case one call per turn never produces.
;;
;; The claim this scenario made was that the fold is requested with a dispatch
;; still queued behind it, and that the queued dispatch is held so the summary
;; is not rebased over a result that lands behind it. Step 5(c) removed both
;; halves. A summary is appended now, so a result landing behind it is simply
;; not covered by it and costs nothing -- the dispatch hold went with the
;; rebase that needed it, and tools run throughout a fold. And a fold is no
;; longer requested against an open exchange at all: an append needs a
;; protocol-closed head to land on, so `select-fold-source' declines while the
;; turn is still waiting for results. The shape below is the one that used to
;; produce the race; what it now shows is that the race has nowhere to start.
(define racing-workspace (make-workspace "racing"))
(define racing-files '("a.txt" "b.txt" "c.txt" "d.txt"))
;; Distinct contents, not just distinct names: identical results compile to one
;; shared artifact, and a history of them stops growing after the first.
(for-each
 (lambda (name fill)
   (call-with-port
       (open-file-output-port
        (string-append racing-workspace "/" name)
        (file-options no-fail)
        'block
        (native-transcoder))
     (lambda (port)
       (put-string port (make-string 20000 fill)))))
 racing-files
 '(#\a #\b #\c #\d))
(define racing-policy
  (make-context-policy
   "context:racing"
   200000
   1
   2
   ;; These were chosen so the rebase bound sat between the tail the fold was
   ;; requested with and that tail plus one more result -- the bound the live
   ;; run hit. There is no rebase bound any more; the numbers are kept because
   ;; they still put this history past the trigger, which is what the scenario
   ;; needs.
   (make-fold-limits 150000 10000 147120)))
(define racing-runtime #f)
(define racing-appended (list #f))
(define racing-adapter
  (holding-adapter
   (lambda () racing-runtime)
   racing-appended
   racing-files
   ;; Counted in tools actually run, not turns taken: a turn refused for
   ;; `context-exhausted` is answered with a correction and asks again, and
   ;; counting turns would spend the reads on refusals.
   (lambda (state)
     (let ([ran (length (state-entities state 'effect-attempt))])
       (cond
        [(zero? ran) 1]
        [(< ran 4) 3]
        [else 0])))))
(define racing-route
  (route "route:racing" 'coding racing-policy '(never) racing-adapter))
(set! racing-runtime
      (initialize-runtime
       (string-append root "/racing.sqlite3")
       racing-workspace
       (list racing-route)
       racing-adapter))
(runtime-submit!
 racing-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:racing"
   ,(runtime-publish-text! racing-runtime "Read the files.")
   "request:racing"
   "work:racing"
   "continuation:racing"
   "provider:racing"
   coding
   (verification-contract none)
   100000000
   50000000
   10))
(define racing-final (drive-fold-terminal racing-runtime "request:racing"))
;; Nothing lands behind the summary here -- and not because a dispatch is held.
;; None is any more. The fold is not started until the turn's results are all
;; in and the head is closed, so there is nothing queued to land.
(check 'no-summary-is-written-against-an-open-exchange
       (car racing-appended)
       #f)
(check 'so-the-fold-that-summary-was-for-still-lands
       (exists
        (lambda (fold) (eq? (entity-state fold) 'activated))
        (state-entities racing-final 'fold-request))
       #t)
;; The request runs every tool it asked for and answers. This used to say
;; "deferred, not dropped" about a held dispatch; nothing is held here now.
(check 'and-every-tool-it-asked-for-runs
       (length
        (filter
         (lambda (effect) (eq? (entity-state effect) 'observed))
         (state-entities racing-final 'effect-attempt)))
       4)
(check 'with-the-request-none-the-wiser
       (entity-state
        (state-entity racing-final 'work-request "request:racing"))
       'completed)
(runtime-close! racing-runtime)

;; Second: the turns a cell takes while it waits. One result here is already
;; over the allowance, so every following turn is refused for
;; `context-exhausted` and spends one of the four corrections the cell is given.
;; Taking those turns during a fold spends the budget on refusals that cannot
;; succeed until the summary lands, and the cell dies of the exhaustion its own
;; fold was generating to relieve -- which is how the live audit ended.
(define burning-workspace (make-workspace "burning"))
(call-with-port
    (open-file-output-port
     (string-append burning-workspace "/big.txt")
     (file-options no-fail)
     'block
     (native-transcoder))
  (lambda (port)
    (put-string port (make-string 60000 #\x))))
(define burning-policy
  (make-context-policy
   "context:burning"
   200000
   1
   2
   (make-fold-limits 150000 10000 147120)))
(define burning-runtime #f)
(define burning-appended (list #f))
(define burning-adapter
  (holding-adapter
   (lambda () burning-runtime)
   burning-appended
   '("big.txt")
   (lambda (state)
     (if (< (length (state-entities state 'effect-attempt)) 3) 1 0))))
(define burning-route
  (route "route:burning" 'coding burning-policy '(never) burning-adapter))
(set! burning-runtime
      (initialize-runtime
       (string-append root "/burning.sqlite3")
       burning-workspace
       (list burning-route)
       burning-adapter))
(runtime-submit!
 burning-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:burning"
   ,(runtime-publish-text! burning-runtime "Read the big file three times.")
   "request:burning"
   "work:burning"
   "continuation:burning"
   "provider:burning"
   coding
   (verification-contract none)
   100000000
   50000000
   10))
(define burning-final (drive-fold-terminal burning-runtime "request:burning"))
(check 'a-cell-does-not-spend-its-corrections-waiting-for-a-fold
       (entity-state
        (state-entity burning-final 'work-request "request:burning"))
       'completed)
(check 'and-still-runs-every-tool-it-asked-for
       (length
        (filter
         (lambda (effect) (eq? (entity-state effect) 'observed))
         (state-entities burning-final 'effect-attempt)))
       3)
(runtime-close! burning-runtime)

;; The two ceilings are different numbers and the allowance is the lower one at
;; every shipped setting. A history parked between them is over the allowance,
;; so tool turns are refused, and under the policy's own fold mark, so nothing
;; schedules the compaction that would bring it back down. The driver has to
;; fold at whichever comes first.
(define spanning-workspace (make-workspace "spanning"))
(define spanning-policy
  (make-context-policy
   "context:spanning"
   200000
   1
   2
   (make-fold-limits 150000 10000 147120)))
(define spanning-adapter
  (make-callback-provider-adapter
   "provider:callback"
   "provider:callback:v1"
   "deployment:local"
   #f
   #f
   (lambda (store state provider request-bytes cancellation?)
     (let* ([provider-id (entity-id provider)]
            [fold? (eq? (entity-field provider 'consumer-kind) 'fold-generation)]
            [text
             (if fold?
                 (string-append "summary-for:" provider-id)
                 (make-string 60000 #\z))]
            [artifact
             (publish-artifact!
              store "text/plain; charset=utf-8" (string->utf8 text))])
       (make-provider-execution
        (entity-field provider 'adapter)
        `(terminal
          (completed
           ,(if fold?
                `(fold-candidate ,artifact ,(string-length text))
                `(answer
                  ,(derived-id 'message provider-id)
                  ,artifact
                  ())))
          (usage
           ,(bytevector-length request-bytes)
           0 0 ,(string-length text) 0 1 (callback))))))))
(define spanning-route
  (route "route:spanning" 'coding spanning-policy '(never) spanning-adapter))
;; 32928 of allowance under a 99488 fold mark: the band this test lives in.
(check 'the-allowance-is-the-lower-ceiling
       (<
        (route-context-allowance spanning-route)
        (context-policy-fold-trigger spanning-policy 1024))
       #t)
(define spanning-runtime
  (initialize-runtime
   (string-append root "/spanning.sqlite3")
   spanning-workspace
   (list spanning-route)
   spanning-adapter))
(define (spanning-turn! label)
  (runtime-submit!
   spanning-runtime
   (string-append "input:" label)
   `(send-message
     "scope:root"
     ,(string-append "message:" label)
     ,(runtime-publish-text! spanning-runtime (string-append "Turn " label "."))
     ,(string-append "request:" label)
     ,(string-append "work:" label)
     ,(string-append "continuation:" label)
     ,(string-append "provider:" label)
     coding
     (verification-contract none)
     100000000
     50000000
     10))
  (drive-terminal spanning-runtime (string-append "request:" label)))
;; One answer of 60000 bytes puts the path over the allowance and leaves it
;; well under the policy mark. Nothing else has to happen for a fold to be due.
(spanning-turn! "one")
(spanning-turn! "two")
;; Wait for one to land, not merely for one to stop. Under the append a
;; `superseded' fold is an ordinary outcome rather than a settled one: the
;; summary was generated while the lineage head was open -- mid-turn there is
;; nowhere to put it -- and the attempt is retried once the head closes. A loop
;; that stopped at the first terminal state would read the lineage between the
;; supersede and its retry and see no summary at all.
(define spanning-final
  (let loop ([attempts 100])
    (when (zero? attempts)
      (error 'architecture-tests
             "allowance-driven fold never settled"
             (runtime-blockers spanning-runtime)))
    (let* ([state (runtime-state spanning-runtime)]
           [folds (state-entities state 'fold-request)])
      (if (exists
           (lambda (fold)
             (memq (entity-state fold) '(activated rejected failed)))
           folds)
          state
          (begin
            (runtime-drive-until-blocked! spanning-runtime 200)
            (runtime-wait! spanning-runtime 1000)
            (loop (- attempts 1)))))))
;; More than one is expected and correct: each turn's answer puts the path back
;; over the allowance, so each is due its own compaction.
(check 'a-fold-is-due-at-the-allowance-not-the-policy-mark
       (positive? (length (state-entities spanning-final 'fold-request)))
       #t)
;; One has landed; a later one may still be generating when the loop returns,
;; which is the point of folding beside the work rather than in front of it.
;; What must not appear is a fold that was rejected or failed.
(check 'and-one-of-them-has-already-landed
       (positive?
        (length
         (filter
          (lambda (fold) (eq? (entity-state fold) 'activated))
          (state-entities spanning-final 'fold-request))))
       #t)
(check 'with-none-of-them-refused
       (filter
        (lambda (fold)
          (memq (entity-state fold) '(rejected failed)))
        (state-entities spanning-final 'fold-request))
       '())
;; And none of them thrown away for want of a landing. A summary is written
;; against a closed head and appended at whichever head is current when it
;; arrives, and the request it is relieving keeps taking turns in between --
;; so the head is routinely open by then, and taking the activation anyway
;; refuses the summary `head-not-protocol-closed', supersedes the fold, and
;; buys the identical summary a second time. `fold-activation-held?' waits for
;; the head instead. Without it this scenario supersedes one fold every run.
(check 'and-none-of-them-thrown-away-for-want-of-a-landing
       (filter
        (lambda (fold)
          (eq? (entity-field fold 'reason) 'head-not-protocol-closed))
        (state-entities spanning-final 'fold-request))
       '())
;; "Where the history was" is now a fact about the view rather than about the
;; lineage. The append leaves the folded nodes on the lineage and puts the
;; summary behind them; what the prompt carries is the summary in their place.
(check 'leaving-a-summary-where-the-history-was
       (let* ([head (state-context-head spanning-final "lineage:main")]
              [stored (context-path spanning-final "lineage:main" head)]
              [view
               (selection-summarized
                #f spanning-final "lineage:main" head #f)])
         (and
          (exists
           (lambda (node)
             (eq? (entity-field node 'segment-kind) 'summary))
           view)
          (< (length view) (length stored))))
       #t)
;; A fold still generating holds a live provider, so drain before closing.
(let loop ([attempts 100])
  (unless
      (or (zero? attempts)
          (for-all
           (lambda (fold)
             (memq (entity-state fold)
                   '(activated rejected failed superseded)))
           (state-entities (runtime-state spanning-runtime) 'fold-request)))
    (runtime-drive-until-blocked! spanning-runtime 200)
    (runtime-wait! spanning-runtime 1000)
    (loop (- attempts 1))))
(runtime-close! spanning-runtime)

;; --- promotion, end to end ----------------------------------------------
;;
;; The loop the world arc was for: a real repository, a fork onto a world the
;; session produced, an effect that runs in the fork's mount and records a
;; position, and the principal's decision that moves the session's world to
;; the fork's outcome. The mount gitdir (research/MOUNT-CAPTURE.md) is what
;; lets a fork record a world at all; without it `promote' refuses
;; `cell-recorded-no-world' and this fixture has nothing to drive.
(define promotion-workspace (make-workspace "promotion"))
(check 'the-promotion-workspace-is-a-repository
       (process-result-exit-code
        (run-argv
         "sh"
         '("-c"
           "git init -q -b main . && git config user.email t@nom.local && \
              git config user.name nom && printf 'seed\n' > seed.txt && \
              git add seed.txt && git commit -q -m seed")
         promotion-workspace 20000 65536))
       0)
;; `run-process' decides approval under the default policy, which would park
;; this fixture on a grant loop that is not what it is testing; the
;; autonomous policy is the honest way to say this fixture approves its own
;; tools.
(define promotion-adapter
  (make-scripted-provider-adapter
   "provider:promote"
   '((tool run-process
           ((program "sh")
            (argv ("-c" "printf 'session write\n' > session.txt"))
            (cwd ".")
            (network #f)
            (timeout-ms 5000)
            (output-max 4096)))
     (answer "Session process done.")
     ;; The fork runs in its own mount and writes there.
     (tool run-process
           ((program "sh")
            (argv ("-c" "printf 'fork write\n' > forked.txt"))
            (cwd ".")
            (network #f)
            (timeout-ms 5000)
            (output-max 4096)))
     (answer "Forked process done.")
     (answer "Fork answered."))))
(define promotion-store
  (create-store
   (string-append root "/promotion.sqlite3")
   "session:promotion"))
(define promotion-runtime
  (make-runtime
   promotion-store
   (list promotion-adapter)
   (make-default-verifier)
   (lambda () 1000)))
(define promotion-init
  (runtime-publish-text! promotion-runtime "Promote it."))
(runtime-submit!
 promotion-runtime
 "input:initialize"
 `(initialize
   ,promotion-workspace
   ,promotion-init
   ,(make-autonomous-policy)
   (,(make-route
      "route:promotion"
      'coding
      "provider:promote"
      (provider-adapter-identity promotion-adapter)
      "endpoint:test"
      "model:test"
      "nom-canonical-v1"
      cell-policy
      '(read-file run-process)
      4096
      '(pricing 0 0 0 0 0)
      '(never)
      1))
   ,(make-budget "budget:promotion" 10000000 'usd-micros)
   "lineage:main"
   "scope:root"))
(runtime-submit!
 promotion-runtime
 "input:promotion"
 `(send-message
   "scope:root"
   "message:promotion"
   ,(runtime-publish-text! promotion-runtime "Go.")
   "request:promotion"
   "work:promotion"
   "continuation:promotion"
   "provider:promotion"
   coding
   (verification-contract none)
   1000000
   500000
   10))
(drive-terminal promotion-runtime "request:promotion")

(define promotion-worlds
  (filter
   (lambda (world) (and world (eq? (car world) 'world)))
   (map
    (lambda (receipt) (entity-field receipt 'world))
    (state-entities (runtime-state promotion-runtime) 'receipt))))
(check 'the-session-recorded-a-world-to-fork-from
       (and (pair? promotion-worlds) #t)
       #t)
(define promotion-base (car promotion-worlds))

(define promotion-fork-point
  (let* ([state (runtime-state promotion-runtime)]
         [path
          (context-path
           state
           "lineage:main"
           (state-context-head state "lineage:main"))])
    (entity-id (car path))))

(check 'the-world-fork-was-accepted
       (submission-status
        (runtime-submit!
         promotion-runtime
         "input:promotion-fork"
         `(fork-context
           ,promotion-fork-point
           ,promotion-base
           #f
           "scope:root"
           "message:promotion-fork"
           ,(runtime-publish-text! promotion-runtime "Fork it.")
           "request:promotion-fork"
           "work:promotion-fork"
           "continuation:promotion-fork"
           "provider:promotion-fork"
           coding
           (verification-contract none)
           1000000
           500000
           10)))
       'accepted)
(drive-terminal promotion-runtime "request:promotion-fork")

;; The fork's receipt is a position in the repository, not an absence: the
;; mount is a git workspace. Without this, `promote' has no target.
(check 'the-fork-recorded-the-world-it-left
       (let* ([state (runtime-state promotion-runtime)]
              [work "work:promotion-fork"]
              [positions
               (filter
                (lambda (world)
                  (and (pair? world) (eq? (car world) 'world)))
                (map
                 (lambda (receipt) (entity-field receipt 'world))
                 (filter
                  (lambda (receipt)
                    (let ([effect
                           (state-entity
                            state
                            'effect-attempt
                            (entity-field receipt 'effect))])
                      (and effect
                           (string=? (entity-field effect 'work) work))))
                  (state-entities state 'receipt))))])
         (and (pair? positions) #t))
       #t)

(check 'the-promotion-was-accepted
       (submission-status
        (runtime-submit!
         promotion-runtime
         "input:promote"
         '(promote "work:promotion-fork" "promotion:end-to-end")))
       'accepted)

;; Drive until the promotion is decided. The `run-promotion' obligation is
;; what observes the live workspace, which is the rule the pure reducer
;; cannot check and the reason promote is not a synchronous transition.
(let loop ([attempts 100])
  (unless
      (or
       (zero? attempts)
       (let ([promotion
              (state-entity
               (runtime-state promotion-runtime)
               'promotion
               "promotion:end-to-end")])
         (and promotion
              (memq (entity-state promotion) '(landed refused)))))
    (runtime-drive-until-blocked! promotion-runtime 200)
    (runtime-wait! promotion-runtime 1000)
    (loop (- attempts 1))))

(check 'the-promotion-landed
       (entity-state
        (state-entity
         (runtime-state promotion-runtime)
         'promotion
         "promotion:end-to-end"))
       'landed)
(check 'and-the-record-names-its-world-facts
       (let ([promotion
              (state-entity
               (runtime-state promotion-runtime)
               'promotion
               "promotion:end-to-end")])
         (list
          (entity-state promotion)
          (car (entity-field promotion 'base))
          (car (entity-field promotion 'target))
          (car (entity-field promotion 'landed-world))))
       '(landed world world world))
(check 'and-the-session-workspace-holds-the-forks-write
       (process-result-exit-code
        (run-argv
         "sh"
         '("-c" "grep -qx 'fork write' forked.txt")
         promotion-workspace 5000 4096))
       0)
;; A smoke check on the applied worktree, not the base-equality boundary:
;; `session.txt' is in the fork's base, so every implementation keeps it.
;; The `session-moved' refusal is pinned in tools-tests and through the CLI.
(check 'and-keeps-the-sessions-own-write
       (process-result-exit-code
        (run-argv
         "sh"
         '("-c" "grep -qx 'session write' session.txt")
         promotion-workspace 5000 4096))
       0)
(runtime-close! promotion-runtime)

;; --- the assumption cascade, end to end ----------------------------------
;;
;; A cell forked onto an extended environment whose premise is then retracted
;; has no consistent basis for new work: when the runtime reaches its compile
;; obligation it refuses with `assumption-retracted', naming the premise and
;; the environment, rather than quietly amnesing the nodes the cascade
;; dropped. research/ASSUMPTION-AUTHORITY.md section 4.

(define premise-workspace (make-workspace "premise"))
(define premise-runtime
  (initialize-runtime
   (string-append root "/premise.sqlite3")
   premise-workspace
   (list
    (route "route:premise" 'coding
           (make-context-policy "context:premise" 131072 1 8 limits)
           '(never)))
   (callback-adapter)))

;; One base turn, so the fork has a context node to open at.
(define premise-base
  (runtime-publish-text! premise-runtime "Do the base work."))
(runtime-submit!
 premise-runtime
 "input:premise-base"
 `(send-message
   "scope:root" "message:premise-base" ,premise-base
   "request:premise-base" "work:premise-base"
   "continuation:premise-base" "provider:premise-base"
   coding (verification-contract none) 1000000 500000 10))
(drive-terminal premise-runtime "request:premise-base")
(define premise-fork-point
  (let* ([state (runtime-state premise-runtime)]
         [path
          (context-path
           state "lineage:main" (state-context-head state "lineage:main"))])
    (entity-id (car path))))

(define premise-claim
  (runtime-publish-text! premise-runtime "The API is idempotent."))
(runtime-submit!
 premise-runtime "input:premise"
 `(assume "assumption:premise" "scope:root" ,premise-claim))
(define premise-fork-prompt
  (runtime-publish-text! premise-runtime "Under the premise."))
(define premise-fork-submission
  (runtime-submit!
   premise-runtime "input:premise-fork"
   `(fork-context
     ,premise-fork-point
     #f
     (extend "assumption:premise")
     "scope:root" "message:premise-fork" ,premise-fork-prompt
     "request:premise-fork" "work:premise-fork"
     "continuation:premise-fork" "provider:premise-fork"
     coding (verification-contract none) 1000000 500000 10)))
(check 'the-premised-fork-was-accepted
       (submission-status premise-fork-submission)
       'accepted)
(define premise-environment-id
  (derived-id 'environment "environment:root" '("assumption:premise")))

;; The fork runs to completion while the premise holds, so it authors context
;; nodes under its environment -- the history a later retraction must not
;; erase.
(drive-terminal premise-runtime "request:premise-fork")
(define premise-authored-node
  (find
   (lambda (node)
     (equal? (entity-field node 'author)
             '(provider-attempt "provider:premise-fork")))
   (state-entities (runtime-state premise-runtime) 'context-node)))
(check 'a-node-authored-under-a-premise-is-fresh-while-it-holds
       (and premise-authored-node
            (provenance-stale?
             (runtime-state premise-runtime) premise-authored-node))
       #f)

;; The premise falls.
(runtime-submit!
 premise-runtime "input:premise-retract"
 `(retract "assumption:premise"
           ,(runtime-publish-text! premise-runtime "It is not.")))
(check 'and-the-node-authored-under-it-is-now-stale
       (provenance-stale? (runtime-state premise-runtime) premise-authored-node)
       #t)
;; The node is stale, not deleted: retraction governs the future.
(check 'and-that-nodes-history-stands
       (and (state-entity
             (runtime-state premise-runtime)
             'context-node (entity-id premise-authored-node))
            #t)
       #t)

;; A fresh cell naming the now-inconsistent environment refuses to compile.
(define premise-refused-submission
  (runtime-submit!
   premise-runtime "input:premise-refused"
   `(fork-context
     ,premise-fork-point
     #f
     (environment ,premise-environment-id)
     "scope:root" "message:premise-refused" ,premise-fork-prompt
     "request:premise-refused" "work:premise-refused"
     "continuation:premise-refused" "provider:premise-refused"
     coding (verification-contract none) 1000000 500000 10)))
(check 'a-second-fork-naming-the-inconsistent-environment-was-accepted
       (submission-status premise-refused-submission)
       'accepted)
(drive-terminal premise-runtime "request:premise-refused")
(check 'a-cell-under-a-retracted-premise-refuses-to-compile
       (let ([provider
              (state-entity
               (runtime-state premise-runtime)
               'provider-attempt "provider:premise-refused")])
         (list (entity-state provider)
               (entity-field provider 'outcome)))
       (list
        'failed
        `(failed
          (compile
           (assumption-retracted
            "assumption:premise" ,premise-environment-id)))))
(runtime-close! premise-runtime)

;; --- what a fold carries about files, at the seam -------------------------
;;
;; A fold candidate's artifact gains the source's read and write paths before
;; it is published, so the model reads them back with the summary. The
;; extraction and the formatting are unit-checked; this pins the join.
;; research/FOLD-FILE-OPERATIONS.md.

(define fold-files-store
  (create-store
   (string-append root "/fold-files.sqlite3")
   "session:fold-files"))
(define fold-files-limits (make-fold-limits 100000 10000 62432))
(define fold-files-policy
  (make-context-policy "context:fold-files" 131072 1 8 fold-files-limits))
(define fold-files-adapter
  (make-callback-provider-adapter
   "provider:fold-files" "provider:fold-files:v1" "deployment:local" #f #f
   (lambda (store state provider request-bytes cancellation?)
     (error 'architecture-tests "fold-files adapter must not be invoked"))))
(define fold-files-route
  (make-route
   "route:fold-files" 'coding "provider:fold-files"
   (provider-adapter-identity fold-files-adapter)
   "endpoint:test" "model:test" "openai-chat-v1"
   fold-files-policy '(read-file) 4096 '(pricing 0 0 0 0 0) '(never) 1))
(define fold-files-effect
  (make-entity 'effect-attempt "effect:fold-read" 0 'observed
               `((scope "scope:root") (work "work:fold-files")
                 (proposal "proposal:fold-files")
                 (authorization "authorization:fold-files")
                 (await "await:fold-files")
                 (execution-digest "digest:fold-files")
                 (adapter (effect-adapter "adapter:a" "i:d" "e:p" "c:x"))
                 (containment (containment-class process))
                 (footprint
                  (footprint
                   (reads ("src/a.ts"))
                   (writes ("src/b.ts"))
                   (hosts ())
                   (repositories ())))
                 (preconditions ()) (start-obligation #f)
                 (outcome (succeeded "effect:fold-read"))
                 (receipt #f) (reconciliation #f))))
(define fold-files-output
  (publish-artifact!
   fold-files-store "text/plain; charset=utf-8"
   (string->utf8 "tool output") 4096))
(define fold-files-node
  (make-context-node
   "lineage:main" #f 'tool-result fold-files-output
   '(effect-attempt "effect:fold-read") 'tool '(tool) '() 1000
   '((protocol-closed #t))))
(define fold-files-fold
  (make-entity 'fold-request "fold:files" 0 'generating
               `((scope "scope:root")
                 (lineage "lineage:main")
                 (anchor #f)
                 (nodes (,(entity-id fold-files-node)))
                 (source-head ,(entity-id fold-files-node))
                 (source-key "key")
                 (source-digest "digest")
                 (frontier (causal-frontier 1))
                 (covered-pin-digest "pins")
                 (pin-policy 1)
                 (limits ,fold-files-limits)
                 (provider "provider:fold-files")
                 (candidate #f)
                 (summary-node #f)
                 (route "route:fold-files")
                 (configuration-generation 1)
                 (attempt 0)
                 (retry-class pending)
                 (retry-after-ms #f)
                 (manual-generation #f)
                 (reason #f))))
(define fold-files-provider
  (make-entity 'provider-attempt "provider:fold-files" 0 'started
               `((scope "scope:root") (consumer-kind fold-generation)
                 (consumer-id "fold:files")
                 (route "route:fold-files")
                 (adapter
                  (provider-adapter "provider:fold-files" "i:1" "d:1" "c:1"))
                 (model "model:test") (request-artifact #f) (context-head #f)
                 (prefix-key #f) (reservation #f) (next selected)
                 (outcome #f) (usage #f) (start-obligation #f)
                 (terminal-event #f))))
(define fold-files-base (make-empty-state "session:fold-files"))
(define fold-files-state
  (apply-batch
   fold-files-base
   (materialize-transition
    fold-files-base
    "input:fold-files"
    (make-transition
     '(fold-files-fixtures)
     (list
      `(entity-created ,fold-files-route)
      `(entity-created ,fold-files-effect)
      `(entity-created ,fold-files-node)
      `(entity-created ,fold-files-fold)
      `(entity-created ,fold-files-provider))
     '()))))
(define fold-files-summary
  (publish-artifact!
   fold-files-store "text/plain; charset=utf-8"
   (string->utf8 "A summary.") 4096))
(define fold-files-augmented
  (augment-fold-candidate
   fold-files-store
   fold-files-state
   fold-files-provider
   `(fold-candidate
     ,fold-files-summary ,(artifact-ref-length fold-files-summary))))
(define fold-files-augmented-artifact (list-ref fold-files-augmented 1))
(define fold-files-augmented-estimate (list-ref fold-files-augmented 2))
(define fold-files-text
  (utf8->string
   (read-artifact fold-files-store fold-files-augmented-artifact)))
(check 'a-fold-candidates-artifact-carries-the-file-lists
       (list
        (contains? fold-files-text "<read-files>\nsrc/a.ts\n</read-files>")
        (contains?
         fold-files-text "<modified-files>\nsrc/b.ts\n</modified-files>"))
       (list #t #t))
;; The estimate tracks the appended artifact, which is what activation checks
;; it against.
(check 'and-the-estimate-is-the-appended-length
       fold-files-augmented-estimate
       (artifact-ref-length fold-files-augmented-artifact))

;; The same thing through the live decode path, which is where the append
;; actually happens: a deleted call site would leave the seam test green.
(define fold-files-response
  (string->utf8
   (string-append
    "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":null,"
    "\"tool_calls\":[{\"id\":\"call:fold\",\"type\":\"function\","
    "\"function\":{\"name\":\"nom_fold\","
    "\"arguments\":\"{\\\"summary\\\":\\\"A summary.\\\","
    "\\\"token_estimate\\\":10}\"}}]}}],"
    "\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1,"
    "\"total_tokens\":2}}")))
(define fold-files-live-candidate
  (list-ref
   (list-ref
    (provider-execution-action
     (openai-response-execution!
      fold-files-store fold-files-state fold-files-provider
      200 fold-files-response 1 100000))
    1)
   1))
(define fold-files-live-artifact (list-ref fold-files-live-candidate 1))
(define fold-files-live-estimate (list-ref fold-files-live-candidate 2))
(define fold-files-live-text
  (utf8->string
   (read-artifact fold-files-store fold-files-live-artifact)))
(check 'a-live-fold-candidates-artifact-carries-the-file-lists
       (list
        (contains? fold-files-live-text "<read-files>\nsrc/a.ts\n</read-files>")
        (contains?
         fold-files-live-text "<modified-files>\nsrc/b.ts\n</modified-files>"))
       (list #t #t))
(check 'and-the-live-estimate-is-the-appended-length
       fold-files-live-estimate
       (artifact-ref-length fold-files-live-artifact))

(printf "PASS architecture: ~d checks\n" checks)
