#! /usr/bin/env chez --program
(import (chezscheme)
        (nom base)
        (nom artifact)
        (nom domain)
        (nom context)
        (nom policy)
        (nom reducer))

(define checks 0)
(define input-counter 0)

(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'reducer-tests "check failed" label actual 'expected expected)))

(define (ref text)
  (let ([bytes (string->utf8 text)])
    (make-artifact-ref (sha256-hex bytes)
                       (bytevector-length bytes)
                       "text/plain")))

(define local (make-local-principal "principal:local"))
(define runtime
  (make-runtime-identity
   "runtime:local" "runtime:implementation:v1" "deployment:local"))
(define provider-adapter
  (make-provider-identity
   "provider:fake" "provider:fake:v1" "deployment:local"
   "configuration:test"))

(define (accept state identity payload)
  (set! input-counter (+ input-counter 1))
  (let ([decision (reduce state identity payload)])
    (when (rejection? decision)
      (error 'reducer-tests
             "expected acceptance"
             payload
             decision))
    (apply-batch
     state
     (materialize-transition
      state
      (string-append "input:" (number->string input-counter))
      decision))))

(define (reject state identity payload code)
  (let ([decision (reduce state identity payload)])
    (unless (rejection? decision)
      (error 'reducer-tests
             "expected rejection"
             payload
             decision))
    (check 'rejection-code (rejection-code decision) code)
    state))

(define (ready state kind)
  (filter
   (lambda (obligation)
     (eq? (obligation-kind obligation) kind))
   (ready-obligations state)))

(define (one-ready state kind)
  (let ([values (ready state kind)])
    (unless (= (length values) 1)
      (error 'reducer-tests
             "expected one ready obligation"
             kind
             (map obligation-kind (ready-obligations state))))
    (car values)))

(define policy (make-default-policy))
(define test-context-policy
  (make-context-policy
   "context:default"
   131072
   1
   8
   (make-fold-limits 100000 10000 62432)))
(define coding-route
  (make-route
   "route:coding"
   'coding
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   test-context-policy
   '(read-file write-file run-process git-status)
   4096
   '(pricing 1000 100 1250 2000 10)
   '(never)
   1))
(define research-route
  (make-route
   "route:research"
   'research
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   test-context-policy
   '(read-file git-status)
   2048
   '(pricing 0 0 0 0 0)
   '(never)
   1))
(define verification-route
  (make-route
   "route:verification"
   'verification
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   test-context-policy
   '(read-file run-process git-status)
   2048
   '(pricing 1000 100 1250 2000 10)
   '(never)
   1))
(define budget (make-budget "budget:session" 10000000 'usd-micros))

(define state0 (make-empty-state "session:reducer"))
(define state1
  (accept
   state0
   local
   `(initialize
     "/workspace"
     ,(ref "trusted init")
     ,policy
     (,coding-route ,research-route ,verification-route)
     ,budget
     "lineage:main"
     "scope:root")))

(check 'initialized
       (entity-state
        (state-entity state1 'session "session:reducer"))
       'active)

(define state2
  (accept
   state1
   local
   `(send-message
     "scope:root"
     "message:one"
     ,(ref "please implement")
     "request:one"
     "work:one"
     "continuation:one"
     "provider:one"
     coding
     (verification-contract tests)
     1000000
     500000
     10)))

(check 'work-running
       (entity-state
        (state-entity state2 'work-attempt "work:one"))
       'running)

(define compile-one
  (one-ready state2 'compile-provider-request))
(define test-prefix-key
  '(physical-prefix-key
    1
    "provider:fake"
    "endpoint:test"
    #f
    #f
    "model:test"
    "nom-canonical-v1"
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
(define compiled-one-ref (ref "compiled request"))
(define compiled-one-reservation
  (route-reservation
   coding-route
   (artifact-ref-length compiled-one-ref)))
(reject
 state2
 runtime
 `(provider-prepared
   ,(obligation-id compile-one)
   "provider:one"
   ,compiled-one-ref
   ,test-prefix-key
   ,provider-adapter
   "reservation:too-large"
   500001
   "logical-context-digest")
 'invalid-provider-preparation)
(define state3
  (accept
   state2
   runtime
   `(provider-prepared
     ,(obligation-id compile-one)
     "provider:one"
     ,compiled-one-ref
     ,test-prefix-key
     ,provider-adapter
     "reservation:one"
     ,compiled-one-reservation
     "logical-context-digest")))

(check 'compile-consumed
       (obligation-state
        (state-obligation state3 (obligation-id compile-one)))
       'consumed)
(check 'reserved
       (entity-field
        (state-entity state3 'budget "budget:session")
        'reserved)
       compiled-one-reservation)

(define dispatch-one (one-ready state3 'provider-dispatch))
(define state4
  (accept
   state3
   runtime
   `(start-provider
     ,(obligation-id dispatch-one)
     "provider:one"
     ,provider-adapter)))
(check 'provider-started
       (entity-state
        (state-entity state4 'provider-attempt "provider:one"))
       'started)

(reject
 state4
 provider-adapter
 '(provider-terminal
   "provider:one"
   (failed invalid-price)
   (usage 100 0 0 10 999999 50 (reported)))
 'provider-usage-cost-mismatch)
(reject
 state4
 provider-adapter
 '(provider-terminal
   "provider:one"
   (failed invalid-cache-partition)
   (usage 100 80 30 10 12 50 (reported)))
 'invalid-provider-usage-partition)

(define after-start-cancel1
  (accept
   state4
   local
   '(cancel-scope "scope:root" "cancel after launch")))
(define after-start-cancel-work
  (one-ready after-start-cancel1 'cancel-work))
(define after-start-cancel2
  (accept
   after-start-cancel1
   runtime
   `(deliver ,(obligation-id after-start-cancel-work))))
(check 'cancelled-after-provider-start
       (entity-state
        (state-entity
         after-start-cancel2
         'provider-attempt
         "provider:one"))
       'cancelled-after-start)
(define late-provider-evidence
  (accept
   after-start-cancel2
   provider-adapter
   `(provider-terminal
     "provider:one"
     (completed
      (answer "message:late" ,(ref "late answer") ()))
     (usage
      100 0 0 10
      ,(route-usage-cost coding-route 100 0 0 10)
      50
      (reported)))))
(check 'late-provider-cannot-reopen
       (entity-state
        (state-entity
         late-provider-evidence
         'provider-attempt
         "provider:one"))
       'cancelled-after-start)

(define overrun-state
  (let ([input 10000000000000])
    (accept
     state4
     provider-adapter
     `(provider-terminal
       "provider:one"
       (failed provider-reported-overrun)
       (usage
        ,input
        0
        0
        10
        ,(route-usage-cost coding-route input 0 0 10)
        50
        (reported))))))
(check 'known-overrun-exhausts-budget
       (entity-state
        (state-entity overrun-state 'budget "budget:session"))
       'exhausted)

(define answer-artifact (ref "implemented"))
(define state5
  (accept
   state4
   provider-adapter
   `(provider-terminal
     "provider:one"
     (completed
      (answer "message:answer" ,answer-artifact ()))
     (usage
      100 0 0 10
      ,(route-usage-cost coding-route 100 0 0 10)
      50
      (reported)))))

(check 'provider-completed
       (entity-state
        (state-entity state5 'provider-attempt "provider:one"))
       'completed)
(check 'settled
       (entity-field
        (state-entity state5 'budget "budget:session")
        'settled)
       (route-usage-cost coding-route 100 0 0 10))

(define apply-one (one-ready state5 'apply-provider-next))
(define state6
  (accept
   state5 runtime
   `(deliver ,(obligation-id apply-one))))
(define finish-one (one-ready state6 'finish-work))
(define state7
  (accept
   state6 runtime
   `(deliver ,(obligation-id finish-one))))

(check 'work-completed
       (entity-state
        (state-entity state7 'work-attempt "work:one"))
       'completed)
(check 'request-verifying
       (entity-state
        (state-entity state7 'work-request "request:one"))
       'verifying)

(define verify-one (one-ready state7 'run-verification))
(define verification-id
  (cadr (obligation-payload verify-one)))
(define state8
  (accept
   state7 runtime
   `(start-verification
     ,(obligation-id verify-one)
     ,verification-id
     (verification-adapter fake))))
(define state9
  (accept
   state8 runtime
   `(verification-terminal
     ,verification-id
     (passed ,(ref "tests passed") (exit 0)))))

(check 'request-completed
       (entity-state
        (state-entity state9 'work-request "request:one"))
       'completed)
(check 'no-ready (ready-obligations state9) '())

;; Free routes still produce real reservation transitions. Reconciliation and
;; release must not fabricate no-op budget revisions.
(define zero-state1
  (accept
   state9
   local
   `(send-message
     "scope:root"
     "message:zero"
     ,(ref "free work")
     "request:zero"
     "work:zero"
     "continuation:zero"
     "provider:zero"
     research
     (verification-contract none)
     100
     100
     0)))
(define zero-compile (one-ready zero-state1 'compile-provider-request))
(define zero-state2
  (accept
   zero-state1
   runtime
   `(provider-prepared
     ,(obligation-id zero-compile)
     "provider:zero"
     ,(ref "free request")
     ,test-prefix-key
     ,provider-adapter
     "reservation:zero"
     0
     "logical-context-digest")))
(define zero-dispatch (one-ready zero-state2 'provider-dispatch))
(define zero-state3
  (accept
   zero-state2
   runtime
   `(start-provider
     ,(obligation-id zero-dispatch)
     "provider:zero"
     ,provider-adapter)))
(define zero-state4
  (accept
   zero-state3
   (make-recovery-identity "recovery:zero")
   '(provider-terminal "provider:zero" (lost crash) unknown)))
(define zero-reconciled
  (accept
   zero-state4
   local
   '(reconcile-charge "reservation:zero" 0 (billing-record "bill:zero"))))
(check 'zero-charge-reconciles
       (entity-state
        (state-entity
         zero-reconciled 'reservation "reservation:zero"))
       'reconciled)
(define zero-released
  (accept
   zero-state4
   local
   '(release-exposure "reservation:zero" no-charge-confirmed)))
(check 'zero-exposure-releases
       (entity-state
        (state-entity zero-released 'reservation "reservation:zero"))
       'released)

;; The exact route reservation must fit the durable work allocation.
(define tiny-state
  (accept
   state9
   local
   `(send-message
     "scope:root"
     "message:tiny"
     ,(ref "tiny budget")
     "request:tiny"
     "work:tiny"
     "continuation:tiny"
     "provider:tiny"
     coding
     (verification-contract none)
     100
     1
     0)))
(define tiny-compile (one-ready tiny-state 'compile-provider-request))
(define tiny-request (ref "request exceeds one micro"))
(define tiny-budget-state
  (accept
   tiny-state
   runtime
   `(provider-prepared
     ,(obligation-id tiny-compile)
     "provider:tiny"
     ,tiny-request
     ,test-prefix-key
     ,provider-adapter
     "reservation:tiny"
     ,(route-reservation
       coding-route
       (artifact-ref-length tiny-request))
     "logical-context-digest")))
(check 'budget-exhaustion-consumes-compile
       (obligation-state
        (state-obligation
         tiny-budget-state
         (obligation-id tiny-compile)))
       'consumed)
(check 'budget-exhaustion-terminal-provider
       (entity-state
        (state-entity
         tiny-budget-state 'provider-attempt "provider:tiny"))
       'failed)
(define tiny-apply
  (one-ready tiny-budget-state 'apply-provider-next))
(define tiny-applied
  (accept
   tiny-budget-state
   runtime
   `(deliver ,(obligation-id tiny-apply))))
(define tiny-finish (one-ready tiny-applied 'finish-work))
(define tiny-finished
  (accept
   tiny-applied
   runtime
   `(deliver ,(obligation-id tiny-finish))))
(define tiny-close (one-ready tiny-finished 'close-request))
(define tiny-closed
  (accept
   tiny-finished
   runtime
   `(deliver ,(obligation-id tiny-close))))
(check 'budget-exhaustion-terminates-request
       (entity-state
        (state-entity tiny-closed 'work-request "request:tiny"))
       'failed)

;; Duplicate delivery is rejected by durable obligation state even with a new
;; input ID.
(reject
 state9 runtime
 `(deliver ,(obligation-id apply-one))
 'duplicate-delivery)

(check 'projection-valid (and (validate-projection state9) #t) #t)

(define (prepare-and-start state provider-id reservation-id)
  (let* ([compile (one-ready state 'compile-provider-request)]
         [request-artifact
          (ref (string-append "request for " provider-id))]
         [prepared
          (accept
           state
           runtime
           `(provider-prepared
             ,(obligation-id compile)
             ,provider-id
             ,request-artifact
             ,test-prefix-key
             ,provider-adapter
             ,reservation-id
             ,(route-reservation
               coding-route
               (artifact-ref-length request-artifact))
             "logical-context-digest"))]
         [dispatch (one-ready prepared 'provider-dispatch)])
    (accept
     prepared
     runtime
     `(start-provider
       ,(obligation-id dispatch)
       ,provider-id
       ,provider-adapter))))

;; A complete typed tool path: proposal → validation → single-use authority →
;; prepared/start → observed receipt → typed provider resumption.
(define tool-state1
  (accept
   state9
   local
   `(send-message
     "scope:root"
     "message:tool"
     ,(ref "read the source")
     "request:tool"
     "work:tool"
     "continuation:tool"
     "provider:tool"
     coding
     (verification-contract tests)
     1000000
     500000
     10)))
(define tool-state2
  (prepare-and-start
   tool-state1 "provider:tool" "reservation:tool"))
(define tool-state3
  (accept
   tool-state2
   provider-adapter
   `(provider-terminal
     "provider:tool"
     (completed
      (tool
       "proposal:read"
       read-file
       1
       ,(ref "read_file src/main.rs")
       ((path "src/main.rs") (max-bytes 4096))))
     (usage
      100 0 0 20
      ,(route-usage-cost coding-route 100 0 0 20)
      50
      (reported)))))
(define tool-apply (one-ready tool-state3 'apply-provider-next))
(define tool-state4
  (accept
   tool-state3 runtime
   `(deliver ,(obligation-id tool-apply))))
(define validate-read (one-ready tool-state4 'validate-proposal))
(define tool-state5
  (accept
   tool-state4 runtime
   `(deliver ,(obligation-id validate-read) 1000)))

(define effect
  (car
   (filter
    (lambda (value)
      (eq? (entity-state value) 'prepared))
    (state-entities tool-state5 'effect-attempt))))
(define authorization
  (state-entity
   tool-state5
   'authorization
   (entity-field effect 'authorization)))
(check 'authority-consumed
       (entity-state authorization)
       'consumed)

(define effect-dispatch (one-ready tool-state5 'effect-dispatch))
(define effect-adapter (entity-field effect 'adapter))
(define tool-state6
  (accept
   tool-state5
   runtime
   `(start-effect
     ,(obligation-id effect-dispatch)
     ,(entity-id effect)
     ,(entity-field effect 'execution-digest)
     ,effect-adapter
     (checked ,(entity-field effect 'preconditions))
     1100)))
(reject
 tool-state6
 runtime
 `(start-effect
   ,(obligation-id effect-dispatch)
   ,(entity-id effect)
   ,(entity-field effect 'execution-digest)
   ,effect-adapter
   (checked ,(entity-field effect 'preconditions))
   1101)
 'duplicate-or-invalid-delivery)
;; Deliberately lopsided: a short receipt envelope in front of a file-sized
;; output, which is the ordinary shape of a `read-file` result. The prompt
;; renderer splices the linked output into the same segment, so a node
;; estimated at the envelope alone under-reports the segment by the whole
;; file -- and every fold bound reads that estimate.
(define tool-receipt-envelope (ref "read receipt"))
(define tool-output (ref (make-string 4096 #\x)))
(define tool-state7
  (accept
   tool-state6
   effect-adapter
   `(effect-terminal
     ,(entity-id effect)
     (observed
      succeeded
      (receipt
       ,tool-receipt-envelope
       ,tool-output
       (before)
       (after (sha256 "abc"))
       (usage bytes 12)
       safe-read #f)))))

(define tool-result-node
  (car
   (filter
    (lambda (node)
      (eq? (entity-field node 'segment-kind) 'tool-result))
    (state-entities tool-state7 'context-node))))
(check 'a-tool-result-is-estimated-with-the-output-it-links
       (entity-field tool-result-node 'token-estimate)
       (+ (artifact-ref-length tool-receipt-envelope)
          (artifact-ref-length tool-output)))
(check 'and-so-is-never-estimated-at-the-envelope-alone
       (> (entity-field tool-result-node 'token-estimate)
          (artifact-ref-length tool-receipt-envelope))
       #t)

(define resume-read (one-ready tool-state7 'resume-provider))
(define tool-state8
  (accept
   tool-state7 runtime
   `(deliver ,(obligation-id resume-read))))
(define resumed-provider
  (car
   (filter
    (lambda (value)
      (eq? (entity-state value) 'planned))
    (state-entities tool-state8 'provider-attempt))))
(define resumed-id (entity-id resumed-provider))
(define tool-state9
  (prepare-and-start
   tool-state8 resumed-id "reservation:tool-resumed"))
(define tool-state10
  (accept
   tool-state9
   provider-adapter
   `(provider-terminal
     ,resumed-id
     (completed
      (answer "message:tool-answer" ,(ref "read complete") ()))
     (usage
      120 50 0 20
      ,(route-usage-cost coding-route 120 50 0 20)
      40
      (reported)))))
(define resumed-apply
  (one-ready tool-state10 'apply-provider-next))
(define tool-state11
  (accept
   tool-state10 runtime
   `(deliver ,(obligation-id resumed-apply))))
(define tool-finish (one-ready tool-state11 'finish-work))
(define tool-state12
  (accept
   tool-state11 runtime
   `(deliver ,(obligation-id tool-finish))))
(check 'tool-work-completed
       (entity-state
        (state-entity tool-state12 'work-attempt "work:tool"))
       'completed)
(check 'tool-await-consumed
       (entity-state
        (state-entity
         tool-state12
         'await
         (derived-id 'await "proposal:read")))
       'consumed)

;; Approval denial is a terminal awaited outcome, not a stranded "denied" flag.
(define approval-state1
  (accept
   state9
   local
   `(send-message
     "scope:root"
     "message:approval"
     ,(ref "change the file")
     "request:approval"
     "work:approval"
     "continuation:approval"
     "provider:approval"
     coding
     (verification-contract tests)
     1000000
     500000
     10)))
(define approval-state2
  (prepare-and-start
   approval-state1 "provider:approval" "reservation:approval"))
(define approval-state3
  (accept
   approval-state2
   provider-adapter
   `(provider-terminal
     "provider:approval"
     (completed
      (tool
       "proposal:write"
       write-file
       1
       ,(ref "write_file src/main.rs")
       ((path "src/main.rs")
        (content ,(ref "new contents"))
        (expected (absent))
        (max-bytes 4096))))
     (usage
      100 0 0 20
      ,(route-usage-cost coding-route 100 0 0 20)
      50
      (reported)))))
(define approval-apply
  (one-ready approval-state3 'apply-provider-next))
(define approval-state4
  (accept
   approval-state3 runtime
   `(deliver ,(obligation-id approval-apply))))
(define approval-validate
  (one-ready approval-state4 'validate-proposal))
(define approval-state5
  (accept
   approval-state4 runtime
   `(deliver ,(obligation-id approval-validate) 1000)))
(define approval-entity
  (car (state-entities approval-state5 'approval)))
(check 'approval-waiting
       (entity-state approval-entity)
       'waiting)
(reject
 approval-state5
 local
 `(grant
   ,(entity-id approval-entity)
   "wrong-execution-digest")
 'approval-binding-mismatch)
(define expired-approval-state
  (accept
   approval-state5
   runtime
   `(expire-approval
     ,(entity-id approval-entity)
     ,(entity-field approval-entity 'expires-at))))
(define expired-continuation
  (one-ready expired-approval-state 'continue-after-approval))
(define expired-applied-state
  (accept
   expired-approval-state
   runtime
   `(deliver ,(obligation-id expired-continuation))))
(check 'approval-expiry-rejects-proposal
       (entity-state
        (state-entity
         expired-applied-state
         'proposal
         "proposal:write"))
       'rejected)
(define approval-state6
  (accept
   approval-state5
   local
   `(deny ,(entity-id approval-entity) "not this write")))
(check 'approval-denied
       (entity-state
        (state-entity
         approval-state6
         'proposal
         "proposal:write"))
       'rejected)
(check 'denial-resumes
       (length (ready approval-state6 'resume-provider))
       1)

;; Workflow-owned waits do not fabricate provider ownership.
(define wait-state1
  (accept
   state9
   local
   `(open-user-wait
     "scope:root"
     "await:user"
     "question:user"
     ,(ref "which option?")
     (record-response)
     (record-cancel))))
(define wait-state2
  (accept
   wait-state1
   local
   `(respond
     "await:user"
     "question:user"
     "message:user-response"
     ,(ref "option A"))))
(define user-cont (one-ready wait-state2 'continue-after-user))
(define wait-state3
  (accept
   wait-state2 runtime
   `(deliver ,(obligation-id user-cont))))
(check 'workflow-await-consumed
       (entity-state
        (state-entity wait-state3 'await "await:user"))
       'consumed)

;; Provider crash after durable start becomes Lost and retains unsettled
;; exposure until an authenticated reconciliation.
(define lost-state1
  (accept
   state9
   local
   `(send-message
     "scope:root"
     "message:lost"
     ,(ref "do work")
     "request:lost"
     "work:lost"
     "continuation:lost"
     "provider:lost"
     coding
     (verification-contract tests)
     1000000
     500000
     10)))
(define lost-state2
  (prepare-and-start
   lost-state1 "provider:lost" "reservation:lost"))
(define lost-state3
  (accept
   lost-state2
   (make-recovery-identity "recovery:test")
   '(recover)))
(check 'provider-lost
       (entity-state
        (state-entity
         lost-state3 'provider-attempt "provider:lost"))
       'lost)
(check 'exposure-unsettled
       (entity-state
        (state-entity
         lost-state3 'reservation "reservation:lost"))
       'unsettled)
(define lost-state4
  (accept
   lost-state3
   local
   '(reconcile-charge "reservation:lost" 75 (billing-record "bill:1"))))
(check 'charge-reconciled
       (entity-state
        (state-entity
         lost-state4 'reservation "reservation:lost"))
       'reconciled)

;; A crash after an effect start is never guessed to be a failure or retried.
(define doubt-state
  (accept
   tool-state6
   (make-recovery-identity "recovery:effect")
   '(recover)))
(check 'effect-in-doubt
       (entity-state
        (state-entity doubt-state 'effect-attempt (entity-id effect)))
       'in-doubt)
(define reconciled-state
  (accept
   doubt-state
   local
   `(reconcile-effect
     ,(entity-id effect)
     succeeded
     (receipt
      ,(ref "reconciled receipt")
      ,tool-output
      (before)
      (after)
      (usage)
      hash-reconciled #f))))
(check 'effect-reconciled
       (entity-state
        (state-entity
         reconciled-state 'effect-attempt (entity-id effect)))
       'reconciled)
(check 'reconciliation-resumes
       (length (ready reconciled-state 'resume-provider))
       1)

;; Cancellation before provider launch consumes the old dispatch and closes the
;; workflow branch; no started adapter can leak through the race.
(define cancel-state1
  (accept
   state9
   local
   `(send-message
     "scope:root"
     "message:cancel"
     ,(ref "cancel me")
     "request:cancel"
     "work:cancel"
     "continuation:cancel"
     "provider:cancel"
     coding
     (verification-contract tests)
     1000000
     500000
     10)))
(define cancel-compile
  (one-ready cancel-state1 'compile-provider-request))
(define cancel-state2
  (let ([request-artifact (ref "cancel request")])
    (accept
     cancel-state1
     runtime
     `(provider-prepared
       ,(obligation-id cancel-compile)
       "provider:cancel"
       ,request-artifact
       ,test-prefix-key
       ,provider-adapter
       "reservation:cancel"
       ,(route-reservation
         coding-route
         (artifact-ref-length request-artifact))
       "logical-context-digest"))))
(define cancel-state3
  (accept
   cancel-state2
   local
   '(cancel-scope "scope:root" user-cancelled)))
(define cancel-work-obligation
  (one-ready cancel-state3 'cancel-work))
(define cancel-state4
  (accept
   cancel-state3 runtime
   `(deliver ,(obligation-id cancel-work-obligation))))
(check 'cancelled-work
       (entity-state
        (state-entity cancel-state4 'work-attempt "work:cancel"))
       'cancelled)
(check 'cancelled-before-start
       (entity-state
        (state-entity
         cancel-state4 'provider-attempt "provider:cancel"))
       'cancelled-before-start)
(check 'dispatch-consumed-on-cancel
       (length (ready cancel-state4 'provider-dispatch))
       0)

;; A configuration replacement is one atomic generation change. Existing CPS
;; owners retain their exact route while new work observes version 2.
(define policy-v2
  (make-policy
   "policy:v2"
   2
   (entity-field policy 'rules)
   (entity-field policy 'adapters)
   (entity-field policy 'approval-defaults)))
(define (route-v2 id kind tools output pricing)
  (make-route
   id
   kind
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test:v2"
   "nom-canonical-v1"
   test-context-policy
   tools
   output
   pricing
   '(never)
   2))
(define coding-route-v2
  (route-v2
   "route:coding:v2"
   'coding
   '(read-file write-file run-process git-status)
   4096
   '(pricing 1000 100 1250 2000 10)))
(define research-route-v2
  (route-v2
   "route:research:v2"
   'research
   '(read-file git-status)
   2048
   '(pricing 0 0 0 0 0)))
(define verification-route-v2
  (route-v2
   "route:verification:v2"
   'verification
   '(read-file run-process git-status)
   2048
   '(pricing 1000 100 1250 2000 10)))
(define configuration-state
  (accept
   state2
   local
   `(revise-configuration
     1
     ,policy-v2
     (,coding-route-v2 ,research-route-v2 ,verification-route-v2))))
(check
 'configuration-generation-advanced
 (entity-field
  (state-entity
   configuration-state 'session "session:reducer")
  'route-revision)
 2)
(check
 'old-route-superseded
 (entity-state
  (state-entity configuration-state 'route "route:coding"))
 'superseded)
(check
 'new-route-active
 (entity-id (find-route configuration-state 'coding))
 "route:coding:v2")
(check
 'owned-work-keeps-route
 (entity-field
  (state-entity configuration-state 'work-attempt "work:one")
  'route)
 "route:coding")
(reject
 configuration-state
 local
 `(revise-configuration
   1
   ,policy-v2
   (,coding-route-v2 ,research-route-v2 ,verification-route-v2))
 'invalid-configuration-revision)
(define owned-compile
  (one-ready configuration-state 'compile-provider-request))
(define owned-request-ref (ref "owned old route request"))
(define owned-prepared-state
  (accept
   configuration-state
   runtime
   `(provider-prepared
     ,(obligation-id owned-compile)
     "provider:one"
     ,owned-request-ref
     ,test-prefix-key
     ,provider-adapter
     "reservation:owned-old-route"
     ,(route-reservation
       (state-entity configuration-state 'route "route:coding")
       (artifact-ref-length owned-request-ref))
     "owned-logical-context-digest")))
(check
 'superseded-route-continuation-prepared
 (entity-state
  (state-entity
   owned-prepared-state 'provider-attempt "provider:one"))
 'prepared)

;; One provider turn proposing several tool calls opens exactly one await and
;; queues the rest on the work attempt, so the effect dispatcher stays
;; serialized and the turn's prompt prefix is paid for once.
(define (run-one-proposal state output-text clock)
  (let* ([validate (one-ready state 'validate-proposal)]
         [validated
          (accept state runtime
                  `(deliver ,(obligation-id validate) ,clock))]
         [effect
          (car
           (filter
            (lambda (value)
              (eq? (entity-state value) 'prepared))
            (state-entities validated 'effect-attempt)))]
         [dispatch (one-ready validated 'effect-dispatch)]
         [adapter (entity-field effect 'adapter)]
         [started
          (accept validated runtime
                  `(start-effect
                    ,(obligation-id dispatch)
                    ,(entity-id effect)
                    ,(entity-field effect 'execution-digest)
                    ,adapter
                    (checked ,(entity-field effect 'preconditions))
                    ,(+ clock 100)))])
    (accept started adapter
            `(effect-terminal
              ,(entity-id effect)
              (observed
               succeeded
               (receipt
                ,(ref (string-append "receipt " output-text))
                ,(ref output-text)
                (before)
                (after (sha256 "abc"))
                (usage bytes 12)
                safe-read #f))))))

(define parallel-state1
  (accept
   state9
   local
   `(send-message
     "scope:root"
     "message:parallel"
     ,(ref "read both files")
     "request:parallel"
     "work:parallel"
     "continuation:parallel"
     "provider:parallel"
     coding
     (verification-contract tests)
     1000000
     500000
     10)))
(define parallel-state2
  (prepare-and-start
   parallel-state1 "provider:parallel" "reservation:parallel"))
(define parallel-state3
  (accept
   parallel-state2
   provider-adapter
   `(provider-terminal
     "provider:parallel"
     (completed
      (tools
       (tool
        "proposal:parallel-a"
        read-file
        1
        ,(ref "read_file a.rs")
        ((path "a.rs") (max-bytes 4096)))
       (tool
        "proposal:parallel-b"
        read-file
        1
        ,(ref "read_file b.rs")
        ((path "b.rs") (max-bytes 4096)))))
     (usage
      100 0 0 20
      ,(route-usage-cost coding-route 100 0 0 20)
      50
      (reported)))))
(define parallel-state4
  (accept
   parallel-state3 runtime
   `(deliver
     ,(obligation-id
       (one-ready parallel-state3 'apply-provider-next)))))

;; Both calls are known, but only the first is open.
(check 'parallel-first-await-open
       (entity-field
        (state-entity parallel-state4 'work-attempt "work:parallel")
        'waiting-await)
       (derived-id 'await "proposal:parallel-a"))
(check 'parallel-second-queued
       (map cadr
            (entity-field
             (state-entity parallel-state4 'work-attempt "work:parallel")
             'pending-tools))
       '("proposal:parallel-b"))
(check 'parallel-second-not-yet-a-proposal
       (state-entity parallel-state4 'proposal "proposal:parallel-b")
       #f)
(check 'parallel-one-validation-at-a-time
       (length (ready parallel-state4 'validate-proposal))
       1)

;; Queued identities remain reserved while the first call is in flight. A
;; principal cannot claim the future await between batch preflight and drain.
(reject
 parallel-state4
 local
 `(open-user-wait
   "scope:root"
   ,(derived-id 'await "proposal:parallel-b")
   "question:queued-tool-collision"
   ,(ref "this identifier is already reserved")
   (record-response)
   (record-cancel))
 'duplicate-domain-identifier)

;; The whole queue is collision-checked before its first proposal opens.
;; Otherwise a later collision would be discovered only after an earlier
;; effect had run, forcing the reducer to reject conclusive effect evidence.
(define collision-state1
  (accept
   parallel-state4
   local
   `(send-message
     "scope:root"
     "message:parallel-collision"
     ,(ref "exercise a queued collision")
     "request:parallel-collision"
     "work:parallel-collision"
     "continuation:parallel-collision"
     "provider:parallel-collision"
     coding
     (verification-contract none)
     1000000
     500000
     10)))
(define collision-state2
  (prepare-and-start
   collision-state1
   "provider:parallel-collision"
   "reservation:parallel-collision"))
(define collision-state3
  (accept
   collision-state2
   provider-adapter
   `(provider-terminal
     "provider:parallel-collision"
     (completed
      (tools
       (tool
        "proposal:parallel-fresh"
        read-file
        1
        ,(ref "read_file fresh.rs")
        ((path "fresh.rs") (max-bytes 4096)))
       (tool
        "proposal:parallel-a"
        read-file
        1
        ,(ref "read_file colliding.rs")
        ((path "colliding.rs") (max-bytes 4096)))))
     (usage
      100 0 0 20
      ,(route-usage-cost coding-route 100 0 0 20)
      50
      (reported)))))
(define collision-state4
  (accept
   collision-state3
   runtime
   `(deliver
     ,(obligation-id
       (one-ready collision-state3 'apply-provider-next)))))
(check 'parallel-existing-id-applies-nothing
       (state-entity
        collision-state4
        'proposal
        "proposal:parallel-fresh")
       #f)
(check 'parallel-existing-id-fails-provider-response
       (length (ready collision-state4 'finish-work))
       1)

(define parallel-state5
  (run-one-proposal parallel-state4 "fn a() {}" 1000))

;; The first result drains the queue instead of returning to the provider: no
;; second prompt is paid for, and the second call is now the open await.
(check 'parallel-drain-skips-provider
       (length (ready parallel-state5 'resume-provider))
       0)
(check 'parallel-drain-opens-second
       (entity-field
        (state-entity parallel-state5 'work-attempt "work:parallel")
        'waiting-await)
       (derived-id 'await "proposal:parallel-b"))
(check 'parallel-queue-drained
       (entity-field
        (state-entity parallel-state5 'work-attempt "work:parallel")
        'pending-tools)
       '())
(check 'parallel-second-validation-ready
       (length (ready parallel-state5 'validate-proposal))
       1)
(check 'parallel-first-await-consumed
       (entity-state
        (state-entity
         parallel-state5 'await (derived-id 'await "proposal:parallel-a")))
       'consumed)

(define parallel-state6
  (run-one-proposal parallel-state5 "fn b() {}" 2000))

;; Only once the queue is empty does the turn go back to the provider.
(check 'parallel-resumes-after-last-call
       (length (ready parallel-state6 'resume-provider))
       1)
(check 'parallel-second-await-consumed
       (entity-state
        (state-entity
         parallel-state6 'await (derived-id 'await "proposal:parallel-b")))
       'consumed)
(check 'parallel-no-await-left-open
       (entity-field
        (state-entity parallel-state6 'work-attempt "work:parallel")
        'waiting-await)
       #f)

;; A batch is refused whole rather than partially applied: two calls sharing a
;; proposal id collide on their derived awaits. Since the uniform oracle gate,
;; that refusal is a structured correction -- the same treatment a model's
;; malformed batch already received -- rather than an apply-time rejection.
(define duplicate-state
  (accept
   parallel-state2
   provider-adapter
   `(provider-terminal
     "provider:parallel"
     (completed
      (tools
       (tool
        "proposal:dup" read-file 1
        ,(ref "read_file a.rs") ((path "a.rs") (max-bytes 4096)))
       (tool
        "proposal:dup" read-file 1
        ,(ref "read_file b.rs") ((path "b.rs") (max-bytes 4096)))))
     (usage
      100 0 0 20
      ,(route-usage-cost coding-route 100 0 0 20)
      50
      (reported)))))
;; The gate itself, unit-checked against the same route: duplicate ids are
;; named before any proposal machinery runs. Refusal datums ride the same
;; corrective turn a model's malformed batch already received.
(check 'gate-names-the-duplicate
       (validate-oracle-response
        coding-route
        `(tools
          (tool "proposal:dup" read-file 1 ,(ref "x") ((path "a.rs")))
          (tool "proposal:dup" read-file 1 ,(ref "y") ((path "b.rs")))))
       '(invalid duplicate-proposal-id))

(check 'gate-passes-a-healthy-batch
       (validate-oracle-response
        coding-route
        `(tools
          (tool "proposal:g1" read-file 1 ,(ref "x") ((path "a.rs") (max-bytes 64)))
          (tool "proposal:g2" read-file 2 ,(ref "y") ((path "b.rs") (max-bytes 64)))))
       'ok)

(check 'gate-refuses-an-oversized-raw-artifact
       (validate-oracle-response
        coding-route
        `(tool "proposal:big" read-file 1
               ,(make-artifact-ref
                 (sha256-hex (string->utf8 "big"))
                 (+ (* 2 (route-segment-limit coding-route)) 1)
                 "text/plain")
               ((path "a.rs"))))
       '(invalid oversized-response))

(check 'gate-refuses-a-malformed-tool-call
       (validate-oracle-response
        coding-route
        `(tool "proposal:x" read-file))
       '(invalid malformed-tool-call))

(check 'gate-refuses-an-oversized-answer
       (validate-oracle-response
        coding-route
        `(answer "message:y"
                 ,(make-artifact-ref
                   (sha256-hex (string->utf8 "huge"))
                   (+ (route-segment-limit coding-route) 1)
                   "text/plain")
                 ()))
       '(invalid malformed-answer))

(check 'gate-refuses-an-unknown-tool-by-name
       (validate-oracle-response
        coding-route
        `(tool "proposal:x" no-such-tool 1 ,(ref "x") ()))
       '(invalid unknown-tool no-such-tool))

;; And through the reducer, the refusal becomes a correction: the failed
;; attempt is applied, a fresh attempt is planned to carry the structured
;; reason back to the oracle, and nothing from the bad batch lands.
(define duplicate-applied
  (accept
   duplicate-state
   runtime
   `(deliver
     ,(obligation-id
       (one-ready duplicate-state 'apply-provider-next)))))
(check 'parallel-duplicate-planned-a-correction-attempt
       (> (length
           (filter
            (lambda (p)
              (eq? (entity-field p 'consumer-kind) 'work-turn))
            (state-entities duplicate-applied 'provider-attempt)))
          1)
       #t)
(check 'parallel-duplicate-applied-nothing
       (state-entity duplicate-applied 'proposal "proposal:dup")
       #f)

;; An assessment is a judgement formed after the fact: recorded, immutable,
;; and consulted by nothing. The score and criteria are opaque canonical
;; data; what the reducer guarantees is who judged what, over which
;; trajectory prefix, and that the record cannot be minted against a subject
;; or an evidence artifact the store does not hold.
(define assessment-state
  (accept
   state2
   local
   `(record-assessment
     "assessment:one"
     "request:one"
     ,(state-head-sequence state2)
     "judge:laav-v1"
     (criteria 1 (specification output errors))
     (score 1 ((specification 780) (output 800) (errors 640)) 1000)
     #f)))
(check 'assessment-recorded
       (entity-state
        (state-entity assessment-state 'assessment "assessment:one"))
       'recorded)
(check 'assessment-pins-its-prefix
       (entity-field
        (state-entity assessment-state 'assessment "assessment:one")
        'head-sequence)
       (state-head-sequence state2))
(check 'assessment-carries-the-score-verbatim
       (entity-field
        (state-entity assessment-state 'assessment "assessment:one")
        'score)
       '(score 1 ((specification 780) (output 800) (errors 640)) 1000))
(reject
 assessment-state
 local
 `(record-assessment
   "assessment:one" #f ,(state-head-sequence assessment-state)
   "judge:laav-v1" (criteria 1 ()) (score 1 () 1000) #f)
 'duplicate-assessment)
(reject
 assessment-state
 local
 `(record-assessment
   "assessment:two" "request:absent"
   ,(state-head-sequence assessment-state)
   "judge:laav-v1" (criteria 1 ()) (score 1 () 1000) #f)
 'unknown-work-request)
;; A prefix the store has not reached is not a thing anyone can have judged.
(reject
 assessment-state
 local
 `(record-assessment
   "assessment:two" #f
   ,(+ 1 (state-head-sequence assessment-state))
   "judge:laav-v1" (criteria 1 ()) (score 1 () 1000) #f)
 'invalid-assessment-sequence)
(reject
 assessment-state
 local
 `(record-assessment
   "assessment:two" #f ,(state-head-sequence assessment-state)
   "judge:laav-v1" (criteria 1 ()) (score 1 () 1000)
   "not-an-artifact-ref")
 'invalid-assessment-evidence)
;; A provider is not a judge: scores enter through an authenticated principal
;; or the runtime, never through the adapter answering for the model.
(reject
 assessment-state
 provider-adapter
 `(record-assessment
   "assessment:two" #f ,(state-head-sequence assessment-state)
   "judge:laav-v1" (criteria 1 ()) (score 1 () 1000) #f)
 'principal-required)

;; --- a world reaches the reducer ---------------------------------------
;;
;; `tools-tests` drives the executor and reads the outcome; `reducer-tests`
;; passed literal `#f` worlds. So nothing carried a REAL world across the
;; boundary between them, and when the shape changed from four fields to one
;; the executor produced a world the reducer silently refused: every effect
;; that named one stayed `unobserved`, and the only symptom was a speculation
;; suite failing to promote a candidate two files away.

(define world-oid (make-string 40 #\a))

(define (effect-terminal-with world)
  `(effect-terminal
    ,(entity-id effect)
    (observed
     succeeded
     (receipt
      ,(ref "world receipt")
      ,tool-output
      (before)
      (after)
      (usage)
      safe-read
      ,world))))

;; `tool-state6` is where the effect is still started and its terminal
;; evidence has not landed -- the same state `tool-state7` is reduced from.
(check 'a-real-world-datum-is-accepted
       (rejection?
        (reduce tool-state6 effect-adapter
                (effect-terminal-with `(world ,world-oid))))
       #f)
(check 'and-so-is-a-stated-absence
       (rejection?
        (reduce tool-state6 effect-adapter
                (effect-terminal-with
                 '(world-unavailable not-a-git-workspace))))
       #f)
;; An oid that is not one is refused here rather than at mount time, which is
;; the whole reason the shape is checked at all.
(reject tool-state6 effect-adapter
        (effect-terminal-with '(world "not-an-oid"))
        'invalid-effect-outcome)
(reject tool-state6 effect-adapter
        (effect-terminal-with `(world ,world-oid ,(ref "extra")))
        'invalid-effect-outcome)

;; --- fork-context, at the unit layer -----------------------------------
;;
;; Every fork test lived in the integration suite, which drives a provider and
;; a whole session to reach the verb. What the reducer owes on its own is
;; smaller and sharper: given a state, does one command produce the frame and
;; the parent it should, and refuse what it should.

(define fork-node
  (entity-id
   (car
    (context-path
     state2 "lineage:main" (state-context-head state2 "lineage:main")))))

(define (fork-payload node work . maybe-environment)
  `(fork-context
    ,node
    #f
    ,(if (null? maybe-environment) #f (car maybe-environment))
    "scope:root"
    ,(string-append "message:" work)
    ,(ref "try it differently")
    ,(string-append "request:" work)
    ,(string-append "work:" work)
    ,(string-append "continuation:" work)
    ,(string-append "provider:" work)
    coding
    (verification-contract tests)
    1000000
    500000
    10))

;; The authority rule: a world a fork may name is one this session's log
;; records producing. Not "any valid tree oid" -- a reducer must be pure or
;; replay is not replay, so it cannot ask a repository whether an oid exists.
;; And not "anything", because a mount materialises a whole tree where
;; `write-file` needs an approval per file, which would make mounting an
;; unaudited bulk write. research/WORLD-AUTHORITY.md.
(define (fork-payload/world node work world)
  (let ([base (fork-payload node work)])
    (cons 'fork-context (cons (cadr base) (cons world (cdddr base))))))

(reject state2 local
        (fork-payload/world fork-node "unearned" `(world ,(make-string 40 #\d)))
        'invalid-fork)

;; `tool-state12` is a state whose log holds a receipt. Whatever world that
;; receipt names is nameable by a fork; anything else is not, and the two
;; checks differ only in that.
(define recorded-world
  (let ([receipt (car (state-entities tool-state12 'receipt))])
    (entity-field receipt 'world)))

(check 'a-session-knows-the-worlds-it-produced
       (list (session-produced-world? tool-state12 recorded-world)
             (session-produced-world?
              tool-state12 `(world ,(make-string 40 #\e))))
       '(#t #f))

(define fork-state (accept state2 local (fork-payload fork-node "forked")))
(define forked-frame
  (entity-field (state-entity fork-state 'work-attempt "work:forked")
                'lineage))

(check 'fork-opens-a-frame-of-its-own
       (and (not (string=? forked-frame "lineage:main")) #t)
       #t)

;; The frame is named by the invocation, so the same node forked twice with
;; different ids gives two frames.
(define fork-state2
  (accept fork-state local (fork-payload fork-node "forked-b")))
(check 'one-node-forked-twice-gives-two-frames
       (let ([a (entity-field
                 (state-entity fork-state2 'work-attempt "work:forked")
                 'lineage)]
             [b (entity-field
                 (state-entity fork-state2 'work-attempt "work:forked-b")
                 'lineage)])
         (and (not (string=? a b)) #t))
       #t)

;; The first node of the new frame hangs off the fork point, and the frame's
;; head is that node -- the compare-and-swap expected #f, not the fork point,
;; which is the distinction the verb is built on.
(check 'the-forked-frames-first-node-hangs-off-the-fork-point
       (let ([head (state-context-head fork-state forked-frame)])
         (entity-field
          (state-entity fork-state 'context-node head)
          'parent))
       fork-node)

;; The caller's frame is untouched: a fork is a second future, not a write
;; back into the past.
(check 'the-callers-head-does-not-move
       (state-context-head fork-state "lineage:main")
       (state-context-head state2 "lineage:main"))

;; A fork inherits nodes; it never inherits a scope's willingness to take
;; work, an identifier, or a budget. Each refusal comes back under the fork's
;; own tag rather than `send-message`'s.
(reject state2 provider-adapter (fork-payload fork-node "x")
        'principal-required)
(reject state2 local `(fork-context ,fork-node #f "scope:root")
        'malformed-input)
(reject state2 local (fork-payload "node:missing" "y") 'invalid-fork)
(reject state2 local (fork-payload fork-node "one") 'invalid-fork)

;; --- promotion, at the unit layer ---------------------------------------
;;
;; `promote` is the principal's decision to move the session's world to a
;; forked cell's outcome; the reducer checks the durable facts and opens a
;; `run-promotion` obligation, and `apply-promotion` records the runtime's
;; landed/refused report. research/PROMOTE-AUTHORITY.md.

(define promotion-base (make-string 40 #\a))
(define promotion-target (make-string 40 #\b))

;; A terminal cell that forked from one position and ended at another. Built
;; by hand because no provider path in this suite carries a world end to end:
;; the cell's `world' is where it started, and its receipt names what its
;; effect left -- the two durable facts promotion reads.
(define (promotable-fixture cell-state world target)
  (let* ([work-id "work:promotable"]
         [effect-id "effect:promotable"]
         [work
          (make-entity
           'work-attempt work-id 0 cell-state
           `((request "request:promotable")
             (scope "scope:root")
             (continuation "continuation:promotable")
             (cell-kind coding)
             (route "route:coding")
             (context-policy context-compiler-v1)
             (allocation 1000)
             (lineage "lineage:main")
             (world ,world)
             (environment "environment:root")
             (waiting-await #f)
             (pending-tools ())
             (artifacts ())
             (terminal-reason #f)))]
         [continuation
          (make-entity
           'workflow-cont "continuation:promotable" 0 'pending
           `((attempt ,work-id)
             (on-success (close-request "request:promotable" completed))
             (on-failure (close-request "request:promotable" failed))
             (on-cancel (close-request "request:promotable" cancelled))
             (consumed-branch #f)
             (consumed-by #f)))]
         [effect
          (make-entity
           'effect-attempt effect-id 0 'reconciled
           `((scope "scope:root")
             (work ,work-id)
             (proposal "proposal:promotable")
             (authorization "authorization:promotable")
             (await "await:promotable")
             (execution-digest "digest:promotable")
             (adapter (provider-adapter "adapter:x" "adapter:x:v1"
                                        "deployment:local"
                                        "configuration:test"))
             (containment path-checked)
             (footprint (footprint (reads ()) (writes ()) (hosts ())
                                   (repositories ())))
             (preconditions (preconditions))
             (start-obligation "obligation:promotable")
             (outcome #f)
             (receipt "receipt:promotable")
             (reconciliation #f)))]
         [receipt
          (make-entity
           'receipt "receipt:promotable" 0 'recorded
           `((effect ,effect-id)
             (execution-digest "digest:promotable")
             (outcome succeeded)
             (output-artifact #f)
             (before ())
             (after ())
             (usage ())
             (reconciliation-class git-observed)
             (world ,target)))])
    (apply-batch
     state2
     (materialize-transition
      state2
      (string-append "fixture:promotable:"
                     (symbol->string cell-state))
      (make-transition
       '(fixture promotable)
       `((entity-created ,work)
         (entity-created ,continuation)
         (entity-created ,effect)
         (entity-created ,receipt))
       '())))))

(define promotable
  (promotable-fixture 'completed `(world ,promotion-base)
                      `(world ,promotion-target)))

;; Promotion is a principal's decision: it is the reconciliation of two
;; worlds that both succeeded, and there is no honest automatic form.
(reject promotable provider-adapter
        '(promote "work:promotable" "promotion:one")
        'principal-required)
(reject promotable local '(promote "work:promotable") 'malformed-input)
(reject promotable local '(promote "work:promotable" "") 'invalid-promotion)
(reject promotable local
        '(promote "work:missing" "promotion:one")
        'unknown-cell)

;; A running cell has no outcome yet, and its world field names where it
;; STARTED -- promoting it would merge a mid-state no receipt names.
(define running-promotable
  (promotable-fixture 'running `(world ,promotion-base)
                      `(world ,promotion-target)))
(reject running-promotable local
        '(promote "work:promotable" "promotion:one")
        'cell-not-terminal)

;; A cell that ran in the session's own workspace is a no-op dressed as a
;; merge, and the command says so rather than doing it.
(define worldless-promotable
  (promotable-fixture 'completed #f `(world ,promotion-target)))
(reject worldless-promotable local
        '(promote "work:promotable" "promotion:one")
        'cell-has-no-world)

;; A forked cell whose receipts name no position made no outcome to land.
;; This is the shape every forked cell had before a mount could record one,
;; and it is why promotion could not land from a real session.
(define no-target-promotable
  (promotable-fixture 'completed `(world ,promotion-base) #f))
(reject no-target-promotable local
        '(promote "work:promotable" "promotion:one")
        'cell-recorded-no-world)

(define promotion-decision
  (accept promotable local '(promote "work:promotable" "promotion:one")))

(check 'promote-records-the-decision-and-its-two-worlds
       (let ([promotion
              (state-entity promotion-decision 'promotion "promotion:one")])
         (list (entity-state promotion)
               (entity-field promotion 'cell)
               (entity-field promotion 'base)
               (entity-field promotion 'target)
               (entity-field promotion 'landed-world)
               (entity-field promotion 'reason)))
       (list 'requested "work:promotable"
             `(world ,promotion-base) `(world ,promotion-target) #f #f))

(reject promotion-decision local
        '(promote "work:promotable" "promotion:one")
        'duplicate-promotion)

;; The one rule a pure reducer cannot check -- whether the session has
;; moved -- is why this is an obligation and not a synchronous transition.
(define promotion-obligation (one-ready promotion-decision 'run-promotion))
(check 'and-opens-the-observation-the-reducer-cannot-make
       (obligation-payload promotion-obligation)
       '(promotion "promotion:one"))

(reject promotion-decision provider-adapter
        `(deliver ,(obligation-id promotion-obligation)
                  (promoted ,promotion-target))
        'runtime-identity-required)
(reject promotion-decision runtime
        `(deliver ,(obligation-id promotion-obligation)
                  (promoted "not-an-oid"))
        'malformed-promotion-outcome)

(define promoted
  (accept promotion-decision runtime
          `(deliver ,(obligation-id promotion-obligation)
                    (promoted ,promotion-target))))
(check 'a-landed-promotion-records-the-world-it-landed
       (let ([promotion
              (state-entity promoted 'promotion "promotion:one")])
         (list (entity-state promotion)
               (entity-field promotion 'landed-world)))
       (list 'landed `(world ,promotion-target)))
(check 'and-consumes-the-obligation-it-answered
       (obligation-state
        (state-obligation promoted (obligation-id promotion-obligation)))
       'consumed)
(reject promoted runtime
        `(deliver ,(obligation-id promotion-obligation)
                  (promoted ,promotion-target))
        'duplicate-delivery)

;; A refusal is a recorded fact with a recorded reason, not a dropped
;; command: the movement was considered and rejected.
(define refusal-decision
  (accept promotable local '(promote "work:promotable" "promotion:two")))
(define refusal-obligation (one-ready refusal-decision 'run-promotion))
(define refused
  (accept refusal-decision runtime
          `(deliver ,(obligation-id refusal-obligation)
                    (promotion-refused session-moved
                                       (base ,promotion-base)
                                       (current ,promotion-target)))))
(check 'a-refusal-is-recorded-as-a-fact
       (let ([promotion
              (state-entity refused 'promotion "promotion:two")])
         (list (entity-state promotion)
               (entity-field promotion 'reason)))
       (list 'refused
             `(session-moved (base ,promotion-base)
                             (current ,promotion-target))))

;; The target is the cell's FINAL receipt world, not its first: the receipt
;; trail's last world-bearing entry is the outcome, and an earlier receipt is
;; a mid-state the cell has already moved past.
(define two-receipts
  (let* ([state
          (promotable-fixture
           'completed `(world ,promotion-base) `(world ,promotion-base))]
         [later
          (make-entity
           'receipt "receipt:promotable-two" 0 'recorded
           `((effect "effect:promotable")
             (execution-digest "digest:promotable")
             (outcome succeeded)
             (output-artifact #f)
             (before ())
             (after ())
             (usage ())
             (reconciliation-class git-observed)
             (world (world ,promotion-target))))])
    (apply-batch
     state
     (materialize-transition
      state "fixture:promotable-two"
      (make-transition
       '(fixture promotable-two)
       `((entity-created ,later))
       '())))))
(define late-promotion
  (accept two-receipts local '(promote "work:promotable" "promotion:late")))
(check 'the-target-is-the-cells-final-receipt-world
       (entity-field
        (state-entity late-promotion 'promotion "promotion:late")
        'target)
       `(world ,promotion-target))

;; --- assumptions, at the unit layer --------------------------------------
;;
;; An assumption is a durable, retractable premise -- the kind the
;; entity-kind horizon said did not exist. research/ASSUMPTION-AUTHORITY.md.

(define premise (ref "the API is idempotent"))

(define assumption-state
  (accept state2 local `(assume "assumption:one" "scope:root" ,premise)))

(check 'assume-records-a-held-premise
       (let ([assumption
              (state-entity assumption-state 'assumption "assumption:one")])
         (list (entity-state assumption)
               (entity-field assumption 'scope)
               (entity-field assumption 'author)
               (entity-field assumption 'reason)))
       (list 'held "scope:root" "principal:local" #f))

(reject assumption-state local
        `(assume "assumption:one" "scope:root" ,premise)
        'duplicate-assumption)
(reject state2 provider-adapter
        `(assume "assumption:x" "scope:root" ,premise)
        'principal-required)
(reject state2 local '(assume "assumption:x" "scope:root")
        'malformed-input)
;; The typed refusals the note names, each reachable.
(reject state2 local `(assume "assumption:bad" "scope:root" "not-an-artifact")
        'invalid-assumption)
(reject state2 local `(assume "" "scope:root" ,premise)
        'invalid-assumption)
(reject state2 local `(assume "assumption:bad" "scope:missing" ,premise)
        'invalid-assumption)

(define retired-assumption
  (accept assumption-state local
          `(retract "assumption:one" ,(ref "no longer believed"))))
(check 'retract-withdraws-with-its-reason
       (let ([assumption
              (state-entity retired-assumption
                            'assumption "assumption:one")])
         (list (entity-state assumption)
               (entity-field assumption 'reason)))
       (list 'retracted (ref "no longer believed")))
(reject retired-assumption local
        `(retract "assumption:one" ,(ref "again"))
        'assumption-not-held)
(reject retired-assumption local
        `(retract "assumption:missing" ,(ref "no"))
        'unknown-assumption)
(reject assumption-state local '(retract "assumption:one")
        'malformed-input)
(reject assumption-state local '(retract "assumption:one" "not-an-artifact")
        'invalid-retraction)

;; The empty environment is created with the session and needs nothing to
;; hold: a session that never assumes anything runs in it.
(check 'initialize-creates-the-empty-environment
       (let ([environment
              (state-entity state2 'environment "environment:root")])
         (list (entity-state environment)
               (entity-field environment 'parent)
               (entity-field environment 'assumptions)))
       (list 'active #f '()))

;; --- fork environments, at the unit layer -------------------------------
;;
;; A fork may name the premises its cell runs under: inherit the root, name
;; a recorded environment, or extend the root with assumptions the session
;; already holds. It may never mint a premise. research/ASSUMPTION-AUTHORITY.md.

(check 'a-fork-inherits-the-root-environment
       (entity-field
        (state-entity
         (accept state2 local (fork-payload fork-node "inherited" #f))
         'work-attempt "work:inherited")
        'environment)
       "environment:root")

(define extended-fork
  (accept assumption-state local
          (fork-payload fork-node "extended" '(extend "assumption:one"))))
(define extended-id
  (entity-field
   (state-entity extended-fork 'work-attempt "work:extended")
   'environment))
(check 'extending-a-fork-creates-a-child-environment
       (let ([environment
              (state-entity extended-fork 'environment extended-id)])
         (list (not (string=? extended-id "environment:root"))
               (entity-field environment 'parent)
               (entity-field environment 'assumptions)
               (entity-state environment)))
       (list #t "environment:root" '("assumption:one") 'active))

;; Naming is checked against the NON-root environment the fork above created:
;; naming "environment:root" would pass on an implementation that ignored the
;; id and returned the inherit default.
(check 'a-fork-may-name-a-recorded-environment
       (entity-field
        (state-entity
         (accept extended-fork local
                 (fork-payload fork-node "named" `(environment ,extended-id)))
         'work-attempt "work:named")
        'environment)
       extended-id)

(reject state2 local
        (fork-payload
         fork-node "missing" '(environment "environment:missing"))
        'invalid-fork)
(reject state2 local
        (fork-payload fork-node "empty" '(extend))
        'invalid-fork)
(reject state2 local
        (fork-payload
         fork-node "unheld" '(extend "assumption:missing"))
        'invalid-fork)
(reject state2 local
        (fork-payload
         fork-node "twice" '(extend "assumption:one" "assumption:one"))
        'invalid-fork)
(reject state2 local
        (fork-payload fork-node "bogus" '(bogus))
        'invalid-fork)
(reject retired-assumption local
        (fork-payload
         fork-node "retired" '(extend "assumption:one"))
        'invalid-fork)

(printf "PASS reducer: ~d checks, ~d events\n"
        checks
        (state-event-count tool-state12))
