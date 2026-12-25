#!r6rs
(import (chezscheme)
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
    (error 'cancellation-tests "check failed" name actual 'expected expected)))

(define arguments (command-line))
(define database (cadr arguments))
(define workspace (caddr arguments))
(mkdir workspace)

(define (monotonic-ms)
  (let ([time (current-time 'time-monotonic)])
    (+ (* (time-second time) 1000)
       (quotient (time-nanosecond time) 1000000))))

(define short-wait
  (make-time 'time-duration 10000000 0))

(define (wait-until predicate maximum-ms)
  (let ([deadline (+ (monotonic-ms) maximum-ms)])
    (let loop ()
      (cond
       [(predicate) #t]
       [(>= (monotonic-ms) deadline) #f]
       [else
        (sleep short-wait)
        (loop)]))))

(define (contains? text needle)
  (let ([limit (- (string-length text) (string-length needle))])
    (let loop ([index 0])
      (and
       (<= index limit)
       (or
        (string=?
         (substring
          text index (+ index (string-length needle)))
         needle)
        (loop (+ index 1)))))))

(define store
  (create-store database "session:cancellation"))
(define init
  (publish-artifact!
   store "text/plain" (string->utf8 "Cancellation test.")))
(define context-policy
  (make-context-policy
   "context:cancellation"
   131072
   1
   8
   (make-fold-limits 100000 10000 62432)))
(define adapter
  (make-scripted-provider-adapter
   "provider:fake"
   '((tool
      run-process
      ((program "sh")
       (argv
        ("-c"
         "printf started > process-started; sleep 5"))
       (cwd ".")
       (timeout-ms 10000)
       (output-max 4096)
       (network #f))))))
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
   '(run-process)
   1024
   '(pricing 0 0 0 0 0)
   '(never)
   1))
(define runtime
  (make-runtime store (list adapter)))

(runtime-submit!
 runtime
 "input:initialize"
 `(initialize
   ,workspace
   ,init
   ,(make-default-policy)
   (,route)
   ,(make-budget "budget:cancellation" 1000000 'usd-micros)
   "lineage:main"
   "scope:root"))
(define user
  (runtime-publish-text! runtime "Run the cancellable process."))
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
   (verification-contract none)
   100000
   100000
   1))

(define (waiting-approval)
  (find
   (lambda (approval)
     (eq? (entity-state approval) 'waiting))
   (state-entities (runtime-state runtime) 'approval)))

(let loop ([remaining 50])
  (unless (waiting-approval)
    (when (zero? remaining)
      (error 'cancellation-tests
             "approval was not reached"
             (runtime-blockers runtime)))
    (runtime-drive-until-blocked! runtime 100)
    (runtime-wait! runtime 100)
    (loop (- remaining 1))))

(define approval (waiting-approval))
(runtime-submit!
 runtime
 "input:grant"
 `(grant
   ,(entity-id approval)
   ,(entity-field approval 'execution-digest)))

(define (started-effect)
  (find
   (lambda (effect)
     (eq? (entity-state effect) 'started))
   (state-entities (runtime-state runtime) 'effect-attempt)))

(let loop ([remaining 50])
  (unless (started-effect)
    (when (zero? remaining)
      (error 'cancellation-tests
             "effect was not started"
             (runtime-blockers runtime)))
    (runtime-drive-one! runtime)
    (loop (- remaining 1))))

(check 'process-launched
       (wait-until
        (lambda ()
          (file-exists?
           (string-append workspace "/process-started")))
        2000)
       #t)

(define cancellation-start (monotonic-ms))
(runtime-submit!
 runtime
 "input:cancel"
 '(cancel-scope "scope:root" "stop the live process"))

(define (effect-terminal?)
  (let ([effect
         (car
          (state-entities
           (runtime-state runtime) 'effect-attempt))])
    (memq
     (entity-state effect)
     '(observed in-doubt reconciled))))

(let loop ([remaining 50])
  (unless (and
           (effect-terminal?)
           (null? (runtime-live-operations runtime)))
    (when (zero? remaining)
      (error 'cancellation-tests
             "live effect did not stop"
             (runtime-blockers runtime)))
    (runtime-drive-until-blocked! runtime 100)
    (runtime-wait! runtime 100)
    (loop (- remaining 1))))

(check 'cancelled-quickly
       (< (- (monotonic-ms) cancellation-start) 3000)
       #t)
(check 'request-cancelled
       (entity-state
        (state-entity
         (runtime-state runtime)
         'work-request
         "request:root"))
       'cancelled)
(check 'effect-evidence-retained
       (entity-state
        (car
         (state-entities
          (runtime-state runtime) 'effect-attempt)))
       'observed)

(define receipt
  (car (state-entities (runtime-state runtime) 'receipt)))
(define output
  (entity-field receipt 'output-artifact))
(check 'adapter-observed-cancellation
       (and
        output
        (contains?
         (utf8->string (read-artifact store output))
         "(status cancelled)"))
       #t)

(store-verify! store)
(runtime-close! runtime)

;; Steering is a causal supersession, not a chat-only annotation. The first
;; callback remains live until its cancellation token observes the new steering
;; node; its stale terminal result is then replaced by a provider compiled from
;; the new head.
(define steering-database (string-append database ".steering"))
(define steering-workspace (string-append workspace "-steering"))
(mkdir steering-workspace)
(define steering-store
  (create-store steering-database "session:steering"))
(define steering-calls 0)
(define steering-first-started? #f)
(define steering-seen-in-recompile? #f)
(define steering-adapter
  (make-callback-provider-adapter
   "provider:steering"
   "provider:steering:v1"
   "deployment:local"
   #f
   #f
   (lambda (store state provider request-bytes cancellation?)
     (set! steering-calls (+ steering-calls 1))
     (if (= steering-calls 1)
         (begin
           (set! steering-first-started? #t)
           (let loop ([remaining 500])
             (cond
              [(cancellation?)
               (make-provider-execution
                (entity-field provider 'adapter)
                '(terminal
                  (cancelled superseded-by-steering)
                  (usage 0 0 0 0 0 0 (callback))))]
              [(zero? remaining)
               (make-provider-execution
                (entity-field provider 'adapter)
                '(terminal
                  (failed cancellation-not-observed)
                  (usage 0 0 0 0 0 0 (callback))))]
              [else
               (sleep short-wait)
               (loop (- remaining 1))])))
         (let* ([request-text (utf8->string request-bytes)]
                [_seen
                 (set! steering-seen-in-recompile?
                       (contains?
                        request-text
                        "STEERING-MUST-WIN"))]
                [answer
                 (publish-artifact!
                  store
                  "text/plain"
                  (string->utf8
                   "Final answer incorporates steering."))])
           (make-provider-execution
            (entity-field provider 'adapter)
            `(terminal
              (completed
               (answer
                "message:steering-final"
                ,answer
                ()))
              (usage 0 0 0 0 0 0 (callback)))))))))
(define steering-runtime
  (make-runtime steering-store (list steering-adapter)))
(define steering-init
  (runtime-publish-text!
   steering-runtime "Steering test."))
(define steering-route
  (make-route
   "route:steering"
   'coding
   "provider:steering"
   (provider-adapter-identity steering-adapter)
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '(read-file)
   1024
   '(pricing 0 0 0 0 0)
   '(never)
   1))
(runtime-submit!
 steering-runtime
 "input:steering:init"
 `(initialize
   ,steering-workspace
   ,steering-init
   ,(make-default-policy)
   (,steering-route)
   ,(make-budget "budget:steering" 1000000 'usd-micros)
   "lineage:steering"
   "scope:steering"))
(define steering-user
  (runtime-publish-text!
   steering-runtime "Start before I steer."))
(runtime-submit!
 steering-runtime
 "input:steering:message"
 `(send-message
   "scope:steering"
   "message:steering-user"
   ,steering-user
   "request:steering"
   "work:steering"
   "continuation:steering"
   "provider:steering-first"
   coding
   (verification-contract none)
   100000
   100000
   1))
(let loop ([remaining 50])
  (unless steering-first-started?
    (when (zero? remaining)
      (error 'cancellation-tests
             "steering provider did not start"))
    (runtime-drive-until-blocked! steering-runtime 100)
    (runtime-wait! steering-runtime 10)
    (loop (- remaining 1))))
(define steering-artifact
  (runtime-publish-text!
   steering-runtime "STEERING-MUST-WIN"))
(runtime-submit!
 steering-runtime
 "input:steering:steer"
 `(steer
   "scope:steering"
   "message:steering"
   ,steering-artifact
   "lineage:steering"))
(let loop ([remaining 100])
  (let ([request
         (state-entity
          (runtime-state steering-runtime)
          'work-request
          "request:steering")])
    (unless
        (and request
             (memq
              (entity-state request)
              '(completed failed cancelled)))
      (when (zero? remaining)
        (error 'cancellation-tests
               "steered request did not terminate"
               (runtime-blockers steering-runtime)))
      (runtime-drive-until-blocked! steering-runtime 100)
      (runtime-wait! steering-runtime 100)
      (loop (- remaining 1)))))
(check 'steering-caused-recompile steering-calls 2)
(check 'steering-visible-to-recompiled-provider
       steering-seen-in-recompile?
       #t)
(check 'steered-request-completed
       (entity-state
        (state-entity
         (runtime-state steering-runtime)
         'work-request
         "request:steering"))
       'completed)
(runtime-close! steering-runtime)

(printf "PASS cancellation: ~d checks\n" checks)
