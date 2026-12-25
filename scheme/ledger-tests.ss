#!r6rs
(import (chezscheme)
        (nom base)
        (nom context)
        (nom domain)
        (nom ledger)
        (nom policy)
        (nom provider)
        (nom runtime)
        (nom store)
        (nom trajectory))

;; The ledger is the third of A10's three failures. `verification` was stated
;; in `entity-schemas` all along; `(nom trajectory)` stopped it being
;; unprojected; this suite covers it being unaggregated and unused.
;;
;; The population is built to contain the three answers that matter and to be
;; able to tell them apart: a contract that passes, a contract that fails, and
;; no contract at all. The third is the one this suite exists for.

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'ledger-tests "check failed" name actual 'expected expected)))

(define (substring-index text needle)
  (let ([n (string-length needle)] [h (string-length text)])
    (let loop ([i 0])
      (cond
       [(> (+ i n) h) #f]
       [(string=? (substring text i (+ i n)) needle) i]
       [else (loop (+ i 1))]))))

(define arguments (command-line))
(define database (cadr arguments))
(define workspace-root (caddr arguments))
(mkdir workspace-root)

(define policy (make-default-policy))
(define context-policy
  (make-context-policy
   "context:default" 32768 1 2 (make-fold-limits 19000 10000 3000)))

;; --- a driven session, parameterised by its contract ------------------------

(define (drive-session! session-id contract)
  (let* ([workspace (string-append workspace-root "/" session-id)]
         [store (create-store database session-id)]
         [init (publish-artifact!
                store "text/plain; charset=utf-8"
                (string->utf8 "You are a careful coding assistant."))]
         [adapter (make-scripted-provider-adapter
                   "provider:fake" '((answer "Done.")))]
         [route (make-route
                 "route:coding" 'coding "provider:fake"
                 (provider-adapter-identity adapter)
                 "endpoint:test" "model:test" "nom-canonical-v1"
                 context-policy '(read-file) 2048
                 '(pricing 1000 100 1250 2000 10) '(never) 1)]
         [runtime (make-runtime store (list adapter)
                                (make-default-verifier) (lambda () 1000))])
    (mkdir workspace)
    (check (string->symbol (string-append session-id "-initialize"))
           (submission-status
            (runtime-submit!
             runtime "input:initialize"
             `(initialize ,workspace ,init ,policy (,route)
                          ,(make-budget "budget:session" 10000000 'usd-micros)
                          "lineage:main" "scope:root")))
           'accepted)
    (check (string->symbol (string-append session-id "-message"))
           (submission-status
            (runtime-submit!
             runtime "input:message"
             `(send-message
               "scope:root" "message:user"
               ,(runtime-publish-text! runtime "Do the thing.")
               "request:root" "work:root" "continuation:root"
               "provider:root" coding ,contract
               1000000 500000 10)))
           'accepted)
    (let loop ([remaining 60])
      (when (zero? remaining)
        (error 'ledger-tests "drive bound exhausted" session-id))
      (let ([request (state-entity (runtime-state runtime)
                                   'work-request "request:root")])
        (unless (and request
                     (memq (entity-state request)
                           '(completed failed cancelled)))
          (runtime-drive-until-blocked! runtime 200)
          (runtime-wait! runtime 1000)
          (loop (- remaining 1)))))
    (let ([trajectory (trajectory-of (runtime-state runtime))]
          [batches (store-batches store)])
      (close-store! store)
      (list trajectory batches))))

;; A session that was initialized and never asked for anything. It is part of
;; the population -- it exists, it can hold cost -- and it contributes no task.
(define (idle-session! session-id)
  (let* ([workspace (string-append workspace-root "/" session-id)]
         [store (create-store database session-id)]
         [init (publish-artifact!
                store "text/plain; charset=utf-8"
                (string->utf8 "You are a careful coding assistant."))]
         [adapter (make-scripted-provider-adapter
                   "provider:fake" '((answer "Done.")))]
         [route (make-route
                 "route:coding" 'coding "provider:fake"
                 (provider-adapter-identity adapter)
                 "endpoint:test" "model:test" "nom-canonical-v1"
                 context-policy '(read-file) 2048
                 '(pricing 1000 100 1250 2000 10) '(never) 1)]
         [runtime (make-runtime store (list adapter)
                                (make-default-verifier) (lambda () 1000))])
    (mkdir workspace)
    (runtime-submit!
     runtime "input:initialize"
     `(initialize ,workspace ,init ,policy (,route)
                  ,(make-budget "budget:session" 10000000 'usd-micros)
                  "lineage:main" "scope:root"))
    (let ([trajectory (trajectory-of (runtime-state runtime))])
      (close-store! store)
      trajectory)))

(define passing-run
  (drive-session!
   "session:a-passing"
   '(verification-contract (argv "sh" ("-c" "true") "." 2000 4096))))
(define failing-run
  (drive-session!
   "session:b-failing"
   '(verification-contract (argv "sh" ("-c" "false") "." 2000 4096))))
;; The session with no contract. Nothing about this run is unusual -- it is how
;; nom is used by default.
(define uncontracted-run
  (drive-session! "session:c-uncontracted" '(verification-contract none)))

(define passing (car passing-run))
(define failing (car failing-run))
(define uncontracted (car uncontracted-run))

;; A verdict in flight. The trajectory is a pure function of `state`, so a
;; state with a verification still pending is reached by replaying a prefix of
;; the log rather than by racing the driver -- deterministic, and it needs no
;; timing at all.
(define (first-pending-prefix session-id batches)
  (let loop ([n 1])
    (if (> n (length batches))
        (error 'ledger-tests "no prefix left a verification pending" session-id)
        (let* ([state (replay-batches session-id
                                      (list-head batches n))]
               [verification
                (find
                 (lambda (v) (memq (entity-state v) '(pending running)))
                 (state-entities state 'verification))])
          (if verification state (loop (+ n 1)))))))

(define in-flight
  (trajectory-of
   (first-pending-prefix "session:b-failing" (cadr failing-run))))

;; ---------------------------------------------------------------------------
;; The hazard, stated as a fact about the store before it is stated as a fact
;; about the ledger

;; This is what the projection has to survive. An uncontracted request rests in
;; `passed`, because that is what the default verifier records, and the only
;; thing distinguishing it from a real success is the reason.
(define uncontracted-verdicts
  (cadr (assq 'verdicts (trajectory-outcome uncontracted))))
(check 'an-uncontracted-request-still-produces-a-verification
       (length uncontracted-verdicts) 1)
(check 'and-that-verification-says-passed
       (caddr (car uncontracted-verdicts))
       'passed)
(check 'only-the-reason-distinguishes-it
       (cadddr (car uncontracted-verdicts))
       'explicitly-disabled)
;; The reason the ledger consults is a named, auditable list.
(check 'the-unjudged-reasons-are-pinned
       ledger-unjudged-reasons
       '(explicitly-disabled))

;; ---------------------------------------------------------------------------
;; The fold

(define ledger (ledger-of (list failing uncontracted passing)))

;; ---------------------------------------------------------------------------
;; The two classes the main population does not reach

;; A verification that exists and has not judged anything yet. It is neither a
;; pass nor a failure, and calling it either would be inventing a result: the
;; run is still going.
(define in-flight-ledger (ledger-of (list in-flight)))
(define in-flight-task (car (ledger-tasks in-flight-ledger)))
(check 'a-pending-verdict-is-inconclusive
       (task-verdict in-flight-task) 'inconclusive)
(check 'an-inconclusive-task-is-not-judged
       (cadr (assq 'judged (ledger-tally in-flight-ledger)))
       0)
(check 'an-inconclusive-task-is-not-a-failure
       (cadr (assq 'failed (ledger-tally in-flight-ledger)))
       0)
;; ...and the same request, once its verification lands, is a failure. Without
;; this the check above would pass on a classifier that answered
;; `inconclusive` unconditionally.
(check 'the-same-request-settles-to-failed
       (task-verdict (car (ledger-tasks (ledger-of (list failing)))))
       'failed)

;; A session that was initialized and never asked for anything. It contributes
;; no task, and the header says how many such sessions the ledger is silent
;; about -- otherwise a reader comparing 3 tasks against 4 sessions has to
;; guess where the fourth went.
;; Named to sort *first* while being created *last*, so the enumeration check
;; below can tell the ORDER BY from insertion order. With an id that sorted
;; last as well, the two orders coincide and the check proves nothing.
(define idle (idle-session! "session:0-idle"))
(define with-idle (ledger-of (list passing failing uncontracted idle)))
(check 'an-idle-session-contributes-no-task
       (length (ledger-tasks with-idle))
       3)
(check 'an-idle-session-is-still-in-the-population
       (length (ledger-sessions with-idle))
       4)
;; It sorts first, and it was handed to `ledger-of` last.
(check 'the-idle-session-sorts-into-place
       (car (ledger-sessions with-idle))
       "session:0-idle")
(check 'the-header-counts-it-as-taskless
       (caddr (list-ref (ledger->datum with-idle) 2))
       '(taskless 1))

;; Handed in arrival order, reported in a stable one. An aggregate whose bytes
;; depend on the order sessions happened to be enumerated is not comparable
;; between two runs, let alone two machines.
(check 'sessions-are-ordered
       (ledger-sessions ledger)
       '("session:a-passing" "session:b-failing" "session:c-uncontracted"))
;; The emitted header counts sessions rather than listing them. The list grows
;; with the store and would be repeated on every page, which is the unbounded
;; whole-population section the trajectory was reviewed for. Each task row
;; names its own session, so nothing a reader needs is lost.
(check 'the-header-counts-sessions
       (cadr (list-ref (ledger->datum ledger) 2))
       3)
(check 'the-header-does-not-enumerate-sessions
       (let ([header (list-ref (ledger->datum ledger) 2)])
         (find string? (cdr header)))
       #f)
(check 'the-header-counts-taskless-sessions
       (caddr (list-ref (ledger->datum ledger) 2))
       '(taskless 0))
(check 'every-session-contributed-one-task
       (length (ledger-tasks ledger))
       3)
(check 'tasks-are-ordered
       (map task-session (ledger-tasks ledger))
       '("session:a-passing" "session:b-failing" "session:c-uncontracted"))

(define (task-for session)
  (find (lambda (t) (string=? (task-session t) session)) (ledger-tasks ledger)))

(check 'the-passing-task-passed
       (task-verdict (task-for "session:a-passing")) 'passed)
(check 'the-failing-task-failed
       (task-verdict (task-for "session:b-failing")) 'failed)
;; The whole point.
(check 'the-uncontracted-task-is-unjudged
       (task-verdict (task-for "session:c-uncontracted")) 'unjudged)
(check 'the-uncontracted-task-kept-its-reason
       (task-verdict-reason (task-for "session:c-uncontracted"))
       'explicitly-disabled)
;; ...and it is unjudged without being confused for a failure. The request
;; itself completed, which is correct and is reported separately.
(check 'the-uncontracted-request-completed
       (task-state (task-for "session:c-uncontracted")) 'completed)
;; Cost without the ceiling it was measured against is a number with no scale.
;; The ceiling is part of what the caller specified and cannot be inferred.
(check 'a-task-carries-its-budget-ceiling
       (task-budget-ceiling (task-for "session:a-passing"))
       1000000)
(check 'a-task-costs-no-more-than-its-ceiling
       (map (lambda (t) (<= (task-settled-micros t) (task-budget-ceiling t)))
            (ledger-tasks ledger))
       '(#t #t #t))
(check 'the-failing-request-did-not
       (task-state (task-for "session:b-failing")) 'failed)

;; ---------------------------------------------------------------------------
;; The tally, and its denominator

(define tally (ledger-tally ledger))
(define (count name) (cadr (assq name tally)))

(check 'tally-counts-every-task (count 'tasks) 3)
(check 'tally-counts-passed (count 'passed) 1)
(check 'tally-counts-failed (count 'failed) 1)
(check 'tally-counts-unjudged (count 'unjudged) 1)
(check 'tally-counts-inconclusive (count 'inconclusive) 0)
;; The classes partition the population: every task lands in exactly one, so
;; the four counts sum to the total. A task double-counted or dropped by the
;; classifier fails here rather than quietly skewing a rate.
(check 'the-classes-partition-the-tasks
       (fold-left + 0 (map (lambda (class) (count class))
                           ledger-verdict-classes))
       (count 'tasks))
;; The denominator is published, so no rate can be quoted without it. Here it
;; is 2 of 3 -- a naive aggregate reading `entity-state` alone would report 2
;; passed of 3, a 67% success rate on a population where one third was never
;; checked at all.
(check 'judged-excludes-the-unjudged (count 'judged) 2)
(check 'judged-is-passed-plus-failed
       (count 'judged)
       (+ (count 'passed) (count 'failed)))
(check 'judged-is-not-the-population
       (= (count 'judged) (count 'tasks))
       #f)

;; Resting states are tallied alongside, because "completed" and "correct" are
;; different claims and the ledger reports both rather than conflating them.
(define states (cadr (assq 'states tally)))
(check 'states-are-tallied
       states
       '((completed 2) (failed 1)))

;; ---------------------------------------------------------------------------
;; Cost

(define cost (ledger-cost ledger))
(define (money name) (cadr (assq name cost)))

(check 'cost-sums-the-population
       (money 'reserved-micros)
       (fold-left
        (lambda (total t)
          (+ total (cadr (assq 'reserved-micros (trajectory-cost t)))))
        0
        (list passing failing uncontracted)))
(check 'cost-is-positive (> (money 'settled-micros) 0) #t)
(check 'usage-records-are-counted (> (money 'usage-records) 0) #t)
(check 'latency-is-an-integer (integer? (money 'provider-latency-ms)) #t)

;; The per-task attribution plus the unattributed remainder is the whole bill.
;; This is the invariant `(nom trajectory)`'s `cost-of` promises and it has to
;; survive the fold across sessions, or per-task cost is not comparable with
;; the total it is a share of.
(define unattributed (cdr (assq 'unattributed-micros cost)))
(check 'attribution-sums-to-the-total-reserved
       (+ (fold-left (lambda (t task) (+ t (task-reserved-micros task)))
                     0 (ledger-tasks ledger))
          (car unattributed))
       (money 'reserved-micros))
(check 'attribution-sums-to-the-total-settled
       (+ (fold-left (lambda (t task) (+ t (task-settled-micros task)))
                     0 (ledger-tasks ledger))
          (cadr unattributed))
       (money 'settled-micros))
;; Non-vacuous: money actually reached the task rows.
(check 'tasks-carry-cost
       (> (fold-left (lambda (t task) (+ t (task-settled-micros task)))
                     0 (ledger-tasks ledger))
          0)
       #t)

;; ---------------------------------------------------------------------------
;; It is a projection

(check 'the-ledger-is-canonical (canonical-datum? (ledger->datum ledger)) #t)
(check 'the-ledger-is-pure
       (equal? (ledger->datum (ledger-of (list passing failing uncontracted)))
               (ledger->datum (ledger-of (list uncontracted failing passing))))
       #t)
(check 'an-empty-population-is-a-ledger
       (canonical-datum? (ledger->datum (ledger-of '())))
       #t)
(check 'an-empty-population-has-no-tasks
       (cadr (assq 'tasks (ledger-tally (ledger-of '()))))
       0)
(check 'a-non-trajectory-is-refused
       (guard [condition (else (condition-message condition))]
         (ledger-of (list 'not-a-trajectory))
         'accepted)
       "expected trajectory")

;; ---------------------------------------------------------------------------
;; Paging

(define (window-of datum) (list-ref datum 3))
(define (rows-of datum) (list-ref datum 4))
(define (tally-of datum) (list-ref datum 5))

(define page-one (ledger->datum ledger))
(check 'a-complete-page-carries-every-task (length (rows-of page-one)) 3)
(check 'a-complete-page-has-no-resume-cursor
       (list-ref (window-of page-one) 4)
       #f)
(check 'a-window-reports-its-cursor (cadr (window-of page-one)) 0)
(check 'a-window-reports-what-it-kept
       (caddr (window-of page-one))
       (length (rows-of page-one)))
;; `dropped` is how a reader knows where in the population this page sits. On
;; the first page it is 0; on a later page it is every row the cursor skipped,
;; and a page that under-reports it describes a fragment as if it were the
;; start.
(check 'the-first-page-drops-nothing (cadddr (window-of page-one)) 0)

(define tiny (ledger->datum ledger 0 1))
(check 'a-tiny-budget-keeps-exactly-one-row (length (rows-of tiny)) 1)
(check 'a-tiny-page-reports-a-resume-cursor
       (list-ref (window-of tiny) 4)
       1)
;; Walking the cursor visits every task exactly once, in order.
(check 'paging-visits-every-task-exactly-once
       (let loop ([after 0] [seen '()] [guard 0])
         (when (> guard 100) (error 'ledger-tests "page walk did not terminate"))
         (let* ([page (ledger->datum ledger after 1)]
                [ids (map (lambda (row) (cadr (assq 'request row)))
                          (rows-of page))]
                [next (list-ref (window-of page) 4)])
           (if next
               (loop next (append seen ids) (+ guard 1))
               (append seen ids))))
       '("request:root" "request:root" "request:root"))
;; The tally stays whole-population on every page. A summary recomputed over a
;; window reads as a complete result and describes a fragment, which is the one
;; way an aggregate can lie.
(check 'a-page-reports-the-whole-tally (tally-of tiny) tally)
(check 'a-cursor-past-the-end-yields-no-rows
       (rows-of (ledger->datum ledger 1000))
       '())
(check 'a-cursor-past-the-end-drops-everything-before
       (cadddr (window-of (ledger->datum ledger 1000)))
       3)
(check 'a-later-page-reports-what-it-skipped
       (cadddr (window-of (ledger->datum ledger 2 1)))
       2)
(check 'a-cursor-past-the-end-still-reports-the-tally
       (tally-of (ledger->datum ledger 1000))
       tally)
(check 'a-zero-budget-is-refused
       (guard [condition (else (condition-message condition))]
         (ledger->datum ledger 0 0)
         'accepted)
       "invalid page budget")

;; ---------------------------------------------------------------------------
;; Enumeration

;; The one read that spans sessions. Ids only, ordered, with no state.
;; `session:0-idle` was created last and appears first. That is the whole
;; point of the name: under insertion order it would be last, so this single
;; expectation distinguishes the two orderings.
(check 'the-store-enumerates-its-sessions
       (map car (store-sessions database))
       '("session:0-idle" "session:a-passing" "session:b-failing"
         "session:c-uncontracted"))
(check 'enumeration-reports-head-sequences
       (map (lambda (row) (> (caddr row) 0)) (store-sessions database))
       '(#t #t #t #t))

;; ---------------------------------------------------------------------------
;; The horizon (ARCHITECTURE.md 2a, the `v` obligation)

(check 'the-horizon-is-substantive
       (> (string-length ledger-verdict-horizon) 400) #t)
(check 'the-horizon-names-its-classes
       (and (substring-index ledger-verdict-horizon "(1)")
            (substring-index ledger-verdict-horizon "(2)")
            (substring-index ledger-verdict-horizon "(3)")
            (substring-index ledger-verdict-horizon "(4)")
            #t)
       #t)
;; The tripwire. If this fails the vocabulary grew: reread the horizon and
;; decide what the new class made sayable before updating this number.
(check 'the-classes-are-four (length ledger-verdict-classes) 4)

(printf "PASS ledger: ~d checks\n" checks)
