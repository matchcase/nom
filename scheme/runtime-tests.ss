#!r6rs
(import (chezscheme)
        (nom client)
        (nom context)
        (nom domain)
        (nom policy)
        (nom provider)
        (nom reducer)
        (nom runtime)
        (nom store))

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'runtime-tests "check failed" name actual 'expected expected)))

(define (rejects? thunk)
  (guard [condition (else #t)]
    (thunk)
    #f))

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
(define database (cadr arguments))
(define workspace (caddr arguments))
(mkdir workspace)

(define store (create-store database "session:runtime"))
(define init
  (publish-artifact!
   store
   "text/plain; charset=utf-8"
   (string->utf8 "You are a careful coding assistant.")))
(define content
  (publish-artifact!
   store
   "text/plain; charset=utf-8"
   (string->utf8 "written by nom\n")))

(define limits
  (make-fold-limits 19000 10000 3000))
(define context-policy
  (make-context-policy "context:default" 32768 1 2 limits))
(define policy (make-default-policy))
(define budget (make-budget "budget:runtime" 10000000 'usd-micros))

(define adapter
  (make-scripted-provider-adapter
   "provider:fake"
   `((tool
      write-file
      ((path "result.txt")
       (content ,content)
       (expected (absent))
       (max-bytes 1000)))
     (answer "The file was written and verified."))))
(define route
  (make-route
   "route:coding"
   'coding
   "provider:fake"
   (provider-adapter-identity adapter)
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '(read-file list-files write-file apply-patch run-process git-status)
   2048
   '(pricing 1000 100 1250 2000 10)
   '(never)
   1))
(define runtime
  (make-runtime
   store
   (list adapter)
   (make-default-verifier)
   (lambda () 1000)))

(putenv "NOM_API_KEY" "must-not-reach-the-automatic-verifier")
(putenv "OPENAI_API_KEY" "must-not-reach-the-automatic-verifier-either")

(define initialized
  (runtime-submit!
   runtime
   "input:initialize"
   `(initialize
     ,workspace
     ,init
     ,policy
     (,route)
     ,budget
     "lineage:main"
     "scope:root")))
(check 'initialize (submission-status initialized) 'accepted)

(define user
  (runtime-publish-text! runtime "Create result.txt."))
(define sent
  (runtime-submit!
   runtime
   "input:message"
   `(send-message
     "scope:root"
     "message:user"
     ,user
     "request:root"
     "work:root"
     "continuation:root"
     "provider:root"
     coding
     (verification-contract
      (argv
       "sh"
       ("-c"
        "test -z \"${NOM_API_KEY-}\" && test -z \"${OPENAI_API_KEY-}\"")
       "."
       2000
       4096))
     1000000
     500000
     10)))
(check 'message (submission-status sent) 'accepted)

;; Preparation is synchronous. Dispatch commits Started, then the scripted
;; adapter runs on another thread; no provider can publish its terminal state
;; before the driver accepts the completion input.
(check 'compile-step
       (car (runtime-drive-one! runtime))
       'progress)
(define start-step (runtime-drive-one! runtime))
(check 'provider-start-step (car start-step) 'started)
(check 'provider-durably-started
       (entity-state
        (state-entity
         (runtime-state runtime)
         'provider-attempt
         "provider:root"))
       'started)
(check 'wait-retains-pending-adapter
       (runtime-wait! runtime 0)
       #t)

(define (drive-until predicate maximum)
  (let loop ([remaining maximum])
    (when (zero? remaining)
      (error 'runtime-tests "drive bound exhausted"
             (runtime-blockers runtime)))
    (if (predicate (runtime-state runtime))
        (runtime-state runtime)
        (begin
          (runtime-drive-until-blocked! runtime 100)
          (unless (predicate (runtime-state runtime))
            (runtime-wait! runtime 1000))
          (loop (- remaining 1))))))

(define (waiting-approval state)
  (find
   (lambda (approval)
     (eq? (entity-state approval) 'waiting))
   (state-entities state 'approval)))

(drive-until (lambda (state) (and (waiting-approval state) #t)) 20)
(define approval (waiting-approval (runtime-state runtime)))
(check 'approval-required (entity-state approval) 'waiting)
(check 'not-written-before-approval
       (file-exists? (string-append workspace "/result.txt"))
       #f)

;; A waiting approval must carry the operation it authorizes. Without this the
;; only inspectable rendering of a pending grant is its state, and a decision
;; nobody can read is not an authorization.
(define pending-approval-fields
  (let* ([pending (client-pending runtime)]
         [approvals (cadr (assq 'approvals (cddr pending)))])
    (list-ref (car approvals) 4)))
(define pending-operation
  (cadr (assq 'operation pending-approval-fields)))
(check 'pending-operation-tool
       (cadr (assq 'tool pending-operation))
       'write-file)
(check 'pending-operation-path
       (cadr (assq 'path (cadr (assq 'args pending-operation))))
       "result.txt")
(check 'pending-operation-containment
       (cadr (assq 'containment pending-operation))
       'path-checked)

(define granted
  (runtime-submit!
   runtime
   "input:grant"
   `(grant
     ,(entity-id approval)
     ,(entity-field approval 'execution-digest))))
(check 'grant (submission-status granted) 'accepted)

;; A client whose reply was lost must be able to resolve its own submission
;; rather than mint a fresh input id and apply the intent twice. The store has
;; always been idempotent per input id; what was missing was any way to ask.
(check 'input-status-applied
       (list-head (client-input-status runtime "input:grant") 3)
       '(input-status "input:grant" applied))
(check 'input-status-carries-the-recorded-result
       (list-ref (client-input-status runtime "input:grant") 4)
       (submission-result granted))
(check 'input-status-absent
       (client-input-status runtime "input:never-submitted")
       '(input-status "input:never-submitted" absent))

;; Resolving in-doubt is only useful if reusing the id is in fact safe, so the
;; property the client depends on is asserted here and not only in the store
;; suite: the same id with the same content is a duplicate, and the head does
;; not move.
(define head-after-grant
  (state-head-sequence (runtime-state runtime)))
(define regranted
  (runtime-submit!
   runtime
   "input:grant"
   `(grant
     ,(entity-id approval)
     ,(entity-field approval 'execution-digest))))
(check 'reused-input-id-is-a-duplicate
       (submission-status regranted)
       'duplicate)
(check 'reused-input-id-does-not-move-the-head
       (state-head-sequence (runtime-state runtime))
       head-after-grant)

(define (request-terminal? state)
  (let ([request
         (state-entity state 'work-request "request:root")])
    (and request
         (memq
          (entity-state request)
          '(completed failed cancelled)))))

(define final-state (drive-until request-terminal? 40))
(check 'request-completed
       (entity-state
        (state-entity final-state 'work-request "request:root"))
       'completed)
(check 'file-written
       (call-with-port
           (open-file-input-port
            (string-append workspace "/result.txt")
            (file-options)
            'block
            (native-transcoder))
         get-string-all)
       "written by nom\n")
(check 'effect-observed
       (entity-state
        (car (state-entities final-state 'effect-attempt)))
       'observed)
(check 'verification-passed
       (entity-state
        (car (state-entities final-state 'verification)))
       'passed)
(check 'no-live-adapters
       (runtime-live-operations runtime)
       '())
(check 'wait-reports-quiescence
       (runtime-wait! runtime 0)
       #f)
(define resumed-provider
  (find
   (lambda (provider)
     (and
      (not (string=? (entity-id provider) "provider:root"))
      (entity-field provider 'request-artifact)))
   (state-entities final-state 'provider-attempt)))
(define resumed-request
  (utf8->string
   (read-artifact
    store
    (entity-field resumed-provider 'request-artifact))))
(check 'tool-resume-goal-rendered-once
       (occurrences resumed-request "Create result.txt.")
       1)
(check 'tool-receipt-rendered-once
       (occurrences resumed-request "(effect-receipt ")
       1)
(check 'tool-resume-tail-rendered-once
       (occurrences resumed-request "(resume-outcome ")
       1)

;; A repository Makefile is data, not implicit execution authority.
(define verifier-marker (string-append workspace "/VERIFIER_MUST_NOT_RUN"))
(call-with-port
    (open-file-output-port
     (string-append workspace "/Makefile")
     (file-options no-fail)
     'block
     (native-transcoder))
  (lambda (port)
    (put-string
     port
     (string-append
      "test:\n\t@touch "
      verifier-marker
      "\n"))))
(define untrusted-tests
  ((make-default-verifier)
   store
   final-state
   (make-entity
    'verification
    "verification:untrusted-tests"
    0
    'running
    '((request "request:untrusted")
      (work "work:untrusted")
      (contract (verification-contract tests))
      (evidence #f)
      (reason #f)))
   (lambda () #f)))
(check 'untrusted-test-shortcut-fails-closed
       (car untrusted-tests)
       'failed)
(check 'untrusted-makefile-not-executed
       (file-exists? verifier-marker)
       #f)

(store-verify! store)
(runtime-close! runtime)

(define reopened-store
  (open-store database "session:runtime"))
(define reopened-runtime
  (make-runtime
   reopened-store
   (list (make-scripted-provider-adapter "provider:fake" '()))
   (make-default-verifier)
   (lambda () 1000)))
(check 'recovery
       (car (runtime-recover! reopened-runtime))
       'recovered)
(check 'replay-terminal
       (entity-state
        (state-entity
         (runtime-state reopened-runtime)
         'work-request
         "request:root"))
       'completed)
(runtime-close! reopened-runtime)

(define completion-store
  (create-store
   (string-append database ".completion")
   "session:runtime-completion"))
(define completion-init
  (publish-artifact!
   completion-store
   "text/plain; charset=utf-8"
   (string->utf8 "Queued completion recovery fixture.")))
(define completion-adapter
  (make-scripted-provider-adapter
   "provider:completion"
   '((answer "Completion must win before recovery."))))
(define completion-route
  (make-route
   "route:completion"
   'coding
   "provider:completion"
   (provider-adapter-identity completion-adapter)
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '()
   1024
   '(pricing 0 0 0 0 0)
   '(never)
   1))
(define completion-runtime
  (make-runtime
   completion-store
   (list completion-adapter)
   (make-default-verifier)
   (lambda () 1000)))
(runtime-submit!
 completion-runtime
 "input:completion-initialize"
 `(initialize
   ,workspace
   ,completion-init
   ,(make-default-policy)
   (,completion-route)
   ,(make-budget "budget:completion" 1000000 'usd-micros)
   "lineage:completion"
   "scope:completion"))
(define completion-user
  (runtime-publish-text! completion-runtime "Complete asynchronously."))
(runtime-submit!
 completion-runtime
 "input:completion-message"
 `(send-message
   "scope:completion"
   "message:completion"
   ,completion-user
   "request:completion"
   "work:completion"
   "continuation:completion"
   "provider:completion-attempt"
   coding
   (verification-contract none)
   100000
   100000
   1))
(runtime-drive-one! completion-runtime)
(runtime-drive-one! completion-runtime)
(check 'completion-enqueued
       (runtime-wait! completion-runtime 2000)
       #t)
(check 'completion-no-longer-live
       (runtime-live-operations completion-runtime)
       '())
(check 'recovery-rejects-queued-completion
       (rejects? (lambda () (runtime-recover! completion-runtime)))
       #t)
(let loop ([remaining 20])
  (let ([request
         (state-entity
          (runtime-state completion-runtime)
          'work-request
          "request:completion")])
    (unless
        (and request
             (memq (entity-state request) '(completed failed cancelled)))
      (when (zero? remaining)
        (error 'runtime-tests
               "completion fixture did not terminate"
               (runtime-blockers completion-runtime)))
      (runtime-drive-until-blocked! completion-runtime 100)
      (runtime-wait! completion-runtime 100)
      (loop (- remaining 1)))))
(check 'queued-completion-preserved
       (entity-state
        (state-entity
         (runtime-state completion-runtime)
         'work-request
         "request:completion"))
       'completed)
(runtime-close! completion-runtime)

(define race-store
  (create-store (string-append database ".race") "session:runtime-race"))
(define race-init
  (publish-artifact!
   race-store
   "text/plain; charset=utf-8"
   (string->utf8 "Runtime lock race fixture.")))
(define race-lock (make-mutex))
(define race-condition (make-condition))
(define race-entered? #f)
(define race-release? #f)
(define race-result #f)
(define race-publish-result #f)

(define (race-clock)
  (mutex-acquire race-lock)
  (set! race-entered? #t)
  (condition-broadcast race-condition)
  (let loop ()
    (unless race-release?
      (condition-wait race-condition race-lock)
      (loop)))
  (mutex-release race-lock)
  1000)

(define (race-reset!)
  (mutex-acquire race-lock)
  (set! race-entered? #f)
  (set! race-release? #f)
  (set! race-result #f)
  (set! race-publish-result #f)
  (mutex-release race-lock))

(define (race-wait-entered!)
  (mutex-acquire race-lock)
  (let loop ()
    (unless race-entered?
      (condition-wait race-condition race-lock)
      (loop)))
  (mutex-release race-lock))

(define (race-release!)
  (mutex-acquire race-lock)
  (set! race-release? #t)
  (condition-broadcast race-condition)
  (mutex-release race-lock))

(define (race-result-value)
  (mutex-acquire race-lock)
  (let ([value race-result])
    (mutex-release race-lock)
    value))

(define (race-result-set! value)
  (mutex-acquire race-lock)
  (set! race-result value)
  (condition-broadcast race-condition)
  (mutex-release race-lock))

(define (race-publish-result-value)
  (mutex-acquire race-lock)
  (let ([value race-publish-result])
    (mutex-release race-lock)
    value))

(define (race-publish-result-set! value)
  (mutex-acquire race-lock)
  (set! race-publish-result value)
  (condition-broadcast race-condition)
  (mutex-release race-lock))

(define race-runtime
  (make-runtime
   race-store
   (list adapter)
   (make-default-verifier)
   race-clock))
(runtime-submit!
 race-runtime
 "input:race-initialize"
 `(initialize
   ,workspace
   ,race-init
   ,(make-default-policy)
   (,(make-route
      "route:race"
      'coding
      "provider:fake"
      (provider-adapter-identity adapter)
      "endpoint:test"
      "model:test"
      "nom-canonical-v1"
      context-policy
      '(read-file)
      1024
      '(pricing 0 0 0 0 0)
      '(never)
      1))
   ,(make-budget "budget:race" 1000000 'usd-micros)
   "lineage:race"
   "scope:race"))

;; The driver is held inside its clock boundary. Recovery must not inspect or
;; mutate Started/live state until that complete driver turn releases.
(define recovery-drive-thread
  (fork-thread (lambda () (runtime-drive-one! race-runtime))))
(race-wait-entered!)
(define publish-thread
  (fork-thread
   (lambda ()
     (race-publish-result-set!
      (runtime-publish-text!
       race-runtime
       "Publication shares the driver/close boundary.")))))
(sleep (make-time 'time-duration 50000000 0))
(check 'publish-serialized-with-driver
       (race-publish-result-value)
       #f)
(define recovery-thread
  (fork-thread
   (lambda ()
     (race-result-set! (runtime-recover! race-runtime)))))
(sleep (make-time 'time-duration 50000000 0))
(check 'recover-serialized-with-driver (race-result-value) #f)
(race-release!)
(thread-join recovery-drive-thread)
(thread-join publish-thread)
(thread-join recovery-thread)
(check 'serialized-publication-completed
       (and (race-publish-result-value) #t)
       #t)
(check 'serialized-recovery-completed
       (car (race-result-value))
       'recovered)

;; Close observes the same lock discipline; it cannot close SQLite underneath
;; a driver turn that has already begun.
(race-reset!)
(define close-drive-result #f)
(define close-drive-thread
  (fork-thread
   (lambda ()
     (set! close-drive-result (runtime-drive-one! race-runtime)))))
(race-wait-entered!)
(define close-thread
  (fork-thread
   (lambda ()
     (runtime-close! race-runtime)
     (race-result-set! 'closed))))
(sleep (make-time 'time-duration 50000000 0))
(check 'close-serialized-with-driver (race-result-value) #f)
(race-release!)
(thread-join close-drive-thread)
(thread-join close-thread)
(check 'serialized-close-completed (race-result-value) 'closed)
(check 'driver-finished-before-close (car close-drive-result) 'idle)

;; BONE-4. A rejected delivery is recorded under its input id with the head
;; unchanged, so the obligation that produced it is never consumed. The driver
;; re-selects it, re-submits under the same stable driver id, and the store
;; answers `duplicate` carrying that same rejection -- which used to be scored
;; as progress, so the loop ran to its step bound instead of reporting what was
;; blocking it.
;;
;; Rather than corrupt state to make the reducer reject a real delivery, the id
;; the driver is about to use is poisoned before it gets there. Driver ids are
;; derived rather than random, which is what makes that possible -- and is also
;; exactly why the real defect repeats forever instead of resolving on the next
;; attempt.
(define spin-store
  (create-store (string-append database ".spin") "session:spin"))
(define spin-runtime
  (make-runtime
   spin-store
   ;; The same adapter object as the session above: `route` pins the adapter
   ;; identity, which covers the script, so a differently scripted adapter is
   ;; a different adapter and the attempt fails identity checks before it can
   ;; ever start.
   (list adapter)
   (make-default-verifier)
   (lambda () 1000)))
(define spin-init
  (publish-artifact!
   spin-store
   "text/plain; charset=utf-8"
   (string->utf8 "You are a careful coding assistant.")))
(runtime-submit!
 spin-runtime
 "input:initialize"
 `(initialize
   ,workspace ,spin-init ,policy (,route) ,budget "lineage:main" "scope:root"))
(define spin-user (runtime-publish-text! spin-runtime "Say nothing."))
(runtime-submit!
 spin-runtime
 "input:message"
 `(send-message
   "scope:root" "message:user" ,spin-user "request:root" "work:root"
   "continuation:root" "provider:root" coding
   (verification-contract (argv "sh" ("-c" "true") "." 2000 4096))
   1000000 500000 10))
(runtime-drive-one! spin-runtime)
(runtime-drive-one! spin-runtime)
(check 'spin-provider-started
       (entity-state
        (state-entity (runtime-state spin-runtime)
                      'provider-attempt "provider:root"))
       'started)

;; The exact id the driver will use to deliver this provider's terminal state.
(define spin-driver-id
  (derived-id 'input "session:spin" 'provider-terminal "provider:root"))

;; Submitted under the runtime's own identity, a provider-terminal is rejected:
;; that delivery requires a provider or recovery identity. Any rejection will
;; do. What matters is that one is now durable under the id the driver needs.
(define spin-poison
  (runtime-submit!
   spin-runtime
   spin-driver-id
   '(provider-terminal
     "provider:root" (completed (answer "message:x" #f ())) unknown)))
(check 'poisoned-id-is-rejected (submission-status spin-poison) 'rejected)
(check 'poison-carries-a-rejection (rejection? (submission-result spin-poison)) #t)

;; The driver now has a ready obligation whose delivery cannot be applied. It
;; must stop and report rather than run to its step bound.
;;
;; Note what this does and does not show. The poison payload is not the one the
;; driver computes, so the store answers `idempotency-conflict`, which was
;; already classified as an error before the repair -- this check passes either
;; way. It is here because it pins the reachable half of the mechanism: driver
;; ids are derived, so an id can be occupied before the driver reaches it.
;;
;; The repaired branch itself -- `duplicate` carrying a rejection is not
;; progress -- is covered separately below, because it needs the store to
;; answer `duplicate` rather than `idempotency-conflict`.
(runtime-wait! spin-runtime 2000)
(define spin-result (runtime-drive-until-blocked! spin-runtime 40))
(check 'unapplicable-delivery-stops-the-driver (car spin-result) 'drive-stopped)
(check 'and-reports-it-as-a-driver-error
       (car (list-ref spin-result 2))
       'driver-error)
(runtime-close! spin-runtime)

;; BONE-4, the repaired branch. The spin above stops for the wrong reason: the
;; store sees a payload it has not seen before under an occupied id and answers
;; `idempotency-conflict`, which was an error either way. What the repair
;; changes is the case where the store answers `duplicate` -- the id, identity,
;; schema and payload all match, so the store hands back a stored *rejection*
;; wearing a successful-looking status. That used to score as progress, and
;; because a rejection leaves the head unchanged the obligation stayed ready and
;; the driver re-selected it forever.
;;
;; Reproducing it needs a rejection recorded under everything the store compares
;; -- `binding-matches?` covers identity as well as payload, so a poison
;; submitted as the local principal can never become a duplicate of a delivery
;; the runtime makes. This submits as the runtime, with the payload
;; `drive-internal!` computes, under the id `driver-id` derives, before the
;; obligation exists. Nothing is corrupted: the reducer rejects it honestly with
;; `unknown-obligation`, and a rejection leaves the head where it was, so the
;; event numbering the obligation id is derived from is undisturbed.
;;
;; The id is discovered rather than hardcoded. One session is run as an oracle
;; to the point where the obligation is ready; a second session with the same id
;; in its own store runs the same script, and the driver is checked to arrive at
;; the same obligation. If the two ever diverge, the arrival check fails rather
;; than the test quietly passing against an id nothing will deliver.
(define (bone4-session suffix)
  (let* ([bone4-store
          (create-store (string-append database suffix) "session:bone4")]
         [bone4-init
          (publish-artifact!
           bone4-store
           "text/plain; charset=utf-8"
           (string->utf8 "You are a careful coding assistant."))]
         [session
          (make-runtime
           bone4-store
           (list adapter)
           (make-default-verifier)
           (lambda () 1000))])
    (runtime-submit!
     session
     "input:initialize"
     `(initialize
       ,workspace ,bone4-init ,policy (,route) ,budget "lineage:main"
       "scope:root"))
    (runtime-submit!
     session
     "input:message"
     `(send-message
       "scope:root" "message:user"
       ,(runtime-publish-text! session "Create result.txt.")
       "request:root" "work:root" "continuation:root" "provider:root" coding
       (verification-contract (argv "sh" ("-c" "true") "." 2000 4096))
       1000000 500000 10))
    session))

;; Compile, dispatch, then consume the scripted provider's completion. What is
;; ready afterwards is the `apply-provider-next` delivery, which `drive-internal!`
;; submits as `(deliver ID CLOCK)` -- and this runtime's clock is constant, so
;; the driver recomputes those bytes exactly.
(define (bone4-drive-to-provider-next session)
  (runtime-drive-one! session)
  (runtime-drive-one! session)
  (runtime-wait! session 2000)
  (runtime-drive-one! session)
  (let ([ready (ready-obligations (runtime-state session))])
    (and (= (length ready) 1)
         (eq? (obligation-kind (car ready)) 'apply-provider-next)
         (obligation-id (car ready)))))

(define bone4-oracle (bone4-session ".bone4-oracle"))
(define bone4-obligation (bone4-drive-to-provider-next bone4-oracle))
(check 'bone4-oracle-reaches-a-plain-delivery (string? bone4-obligation) #t)
(runtime-close! bone4-oracle)

(define bone4 (bone4-session ".bone4"))
(define bone4-poison
  (store-submit!
   (runtime-store bone4)
   (derived-id 'input "session:bone4" 'deliver bone4-obligation)
   (runtime-runtime-identity bone4)
   1
   `(deliver ,bone4-obligation 1000)
   (lambda (state input)
     (reduce state (runtime-runtime-identity bone4) input))))
(check 'bone4-poison-is-rejected (submission-status bone4-poison) 'rejected)
(check 'bone4-poison-needs-no-corruption
       (rejection-code (submission-result bone4-poison))
       'unknown-obligation)
(check 'bone4-poison-leaves-the-head-alone
       (state-head-sequence (runtime-state bone4))
       (state-head-sequence (submission-state bone4-poison)))

;; The driver arrives at the obligation whose delivery is already occupied.
(check 'bone4-driver-reaches-the-poisoned-obligation
       (bone4-drive-to-provider-next bone4)
       bone4-obligation)

;; One step, and it stops. Before the repair this ran to the bound: every pass
;; re-selected the same obligation, re-submitted the same bytes, and scored the
;; duplicate as progress.
(define bone4-result (runtime-drive-until-blocked! bone4 40))
(check 'duplicate-rejection-stops-the-driver (car bone4-result) 'drive-stopped)
(check 'on-the-first-step (cadr bone4-result) 1)
(define bone4-step (list-ref bone4-result 2))
(check 'reported-as-a-driver-error (car bone4-step) 'driver-error)
(check 'against-the-delivery-that-blocked (cadr bone4-step) 'apply-provider-next)
(check 'with-the-status-that-used-to-look-like-progress
       (caddr bone4-step)
       'duplicate)
(check 'carrying-the-stored-rejection
       (rejection-code (list-ref bone4-step 3))
       'unknown-obligation)
(runtime-close! bone4)

(printf "PASS runtime: ~d checks\n" checks)
