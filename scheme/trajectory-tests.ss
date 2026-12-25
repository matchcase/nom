#!r6rs
(import (chezscheme)
        (nom base)
        (nom context)
        (nom domain)
        (nom policy)
        (nom provider)
        (nom runtime)
        (nom store)
        (nom trajectory))

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'trajectory-tests "check failed" name actual 'expected expected)))

(define arguments (command-line))
(define database (cadr arguments))
(define workspace (caddr arguments))
(mkdir workspace)

(define store (create-store database "session:trajectory"))
(define init
  (publish-artifact!
   store "text/plain; charset=utf-8"
   (string->utf8 "You are a careful coding assistant.")))
(define content
  (publish-artifact!
   store "text/plain; charset=utf-8"
   (string->utf8 "written by nom\n")))

(define context-policy
  (make-context-policy
   "context:default" 32768 1 2 (make-fold-limits 19000 10000 3000)))
(define policy (make-default-policy))
(define budget (make-budget "budget:trajectory" 10000000 'usd-micros))

;; The script produces a fault and then a success in one session: the first
;; write is denied at the approval gate, the corrective turn writes elsewhere
;; and is granted, and the third turn answers. A trajectory that cannot show
;; both is not showing an outcome. A denial is the right fault to test with,
;; because it is the case where nothing malfunctioned -- the authority model
;; worked exactly as designed -- and the trajectory must still record it.
(define adapter
  (make-scripted-provider-adapter
   "provider:fake"
   `((tool
      write-file
      ((path "draft.txt")
       (content ,content)
       (expected (absent))
       (max-bytes 1000)))
     (tool
      write-file
      ((path "result.txt")
       (content ,content)
       (expected (absent))
       (max-bytes 1000)))
     (answer "The file was written."))))

(define route
  (make-route
   "route:coding" 'coding "provider:fake"
   (provider-adapter-identity adapter)
   "endpoint:test" "model:test" "nom-canonical-v1"
   context-policy
   '(read-file list-files write-file apply-patch run-process git-status)
   2048
   '(pricing 1000 100 1250 2000 10)
   '(never) 1))

(define runtime
  (make-runtime store (list adapter) (make-default-verifier) (lambda () 1000)))

;; ---------------------------------------------------------------------------
;; The vocabulary publishes its horizon (ARCHITECTURE.md 2a, the `v' obligation)

(check 'horizon-is-published (> (string-length step-kind-horizon) 0) #t)
(check 'fault-states-are-step-kinds
       (filter
        (lambda (entry) (not (memq (car entry) trajectory-step-kinds)))
        trajectory-fault-states)
       '())
(check 'settled-states-are-step-kinds
       (filter
        (lambda (entry) (not (memq (car entry) trajectory-step-kinds)))
        trajectory-settled-states)
       '())
;; No state may be both a fault and a resting success for the same kind.
(check 'fault-and-settled-are-disjoint
       (filter
        (lambda (kind)
          (let ([faults (assq kind trajectory-fault-states)]
                [settled (assq kind trajectory-settled-states)])
            (and faults settled
                 (pair? (filter (lambda (s) (memq s (cdr settled)))
                                (cdr faults))))))
        trajectory-step-kinds)
       '())

;; ---------------------------------------------------------------------------
;; An empty store already projects

(define empty (trajectory-of (runtime-state runtime)))
(check 'empty-has-no-steps (trajectory-steps empty) '())
(check 'empty-has-no-faults (trajectory-faults empty) '())
(check 'empty-session (trajectory-session empty) "session:trajectory")

;; ---------------------------------------------------------------------------
;; Drive a session to completion

(check 'initialize
       (submission-status
        (runtime-submit!
         runtime "input:initialize"
         `(initialize
           ,workspace ,init ,policy (,route) ,budget
           "lineage:main" "scope:root")))
       'accepted)

(define user (runtime-publish-text! runtime "Create result.txt."))
(check 'message
       (submission-status
        (runtime-submit!
         runtime "input:message"
         `(send-message
           "scope:root" "message:user" ,user
           "request:root" "work:root" "continuation:root" "provider:root"
           coding
           (verification-contract (argv "sh" ("-c" "true") "." 2000 4096))
           1000000 500000 10)))
       'accepted)

(define (drive-until predicate maximum)
  (let loop ([remaining maximum])
    (when (zero? remaining)
      (error 'trajectory-tests "drive bound exhausted"
             (runtime-blockers runtime)))
    (if (predicate (runtime-state runtime))
        (runtime-state runtime)
        (begin
          (runtime-drive-until-blocked! runtime 200)
          (unless (predicate (runtime-state runtime))
            (runtime-wait! runtime 1000))
          (loop (- remaining 1))))))

(define (waiting-approval state)
  (find
   (lambda (approval) (eq? (entity-state approval) 'waiting))
   (state-entities state 'approval)))

(define (request-settled? state)
  (let ([request (state-entity state 'work-request "request:root")])
    (and request
         (memq (entity-state request) '(completed failed cancelled))
         #t)))

;; Deny the first write, grant the second.
(define (decide! label decision)
  (drive-until (lambda (state) (and (waiting-approval state) #t)) 30)
  (let ([approval (waiting-approval (runtime-state runtime))])
    (check label
           (submission-status
            (runtime-submit!
             runtime
             (string-append "input:" (symbol->string label))
             (if (eq? decision 'deny)
                 `(deny ,(entity-id approval) not-this-path)
                 `(grant ,(entity-id approval)
                         ,(entity-field approval 'execution-digest)))))
           'accepted)
    approval))

(define denied-approval (decide! 'deny 'deny))
(define granted-approval (decide! 'grant 'grant))

(define final (drive-until request-settled? 60))
(define trajectory (trajectory-of final))

;; ---------------------------------------------------------------------------
;; It is a pure projection: same state in, identical datum out

;; It has to survive `emit`. A projection a shell cannot receive is an internal
;; record, not an evaluable object, and the CLI refuses any result that is not a
;; canonical datum.
(check 'datum-is-canonical
       (canonical-datum? (trajectory->datum trajectory))
       #t)

(check 'projection-is-pure
       (equal? (trajectory->datum (trajectory-of final))
               (trajectory->datum (trajectory-of final)))
       #t)

;; ...and it survives the round trip through the log, which is the property
;; that makes it usable as evidence: a trajectory read from a replayed store is
;; the trajectory that ran.
(define replayed (replay-batches "session:trajectory" (store-batches store)))
(check 'projection-survives-replay
       (equal? (trajectory->datum (trajectory-of replayed))
               (trajectory->datum trajectory))
       #t)

;; ---------------------------------------------------------------------------
;; Causal order

(define sequences (map step-sequence (trajectory-steps trajectory)))
(check 'steps-are-in-causal-order
       (equal? sequences (list-sort < sequences))
       #t)
;; `list-sort` is a sort, not a dedupe, so comparing lengths across it was
;; `(= n n)` -- it passed for any input, including two steps sharing a
;; sequence. Count the adjacent repeats in the sorted list instead.
(check 'step-sequences-are-distinct
       (let loop ([rest (list-sort < sequences)] [repeats 0])
         (cond
          [(or (null? rest) (null? (cdr rest))) repeats]
          [(= (car rest) (cadr rest)) (loop (cdr rest) (+ repeats 1))]
          [else (loop (cdr rest) repeats)]))
       0)
(check 'every-step-history-starts-at-creation
       (filter
        (lambda (s)
          (not (equal? (car (car (step-history s))) (step-sequence s))))
        (trajectory-steps trajectory))
       '())
(check 'every-step-history-ends-at-current-state
       (filter
        (lambda (s)
          (not (eq? (cadr (car (reverse (step-history s)))) (step-state s))))
        (trajectory-steps trajectory))
       '())
(check 'no-step-outside-the-vocabulary
       (filter
        (lambda (s) (not (memq (step-kind s) trajectory-step-kinds)))
        (trajectory-steps trajectory))
       '())

;; ---------------------------------------------------------------------------
;; The three parts of an outcome

(define (part name datum) (cadr (assq name datum)))

(define specification (trajectory-specification trajectory))
(check 'specification-carries-workspace (part 'workspace specification) workspace)
(check 'specification-carries-init (equal? (part 'init-artifact specification) init) #t)
(check 'specification-names-one-goal (length (part 'goals specification)) 1)
(check 'specification-goal-is-the-message
       (equal? (cadr (car (part 'goals specification))) user)
       #t)
(check 'specification-carries-the-contract
       (car (caddr (car (part 'goals specification))))
       'verification-contract)

(define outcome (trajectory-outcome trajectory))
(check 'request-completed
       (cadr (car (part 'requests outcome)))
       'completed)
(check 'outcome-records-artifacts (> (length (part 'artifacts outcome)) 0) #t)
(check 'nothing-left-in-flight (part 'in-flight outcome) 0)
(check 'something-settled (> (part 'settled outcome) 0) #t)

;; The refused escape is present as a fault, and it is a proposal.
(define faults (trajectory-faults trajectory))
(check 'the-refusal-is-recorded (> (length faults) 0) #t)
(check 'the-refusal-is-a-denied-approval
       (and (find (lambda (f) (and (eq? (cadr f) 'approval)
                                   (eq? (cadddr f) 'denied)))
                  faults)
            #t)
       #t)
;; The denial lands on the approval; the proposal it guarded comes to rest in
;; `rejected'. Both belong in the faults, and the proposal -- created first --
;; must come first, because a reader following the trajectory needs the act
;; before the decision about it.
(check 'the-refusal-rejected-its-proposal
       (and (find (lambda (f) (and (eq? (cadr f) 'proposal)
                                   (eq? (cadddr f) 'rejected)))
                  faults)
            #t)
       #t)
(check 'the-proposal-precedes-its-approval
       (< (car (find (lambda (f) (eq? (cadr f) 'proposal)) faults))
          (car (find (lambda (f) (eq? (cadr f) 'approval)) faults)))
       #t)
(check 'the-denied-file-was-not-written
       (file-exists? (string-append workspace "/draft.txt"))
       #f)
(check 'the-granted-file-was-written
       (file-exists? (string-append workspace "/result.txt"))
       #t)
(check 'faults-are-in-causal-order
       (let ([fault-sequences (map car faults)])
         (equal? fault-sequences (list-sort < fault-sequences)))
       #t)
(check 'faults-agree-with-the-steps
       (equal?
        (map car faults)
        (map step-sequence (filter step-fault? (trajectory-steps trajectory))))
       #t)
;; A refusal is not a failure of the run. The work still completed.
(check 'a-fault-is-evidence-not-a-verdict
       (cadr (car (part 'requests outcome)))
       'completed)

;; ---------------------------------------------------------------------------
;; Cost

(define cost (trajectory-cost trajectory))
(check 'cost-reserves (> (part 'reserved-micros cost) 0) #t)
(check 'cost-settles (> (part 'settled-micros cost) 0) #t)
(check 'nothing-unsettled (part 'unsettled cost) 0)

;; The attribution has to add up. `by-request' divides money between the
;; work-requests that incurred it and `unattributed' holds the rest, so the two
;; together are the whole bill -- a row silently dropped, or double-counted by
;; a grouping bug, shows up here as a mismatch against the totals that were
;; summed independently.
(define by-request (part 'by-request cost))
;; Without this the two sum checks below pass vacuously: an attribution that
;; found nothing puts the whole bill in `unattributed', and both sides match.
(check 'attribution-is-not-empty (> (length by-request) 0) #t)
(check 'attribution-names-the-request (map car by-request) '("request:root"))
(define unattributed (cdr (assq 'unattributed-micros cost)))
(check 'attribution-sums-to-reserved
       (+ (fold-left (lambda (t row) (+ t (cadr row))) 0 by-request)
          (car unattributed))
       (part 'reserved-micros cost))
(check 'attribution-sums-to-settled
       (+ (fold-left (lambda (t row) (+ t (caddr row))) 0 by-request)
          (cadr unattributed))
       (part 'settled-micros cost))
;; Ordered by request id, so the bytes do not depend on store iteration order.
(check 'attribution-is-ordered
       (let ([ids (map car by-request)])
         (equal? ids (list-sort string<? ids)))
       #t)
;; One row per request, not one per reservation.
(check 'attribution-groups
       (let loop ([ids (map car by-request)] [seen '()])
         (cond
          [(null? ids) 'no-duplicates]
          [(member (car ids) seen) (car ids)]
          [else (loop (cdr ids) (cons (car ids) seen))]))
       'no-duplicates)
;; This session ran provider calls, so it has usage records; latency is
;; provider time and may legitimately be 0 against a scripted adapter, but the
;; field must be an integer rather than absent or #f.
(check 'usage-records-counted (> (part 'usage-records cost) 0) #t)
(check 'latency-is-a-number (integer? (part 'provider-latency-ms cost)) #t)
(check 'latency-is-not-negative (>= (part 'provider-latency-ms cost) 0) #t)
(check 'cost-version-moved trajectory-projection-version 2)

;; ---------------------------------------------------------------------------
;; The projection adds no state

(check 'head-sequence-matches
       (trajectory-head-sequence trajectory)
       (state-head-sequence final))
(check 'projection-appended-nothing
       (state-head-sequence (runtime-state runtime))
       (state-head-sequence final))

;; Every kind the vocabulary admits and the run exercised
(define kinds-seen
  (list-sort
   (lambda (a b) (string<? (symbol->string a) (symbol->string b)))
   (let loop ([rest (trajectory-steps trajectory)] [seen '()])
     (cond
      [(null? rest) seen]
      [(memq (step-kind (car rest)) seen) (loop (cdr rest) seen)]
      [else (loop (cdr rest) (cons (step-kind (car rest)) seen))]))))
(check 'the-run-exercised-the-load-bearing-kinds
       (filter
        (lambda (kind) (not (memq kind kinds-seen)))
        '(message work-request work-attempt provider-attempt
                  proposal approval effect-attempt))
       '())


;; --- paging ----------------------------------------------------------------
;;
;; A page is bounded in bytes and says so. Without a page size the cursor was a
;; lower bound and nothing else -- every page ran to the head, so a long
;; session could not be read at all, and the datum crossed `canonical-datum?`'s
;; node ceiling and was refused by `emit`.

(define (window-of datum) (list-ref datum 4))
(define (steps-of datum) (list-ref datum 6))
(define (outcome-of datum) (list-ref datum 7))

(define page-one (trajectory->datum trajectory))
(check 'window-reports-the-cursor (cadr (window-of page-one)) 0)
(check 'window-reports-what-it-kept
       (caddr (window-of page-one))
       (length (steps-of page-one)))
(check 'window-reports-nothing-dropped-at-the-start
       (cadddr (window-of page-one))
       0)
;; This session is short, so one page reaches the head and the resume cursor is
;; absent. A reader can tell it is done without comparing counts.
(check 'a-complete-page-has-no-resume-cursor
       (list-ref (window-of page-one) 4)
       #f)
(check 'a-complete-page-carries-every-step
       (length (steps-of page-one))
       (length (trajectory-steps trajectory)))

;; Paging with a real budget: force a one-step page and walk the whole session
;; through the cursor. Every step must appear exactly once, in order.
(define (walk-pages budget)
  (let loop ([after 0] [seen '()] [guard 0])
    (when (> guard 1000) (error 'trajectory-tests "page walk did not terminate"))
    (let* ([page (trajectory->datum trajectory after budget)]
           [steps (steps-of page)]
           [next (list-ref (window-of page) 4)])
      (if (null? steps)
          (reverse seen)
          (let ([sequences (map car steps)])
            (if next
                (loop next (append (reverse sequences) seen) (+ guard 1))
                (append (reverse (append (reverse sequences) seen)) '())))))))

(define (page-count budget)
  (let loop ([after 0] [pages 0] [guard 0])
    (when (> guard 1000) (error 'trajectory-tests "page count did not terminate"))
    (let* ([page (trajectory->datum trajectory after budget)]
           [next (list-ref (window-of page) 4)])
      (if next (loop next (+ pages 1) (+ guard 1)) (+ pages 1)))))

(check 'paging-visits-every-step-exactly-once
       (walk-pages 1)
       (map step-sequence (trajectory-steps trajectory)))
;; ...and it really took more than one page, or the check above proves nothing
;; about paging. A budget of one byte keeps exactly one step per page, because
;; a page always keeps at least one.
(check 'a-tiny-budget-really-pages
       (> (page-count 1) 1)
       #t)
(check 'a-tiny-budget-keeps-exactly-one-step
       (caddr (window-of (trajectory->datum trajectory 0 1)))
       1)
(check 'a-tiny-first-page-reports-a-resume-cursor
       (integer? (list-ref (window-of (trajectory->datum trajectory 0 1)) 4))
       #t)
;; A page budget must be a positive integer; zero would mean a page that keeps
;; one step and claims a budget it cannot honour.
(check 'a-zero-budget-is-refused
       (guard [condition (else (condition-message condition))]
         (trajectory->datum trajectory 0 0)
         'accepted)
       "invalid page budget")

;; A cursor past the head yields no steps, and still reports the whole session.
(define past-head (trajectory->datum trajectory 1000000))
(check 'a-cursor-past-the-head-yields-no-steps (steps-of past-head) '())
(check 'a-cursor-past-the-head-drops-everything-before
       (cadddr (window-of past-head))
       (length (trajectory-steps trajectory)))
(check 'a-cursor-past-the-head-still-reports-the-outcome
       (trajectory-outcome trajectory)
       (outcome-of past-head))


;; --- the verdict ------------------------------------------------------------
;;
;; A `verification` entity is the closest thing nom holds to Bennett's `D_a`,
;; the set of correct decisions: every other part of this projection reports
;; what the harness did, and this reports whether it was right, against a
;; contract supplied before the work started. It was missing from the step
;; vocabulary entirely -- the outcome model omitting the one fact the store
;; already knew that speaks to A10.

(check 'the-outcome-carries-a-verdict
       (length (part 'verdicts outcome))
       1)
(check 'the-verdict-names-its-request
       (cadr (car (part 'verdicts outcome)))
       "request:root")
(check 'the-verdict-passed
       (caddr (car (part 'verdicts outcome)))
       'passed)
(check 'a-passed-verdict-is-not-a-fault
       (filter (lambda (f) (eq? (cadr f) 'verification)) faults)
       '())

(close-store! store)

;; The same session against a contract that fails. Without this, every check
;; above passes on a projection that hardcodes `passed`.
(define failing-store (create-store (string-append database ".failing")
                                    "session:failing"))
(define failing-workspace (string-append workspace "-failing"))
(mkdir failing-workspace)
(define failing-init
  (publish-artifact! failing-store "text/plain; charset=utf-8"
                     (string->utf8 "You are a careful coding assistant.")))
(define failing-adapter
  (make-scripted-provider-adapter
   "provider:fake" '((answer "Done."))))
(define failing-route
  (make-route
   "route:coding" 'coding "provider:fake"
   (provider-adapter-identity failing-adapter)
   "endpoint:test" "model:test" "nom-canonical-v1"
   context-policy '(read-file) 2048
   '(pricing 1000 100 1250 2000 10) '(never) 1))
(define failing-runtime
  (make-runtime failing-store (list failing-adapter)
                (make-default-verifier) (lambda () 1000)))
(runtime-submit!
 failing-runtime "input:initialize"
 `(initialize ,failing-workspace ,failing-init ,policy (,failing-route)
              ,(make-budget "budget:failing" 10000000 'usd-micros)
              "lineage:main" "scope:root"))
(runtime-submit!
 failing-runtime "input:message"
 `(send-message
   "scope:root" "message:user"
   ,(runtime-publish-text! failing-runtime "Do the thing.")
   "request:root" "work:root" "continuation:root" "provider:root"
   coding
   (verification-contract (argv "sh" ("-c" "false") "." 2000 4096))
   1000000 500000 10))

(let loop ([remaining 60])
  (when (zero? remaining)
    (error 'trajectory-tests "failing drive bound exhausted"))
  (let ([request (state-entity (runtime-state failing-runtime)
                               'work-request "request:root")])
    (unless (and request
                 (memq (entity-state request) '(completed failed cancelled)))
      (runtime-drive-until-blocked! failing-runtime 200)
      (runtime-wait! failing-runtime 1000)
      (loop (- remaining 1)))))

(define failing-trajectory (trajectory-of (runtime-state failing-runtime)))
(define failing-outcome (trajectory-outcome failing-trajectory))
(define failing-verdicts (part 'verdicts failing-outcome))

(check 'a-failing-contract-yields-a-verdict (length failing-verdicts) 1)
(check 'the-failing-verdict-is-failed
       (caddr (car failing-verdicts))
       'failed)
;; A failed verification is not a harness malfunction -- it is the harness
;; correctly reporting that the work was wrong. It belongs in the faults for
;; the same reason a denied approval does: a reader asking what happened needs
;; it, and whether it is bad is not this projection's call.
(check 'the-failing-verdict-is-a-fault
       (and (find (lambda (f) (and (eq? (cadr f) 'verification)
                                   (eq? (cadddr f) 'failed)))
                  (trajectory-faults failing-trajectory))
            #t)
       #t)
(check 'the-failing-request-did-not-complete
       (cadr (car (part 'requests failing-outcome)))
       'failed)
(check 'the-failing-trajectory-is-canonical
       (canonical-datum? (trajectory->datum failing-trajectory))
       #t)

(close-store! failing-store)
(printf "PASS trajectory: ~d checks\n" checks)
