(library (nom runtime)
  (export make-runtime
          runtime?
          runtime-store
          runtime-state
          runtime-local-principal
          runtime-runtime-identity
          runtime-recovery-identity
          runtime-submit!
          runtime-publish-bytes!
          runtime-publish-text!
          runtime-drive-one!
          runtime-drive-until-blocked!
          runtime-wait!
          runtime-recover!
          runtime-blockers
          runtime-live-operations
          runtime-close!
          make-default-verifier)
  (import (chezscheme)
          (nom artifact)
          (nom base)
          (nom context)
          (nom domain)
          (nom platform)
          (nom provider)
          (nom reducer)
          (nom store)
          (nom tools))

  (define-record-type (runtime raw-make-runtime runtime?)
    (fields store
            providers
            verifier
            clock
            local-principal
            runtime-identity
            recovery-identity
            queue-lock
            drive-lock
            effect-lock
            (mutable completions)
            (mutable live)
            (mutable closed?)))

  (define-record-type cancel-token
    (fields lock
            (mutable requested?)
            (mutable reason)))

  (define-record-type live-operation
    (fields id kind token))

  ;; LINEAGE and HEAD name the frame the pressured request is compiled in.
  ;; They used to be read back from the session instead, which was the same
  ;; answer for every cell while every cell shared one lineage. Now that a
  ;; delegated cell has its own frame, a child under pressure would have
  ;; folded the ROOT's history: the wrong frame, and one whose nodes the
  ;; child's request does not even carry.
  (define-record-type fold-pressure
    (fields route request-size trigger lineage head))

  (define-record-type fold-attempt-plan
    (fields attempt manual-generation))

  (define-record-type fold-schedule-source
    (fields route source source-key configuration latest))

  (define (cancel-token-request! token reason)
    (mutex-acquire (cancel-token-lock token))
    (unless (cancel-token-requested? token)
      (cancel-token-requested?-set! token #t)
      (cancel-token-reason-set! token reason))
    (mutex-release (cancel-token-lock token)))

  (define (cancel-token-active? token)
    (mutex-acquire (cancel-token-lock token))
    (let ([requested? (cancel-token-requested? token)])
      (mutex-release (cancel-token-lock token))
      requested?))

  (define (default-clock)
    (let ([time (current-time 'time-utc)])
      (+ (* (time-second time) 1000)
         (quotient (time-nanosecond time) 1000000))))

  (define (provider-table adapters)
    (ensure 'make-runtime
            (and (list? adapters)
                 (for-all provider-adapter? adapters))
            "provider registry must contain adapters"
            adapters)
    (let ([sorted
           (list-sort
            (lambda (left right)
              (string<?
               (provider-adapter-id left)
               (provider-adapter-id right)))
            adapters)])
      (ensure 'make-runtime
              (let loop ([rest sorted] [prior #f])
                (cond
                 [(null? rest) #t]
                 [(and prior
                       (string=?
                        prior
                        (provider-adapter-id (car rest))))
                  #f]
                 [else
                  (loop
                   (cdr rest)
                   (provider-adapter-id (car rest)))]))
              "duplicate provider adapter ID")
      (map
       (lambda (adapter)
         (cons (provider-adapter-id adapter) adapter))
       sorted)))

  (define (bytevectors-append values)
    (let* ([length
            (apply + 0 (map bytevector-length values))]
           [result (make-bytevector length)])
      (let loop ([rest values] [offset 0])
        (if (null? rest)
            result
            (let ([bytes (car rest)])
              (bytevector-copy!
               bytes 0 result offset (bytevector-length bytes))
              (loop
               (cdr rest)
               (+ offset (bytevector-length bytes))))))))

  (define (verification-evidence! store label result)
    (let ([bytes
           (bytevectors-append
            (list
             (string->utf8
              (string-append
               "NOM-VERIFICATION/1\n"
               label
               "\n"
               (canonical-string
                `(process
                  (status ,(process-result-status result))
                  (exit-code ,(process-result-exit-code result))
                  (signal ,(process-result-signal result))
                  (truncated
                   ,(process-result-truncated? result))
                  (duration-ms
                   ,(process-result-duration-ms result))))
               "\n-- STDOUT --\n"))
             (process-result-stdout result)
             (string->utf8 "\n-- STDERR --\n")
             (process-result-stderr result)))])
      (publish-artifact!
       store
       "application/vnd.nom.verification"
       bytes
       (bytevector-length bytes))))

  (define (verification-error! store message)
    (publish-artifact!
     store
     "text/plain; charset=utf-8"
     (string->utf8
      (string-append "verification failed: " message))))

  (define (verification-command workspace contract)
    (cond
     [(equal? contract '(verification-contract tests))
      ;; Repository-discovered build files are untrusted code. Until a
      ;; containment adapter can enforce filesystem/network authority, nom
      ;; never auto-executes them. A principal may instead provide the exact
      ;; argv contract below; that durable authenticated command is the
      ;; explicit authority grant.
      #f]
     [(and (list? contract)
           (= (length contract) 2)
           (eq? (car contract) 'verification-contract)
           (list? (cadr contract))
           (= (length (cadr contract)) 6)
           (eq? (car (cadr contract)) 'argv))
      (let* ([spec (cadr contract)]
             [cwd-relative (list-ref spec 3)])
        (list
         (list-ref spec 1)
         (list-ref spec 2)
         cwd-relative
         (list-ref spec 4)
         (list-ref spec 5)))]
     [else #f]))

  (define (make-default-verifier)
    (lambda (store state verification cancellation?)
      (let* ([session
              (state-entity
               state 'session (state-session-id state))]
             [workspace
              (canonical-directory
               (entity-field session 'workspace))]
             [contract (entity-field verification 'contract)])
        (guard
            [condition
             (else
              `(failed
                ,(verification-error!
                  store (condition-message condition))
                (adapter-error ,(condition-message condition))))]
          (cond
           [(equal? contract '(verification-contract none))
            `(passed
              ,(publish-artifact!
                store
                "text/plain; charset=utf-8"
                (string->utf8 "verification explicitly disabled"))
              explicitly-disabled)]
           [else
            (let ([command
                   (verification-command workspace contract)])
              (if (not command)
                  `(failed
                    ,(verification-error!
                      store
                      "no executable verification command")
                    unsupported-verification-contract)
                  (let* ([result
                          (with-workspace-lease
                           workspace
                           (lambda ()
                             (with-workspace-directory
                              workspace
                              (list-ref command 2)
                              (lambda (cwd)
                                (run-argv/cancellable
                                 (list-ref command 0)
                                 (list-ref command 1)
                                 cwd
                                 (list-ref command 3)
                                 (list-ref command 4)
                                 cancellation?)))))]
                         [evidence
                          (verification-evidence!
                           store
                           (canonical-string contract)
                           result)]
                         [passed?
                          (and
                           (eq? (process-result-status result) 'exited)
                           (= (process-result-exit-code result) 0)
                           (not
                            (process-result-truncated? result)))])
                    `(,(if passed? 'passed 'failed)
                      ,evidence
                      ,(if passed?
                           'command-passed
                           `(command-failed
                             ,(process-result-status result)
                             ,(process-result-exit-code result)))))))])))))

  (define (make-runtime store adapters . maybe-verifier-and-clock)
    (ensure 'make-runtime (store? store) "invalid durable store" store)
    (ensure 'make-runtime
            (<= (length maybe-verifier-and-clock) 2)
            "expected optional verifier and clock")
    (let ([verifier
           (if (pair? maybe-verifier-and-clock)
               (car maybe-verifier-and-clock)
               (make-default-verifier))]
          [clock
           (if (= (length maybe-verifier-and-clock) 2)
               (cadr maybe-verifier-and-clock)
               default-clock)])
      (ensure 'make-runtime
              (procedure? verifier)
              "verifier must be a procedure")
      (ensure 'make-runtime
              (procedure? clock)
              "clock must be a procedure")
      (raw-make-runtime
       store
       (provider-table adapters)
       verifier
       clock
       (make-local-principal "principal:local")
       (make-runtime-identity
        "runtime:local"
        "runtime:chez:v1"
        "deployment:local")
       (make-recovery-identity "recovery:local")
       (make-mutex)
       (make-mutex)
       (make-mutex)
       '()
       '()
       #f)))

  (define (check-runtime who value)
    (ensure who
            (and (runtime? value) (not (runtime-closed? value)))
            "runtime is closed or invalid"
            value))

  (define (runtime-state value)
    (check-runtime 'runtime-state value)
    (store-state (runtime-store value)))

  (define (runtime-provider value id)
    (let ([entry (assoc id (runtime-providers value))])
      (and entry (cdr entry))))

  (define (runtime-publish-bytes! runtime mime bytes . maybe-limit)
    (check-runtime 'runtime-publish-bytes! runtime)
    (mutex-acquire (runtime-drive-lock runtime))
    (dynamic-wind
        (lambda () (void))
        (lambda ()
          ;; Close may have won after the caller's first check but before this
          ;; publication acquired the shared runtime boundary.
          (check-runtime 'runtime-publish-bytes! runtime)
          (apply
           publish-artifact!
           (runtime-store runtime)
           mime
           bytes
           maybe-limit))
        (lambda ()
          (mutex-release (runtime-drive-lock runtime)))))

  (define (runtime-publish-text! runtime text)
    (check-runtime 'runtime-publish-text! runtime)
    (ensure 'runtime-publish-text!
            (string? text)
            "expected text"
            text)
    (runtime-publish-bytes!
     runtime "text/plain; charset=utf-8" (string->utf8 text)))

  (define (runtime-submit-as! runtime input-id identity payload)
    (check-runtime 'runtime-submit! runtime)
    (let* ([durable-payload (command->datum payload)]
           [submission
            (store-submit!
             (runtime-store runtime)
             input-id
             identity
             1
             durable-payload
             (lambda (state input)
               (reduce state identity input)))])
      (when (memq
             (submission-status submission)
             '(accepted duplicate))
        (signal-cancelled-live! runtime (runtime-state runtime)))
      submission))

  (define (runtime-submit! runtime input-id payload)
    (check-runtime 'runtime-submit! runtime)
    ;; Client mutations share the drive lock with the CPS driver so the
    ;; capacity preflight and its durable commit observe one state.
    (mutex-acquire (runtime-drive-lock runtime))
    (dynamic-wind
        (lambda () (void))
        (lambda ()
          (when
              (and
               (pair? payload)
               (memq (car payload)
                     '(initialize pin revise-configuration)))
            (let* ([state (runtime-state runtime)]
                   [identity (runtime-local-principal runtime)]
                   [decision (reduce state identity payload)])
              (when (transition? decision)
                (let* ([batch
                        (materialize-transition
                         state input-id decision)]
                       [candidate (apply-batch state batch)])
                  (validate-provider-capacity!
                   (runtime-store runtime)
                   candidate)))))
          (runtime-submit-as!
           runtime
           input-id
           (runtime-local-principal runtime)
           payload))
        (lambda ()
          (mutex-release (runtime-drive-lock runtime)))))

  (define (driver-id runtime phase . values)
    (apply
     derived-id
     'input
     (store-session-id (runtime-store runtime))
     phase
     values))

  ;; `duplicate` normally means the work already landed, which is progress.
  ;; It means the opposite when the recorded result is a rejection.
  ;;
  ;; `commit-rejection!` stores a rejection under its input id with the head
  ;; unchanged, so the obligation that produced it is never consumed. The driver
  ;; re-selects it, re-submits under the same stable driver id, and gets
  ;; `duplicate` carrying that same rejection -- forever. Scoring that as
  ;; progress is what let `runtime-drive-until-blocked!` spin all the way to its
  ;; 10,000-step bound instead of reporting the rejection that was blocking it.
  ;;
  ;; The status alone cannot decide this, because the distinction is in the
  ;; result. A first rejection arrives as status `rejected` and was already an
  ;; error; only its duplicate wore a successful-looking status.
  (define (submission-step operation submission)
    (let ([status (submission-status submission)]
          [result (submission-result submission)])
      (if (and (memq status '(accepted duplicate))
               (not (rejection? result)))
          `(progress ,operation ,status ,result)
          `(driver-error ,operation ,status ,result))))

  (define (with-queue-lock runtime thunk)
    (mutex-acquire (runtime-queue-lock runtime))
    (dynamic-wind
        (lambda () (void))
        thunk
        (lambda () (mutex-release (runtime-queue-lock runtime)))))

  (define (register-live! runtime id kind token)
    (with-queue-lock
     runtime
     (lambda ()
       (ensure 'runtime
               (not
                (exists
                 (lambda (operation)
                   (string=?
                    id (live-operation-id operation)))
                 (runtime-live runtime)))
               "operation is already live"
               id)
       (runtime-live-set!
        runtime
        (cons
         (make-live-operation id kind token)
         (runtime-live runtime))))))

  (define (enqueue-completion! runtime id completion)
    (with-queue-lock
     runtime
     (lambda ()
       (runtime-live-set!
        runtime
        (remp
         (lambda (operation)
           (string=?
            (live-operation-id operation) id))
         (runtime-live runtime)))
       (runtime-completions-set!
        runtime
        (append
         (runtime-completions runtime)
         (list completion))))))

  (define (remove-live! runtime id)
    (with-queue-lock
     runtime
     (lambda ()
       (runtime-live-set!
        runtime
        (remp
         (lambda (operation)
           (string=?
            (live-operation-id operation)
            id))
         (runtime-live runtime))))))

  (define (pop-completion! runtime)
    (with-queue-lock
     runtime
     (lambda ()
       (let ([values (runtime-completions runtime)])
         (and
          (pair? values)
          (begin
            (runtime-completions-set! runtime (cdr values))
            (car values)))))))

  (define (runtime-live-operations runtime)
    (check-runtime 'runtime-live-operations runtime)
    (with-queue-lock
     runtime
     (lambda ()
       (map
        (lambda (operation)
          `(,(live-operation-id operation)
            ,(live-operation-kind operation)))
        (list-sort
         (lambda (left right)
           (string<?
            (live-operation-id left)
            (live-operation-id right)))
         (runtime-live runtime))))))

  (define (scope-cancellation-reason state scope-id)
    (let ([scope
           (and
            scope-id
            (state-entity state 'scope scope-id))])
      (and
       scope
       (not (eq? (entity-state scope) 'active))
       `(scope
         ,scope-id
         ,(entity-state scope)
         ,(entity-field scope 'reason)))))

  (define (operation-cancellation-reason state operation)
    (let ([id (live-operation-id operation)])
      (case (live-operation-kind operation)
        [(provider)
         (let ([provider
                (state-entity state 'provider-attempt id)])
           (and
            provider
            (or
             (and
              (memq
               (entity-state provider)
               '(cancelled-before-start cancelled-after-start))
              `(provider ,id ,(entity-state provider)))
             (and
              (eq? (entity-state provider) 'started)
              (guard
                  [condition (else #f)]
                (let ([session
                       (state-entity
                        state
                        'session
                        (state-session-id state))])
                  (and
                   session
                   (steering-after-context-head?
                    state
                    (entity-field session 'lineage)
                    (entity-field provider 'context-head)
                    (entity-field provider 'scope)))))
              `(provider ,id superseded-by-steering))
             (scope-cancellation-reason
              state (entity-field provider 'scope)))))]
        [(effect)
         (let ([effect
                (state-entity state 'effect-attempt id)])
           (and
            effect
            (or
             (and
              (eq? (entity-state effect) 'aborted-before-start)
              `(effect ,id aborted-before-start))
             (scope-cancellation-reason
              state (entity-field effect 'scope))
             (let ([work
                    (state-entity
                     state
                     'work-attempt
                     (entity-field effect 'work))])
               (and
                work
                (eq? (entity-state work) 'cancelled)
                `(work
                  ,(entity-id work)
                  cancelled
                  ,(entity-field work 'terminal-reason)))))))]
        [(verification)
         (let* ([verification
                 (state-entity state 'verification id)]
                [request
                 (and
                  verification
                  (state-entity
                   state
                   'work-request
                   (entity-field verification 'request)))])
           (and
            request
            (or
             (and
              (eq? (entity-state request) 'cancelled)
              `(request ,(entity-id request) cancelled))
             (scope-cancellation-reason
              state (entity-field request 'scope)))))]
        [else #f])))

  (define (signal-cancelled-live! runtime state)
    (with-queue-lock
     runtime
     (lambda ()
       (for-each
        (lambda (operation)
          (let ([reason
                 (operation-cancellation-reason
                  state operation)])
            (when reason
              (when (getenv "NOM_DEBUG_CANCEL")
                (fprintf (current-error-port)
                         "DBG cancel-live op=~a reason=~s~n"
                         (live-operation-id operation)
                         reason))
              (cancel-token-request!
               (live-operation-token operation)
               reason))))
        (runtime-live runtime)))))

  (define (spawn-operation! runtime id kind thunk on-error)
    (let ([token (make-cancel-token (make-mutex) #f #f)])
      (register-live! runtime id kind token)
      (guard
          [condition
           (else
            ;; Thread creation and cancellation setup are part of launch. A
            ;; failed launch must not leave an unowned live handle.
            (remove-live! runtime id)
            (raise condition))]
        ;; Close the start/register race: cancellation may commit after Started
        ;; but before the live handle enters the table.
        (signal-cancelled-live! runtime (runtime-state runtime))
        (fork-thread
         (lambda ()
           (let ([completion
                  (guard
                      [outer
                       (else
                        ;; `on-error` may itself fail while publishing
                        ;; evidence. Still remove the live owner and surface a
                        ;; typed driver completion; durable Started state can
                        ;; then be resolved by recovery.
                        `(operation-completion-failed
                          ,id
                          ,kind
                          ,(condition-message outer)))]
                    (guard
                        [condition
                         (else
                          (on-error
                           (condition-message condition)))]
                      (thunk token)))])
             (enqueue-completion! runtime id completion)))))
      `(started ,kind ,id)))

  (define (completion-provider runtime provider-id execution)
    (let ([action (provider-execution-action execution)])
      (case (and (pair? action) (car action))
        [(terminal)
         (let ([submission
                (runtime-submit-as!
                 runtime
                 (driver-id runtime 'provider-terminal provider-id)
                 (provider-execution-identity execution)
                 `(provider-terminal
                   ,provider-id
                   ,(cadr action)
                   ,(caddr action)))])
           (submission-step 'provider-terminal submission))]
        [(hang crash)
         `(external-incomplete
           provider
           ,provider-id
           ,(car action)
           ,(cadr action))]
        [else
         `(driver-error
           provider-completion
           malformed-action
           ,provider-id)])))

  (define (completion-effect runtime effect-id execution)
    (let ([submission
           (runtime-submit-as!
            runtime
            (driver-id runtime 'effect-terminal effect-id)
            (effect-execution-identity execution)
            `(effect-terminal
              ,effect-id
              ,(effect-execution-outcome execution)))])
      (submission-step 'effect-terminal submission)))

  (define (completion-verification runtime verification-id result)
    (let ([submission
           (runtime-submit-as!
            runtime
            (driver-id
             runtime 'verification-terminal verification-id)
            (runtime-runtime-identity runtime)
            `(verification-terminal ,verification-id ,result))])
      (submission-step 'verification-terminal submission)))

  (define (handle-completion! runtime completion)
    (case (and (pair? completion) (car completion))
      [(provider-completion)
       (completion-provider
        runtime (cadr completion) (caddr completion))]
      [(effect-completion)
       (completion-effect
        runtime (cadr completion) (caddr completion))]
      [(verification-completion)
       (completion-verification
        runtime (cadr completion) (caddr completion))]
      [(operation-completion-failed)
       `(driver-error
         operation-completion-failed
         ,(cadr completion)
         ,(caddr completion)
         ,(cadddr completion))]
      [else
       `(driver-error completion malformed ,completion)]))

  (define (launch-provider! runtime provider-id adapter)
    (let ([snapshot (runtime-state runtime)])
      (spawn-operation!
       runtime
       provider-id
       'provider
       (lambda (token)
         `(provider-completion
           ,provider-id
           ,(invoke-provider!
             (runtime-store runtime)
             snapshot
             provider-id
             adapter
             (lambda ()
               (cancel-token-active? token)))))
       (lambda (message)
         `(provider-completion
           ,provider-id
           ,(make-provider-execution
             (provider-adapter-identity adapter)
             `(terminal
               (failed (adapter-error ,message))
               unknown)))))))

  (define (launch-effect! runtime effect-id)
    (let* ([snapshot (runtime-state runtime)]
           [effect
            (state-entity
             snapshot 'effect-attempt effect-id)]
           [identity (entity-field effect 'adapter)])
      (spawn-operation!
       runtime
       effect-id
       'effect
       (lambda (token)
         (mutex-acquire (runtime-effect-lock runtime))
         (dynamic-wind
             (lambda () (void))
             (lambda ()
               `(effect-completion
                 ,effect-id
                 ,(execute-effect!
                   (runtime-store runtime)
                   snapshot
                   effect-id
                   (lambda ()
                     (cancel-token-active? token)))))
             (lambda ()
               (mutex-release (runtime-effect-lock runtime)))))
       (lambda (message)
         (let* ([receipt
                 (runtime-publish-text!
                  runtime
                  (string-append
                   "effect adapter crashed: "
                   message))]
                [data
                 `(receipt
                   ,receipt
                   #f
                   ()
                   ()
                   ()
                   adapter-crash)])
           `(effect-completion
             ,effect-id
             ,(make-effect-execution
               identity
               `(indeterminate
                 (adapter-crash ,message ,data)))))))))

  (define (launch-verification! runtime verification-id)
    (let* ([snapshot (runtime-state runtime)]
           [verification
            (state-entity
             snapshot 'verification verification-id)])
      (spawn-operation!
       runtime
       verification-id
       'verification
       (lambda (token)
         `(verification-completion
           ,verification-id
           ,((runtime-verifier runtime)
             (runtime-store runtime)
             snapshot
             verification
             (lambda ()
               (cancel-token-active? token)))))
       (lambda (message)
         `(verification-completion
           ,verification-id
           (failed
            ,(verification-error!
              (runtime-store runtime)
              message)
            (verifier-crash ,message)))))))

  (define cancellation-kinds
    '(cancel-work cancel-await cancel-fold close-scope))

  (define (cancellation-obligation? obligation)
    (memq (obligation-kind obligation) cancellation-kinds))

  (define (fold-obligation? state obligation)
    (let ([data (obligation-payload obligation)])
      (case (obligation-kind obligation)
        [(validate-fold-candidate cancel-fold)
         (and
          (list? data)
          (>= (length data) 2)
          (eq? (car data) 'fold))]
        [(compile-provider-request provider-dispatch apply-provider-next)
         (and
          (list? data)
          (>= (length data) 2)
          (eq? (car data) 'provider)
          (let ([provider
                 (state-entity
                  state 'provider-attempt (cadr data))])
            (and
             provider
             (eq?
              (entity-field provider 'consumer-kind)
              'fold-generation))))]
        [else #f])))

  ;; Lineages whose fold is waiting on its own provider round trip. Only
  ;; `generating' qualifies: a `requested' or `candidate' fold has a ready
  ;; obligation of its own and is selected ahead of everything below, so it
  ;; occupies a step rather than time. Requiring the provider to be unobserved
  ;; keeps the hold owed a completion -- a settled provider has one queued, and
  ;; a crashed one is answered by `spawn-operation!'s failure path -- so the
  ;; hold can never outlive the fold it is waiting for.
  (define (folding-lineages state)
    (fold-left
     (lambda (held fold)
       (if (and
            (eq? (entity-state fold) 'generating)
            (let ([provider
                   (state-entity
                    state 'provider-attempt
                    (entity-field fold 'provider))])
              (and provider (eq? (entity-state provider) 'started))))
           (cons (entity-field fold 'lineage) held)
           held))
     '()
     (state-entities state 'fold-request)))

  ;; What a generating fold holds: the turns a cell would spend waiting for it.
  ;;
  ;; BONE-16 held two steps, the two that extend the lineage being folded --
  ;; tool dispatches and non-fold turns -- because a *rebase* had to be
  ;; validated against a lineage that had stopped moving. Anything appended
  ;; while the summary generated made the source stale and the fold died
  ;; `rebase-bound-exceeded'. Step 5(c) appends instead, and an append cannot
  ;; go stale: whatever arrives is simply not covered by the summary and stays
  ;; in the view. The dispatch hold went with the rebase that needed it, and
  ;; tools now run throughout a fold.
  ;;
  ;; The turn hold has a second justification that the append does not touch. A
  ;; cell over its context allowance cannot get anything from a turn: it is
  ;; refused `context-exhausted' and spends one of the four corrections it is
  ;; given, and no number of them can succeed until the summary lands. Observed
  ;; here: a cell burned all four and failed with its own rescue still in
  ;; flight. The fold's own turn is never held; it is what the hold waits for.
  ;;
  ;; It is coarser than the fact it is protecting -- a lineage past the fold
  ;; trigger but still under its allowance would have taken the turn fine, and
  ;; pays a round trip of latency for nothing. The precise rule is "hold a turn
  ;; that `context-exhaustion' would refuse", which means evaluating the
  ;; refusal here rather than at the reducer. That belongs with the summary
  ;; effect, which is where the relief stops being a fold at all.
  (define (fold-turn-held? state held obligation)
    (and
     (pair? held)
     (eq? (obligation-kind obligation) 'compile-provider-request)
     (not (fold-obligation? state obligation))
     (let ([payload (obligation-payload obligation)])
       (and
        (list? payload)
        (>= (length payload) 5)
        (member (list-ref payload 4) held)
        #t))))

  ;; What a summary waits for is somewhere to land. Activation appends, so the
  ;; lineage head has to be protocol-closed: a summary between an assistant
  ;; message and the tool results it is waiting for breaks the exchange, and
  ;; `activate-fold' refuses it. `select-fold-source' already declines to
  ;; select against an open head, but a summary is a provider round trip and
  ;; the request behind it keeps taking turns -- so the head that was closed
  ;; when the source was chosen is routinely open when the candidate arrives.
  ;;
  ;; Holding the candidate is what makes that a wait instead of a loss. The
  ;; summary is already written and already paid for, and it covers a fixed set
  ;; of nodes wherever it lands; nothing about it goes stale while the head is
  ;; busy. Taking the obligation anyway would refuse it `head-not-protocol-
  ;; closed', supersede the fold, and buy the identical summary a second time.
  ;;
  ;; This replaces BONE-16's stop-the-world hold, which held the two steps that
  ;; extend a folding lineage -- every tool dispatch and every non-fold turn --
  ;; for the whole round trip. That hold existed because a *rebase* had to be
  ;; validated against a lineage that had stopped moving: anything appended
  ;; while the summary generated made the source stale and the fold died
  ;; `rebase-bound-exceeded'. An append has no such requirement. Whatever
  ;; arrives during generation is simply not covered by the summary and stays
  ;; in the view, so the session keeps running tools and taking turns
  ;; throughout, and only the landing waits. The cost of the old hold was a
  ;; whole session stopping for a provider round trip; the cost of this one is
  ;; a summary applied one step later than it could have been.
  (define (fold-activation-held? state obligation)
    (and
     (eq? (obligation-kind obligation) 'validate-fold-candidate)
     (let* ([data (obligation-payload obligation)]
            [fold
             (and (list? data)
                  (>= (length data) 2)
                  (eq? (car data) 'fold)
                  (state-entity state 'fold-request (cadr data)))]
            [lineage (and fold (entity-field fold 'lineage))]
            [head (and lineage (state-context-head state lineage))]
            [node (and head (state-entity state 'context-node head))])
       (and node
            (not (protocol-boundary-closed? state node))))))

  (define (select-ready state)
    (let ([ready (ready-obligations state)])
      (or (find cancellation-obligation? ready)
          (and
           (active-fold? state)
           (find
            (lambda (obligation)
              (and
               (fold-obligation? state obligation)
               ;; The fold's own obligations are selected ahead of
               ;; everything, so a held activation has to be excluded here
               ;; too -- otherwise the priority takes the very obligation
               ;; the hold is waiting to defer, and the turn that would
               ;; close the head never runs.
               (not (fold-activation-held? state obligation))))
            ready))
          ;; A fold is an asynchronous continuation, not a stop-the-world
          ;; phase. Once its provider is live there may be no ready fold
          ;; obligation; unrelated cells must continue from the current head,
          ;; and so must the cell being folded. Whatever they append is not
          ;; covered by the summary in flight and stays in the view.
          ;;
          ;; The only step that waits is the fold's own landing, which needs a
          ;; protocol-closed head -- see `fold-activation-held?'.
          (let ([held (folding-lineages state)])
            (find
             (lambda (obligation)
               (and
                (not (fold-activation-held? state obligation))
                (not (fold-turn-held? state held obligation))))
             ready)))))

  (define (compile-failed! runtime obligation provider-id reason)
    (submission-step
     'provider-compile-failed
     (runtime-submit-as!
      runtime
      (driver-id
       runtime 'provider-compile-failed (obligation-id obligation))
      (runtime-runtime-identity runtime)
      `(provider-compile-failed
        ,(obligation-id obligation)
        ,provider-id
        ,reason))))

  (define (condition-datum condition)
    `(,(condition-message condition)
      ,(if (irritants-condition? condition)
           (filter canonical-datum? (condition-irritants condition))
           '())))

  (define (drive-compile! runtime state obligation)
    (let* ([payload (obligation-payload obligation)]
           [provider-id
            (and (list? payload)
                 (>= (length payload) 2)
                 (cadr payload))]
           [provider
            (and provider-id
                 (state-entity
                  state 'provider-attempt provider-id))]
           [route
            (and provider
                 (state-entity
                  state 'route (entity-field provider 'route)))]
           [adapter
            (and route
                 (runtime-provider
                  runtime (entity-field route 'provider)))])
      (cond
       [(not (and provider-id provider route))
        (compile-failed!
         runtime obligation
         (or provider-id "provider:unknown")
         '(invalid-compile-owner))]
       [(not adapter)
        (compile-failed!
         runtime obligation provider-id
         `(missing-provider-adapter
           ,(entity-field route 'provider)))]
       ;; A cell resting on a retracted premise has no consistent basis for
       ;; new work: refuse rather than quietly amnesing the nodes the cascade
       ;; dropped, so the state is legible and a principal can fork onto a
       ;; consistent environment. research/ASSUMPTION-AUTHORITY.md section 4.
       [(cell-inconsistency state (entity-field provider 'consumer-id))
        => (lambda (inconsistency)
             (compile-failed!
              runtime obligation provider-id
              `(assumption-retracted ,@inconsistency)))]
       [else
        (guard
            [condition
             (else
              ;; condition-datum is total over error conditions; the durable
              ;; path filters through canonical-datum? downstream, so the
              ;; debug line reads the same safe accessor rather than
              ;; condition-irritants, which raises on conditions that lack
              ;; an &irritants component.
              (when (getenv "NOM_DEBUG_CONTEXT")
                (fprintf (current-error-port)
                         "DBG COMPILE-FAIL msg=~s datum=~s~n"
                         (condition-message condition)
                         (condition-datum condition)))
              (compile-failed!
               runtime obligation provider-id
               `(compile-error ,(condition-datum condition))))]
          (let* ([prepared
                  (compile-provider-request!
                   (runtime-store runtime)
                   state
                   obligation
                   adapter)]
                 [submission
                  (runtime-submit-as!
                   runtime
                   (driver-id
                    runtime
                    'provider-prepared
                    (obligation-id obligation))
                   (runtime-runtime-identity runtime)
                   `(provider-prepared
                     ,(obligation-id obligation)
                     ,(provider-preparation-provider-id prepared)
                     ,(provider-preparation-request-artifact prepared)
                     ,(provider-preparation-prefix-key prepared)
                     ,(provider-preparation-adapter-identity prepared)
                     ,(provider-preparation-reservation-id prepared)
                     ,(provider-preparation-maximum-micros prepared)
                     ,(provider-preparation-context-digest prepared)))])
            (submission-step 'provider-prepared submission)))])))

  (define (drive-provider-dispatch! runtime state obligation)
    (let* ([payload (obligation-payload obligation)]
           [provider-id
            (and (list? payload)
                 (= (length payload) 3)
                 (eq? (car payload) 'provider)
                 (cadr payload))]
           [expected (and provider-id (caddr payload))]
           [adapter
            (and provider-id
                 (runtime-provider runtime (cadr expected)))])
      (cond
       [(not adapter)
        `(blocked
          missing-live-provider-adapter
          ,provider-id
          ,expected)]
       [(not
         (equal?
          (provider-adapter-identity adapter)
          expected))
        `(blocked
          provider-adapter-identity-mismatch
          ,provider-id
          (prepared ,expected)
          (available ,(provider-adapter-identity adapter)))]
       [else
        (let ([submission
               (runtime-submit-as!
                runtime
                (driver-id
                 runtime 'start-provider (obligation-id obligation))
                (runtime-runtime-identity runtime)
                `(start-provider
                  ,(obligation-id obligation)
                  ,provider-id
                  ,expected))])
          (if (not
               (memq
                (submission-status submission)
                '(accepted duplicate)))
              (submission-step 'start-provider submission)
              (let ([provider
                     (state-entity
                      (runtime-state runtime)
                      'provider-attempt
                      provider-id)])
                (if (eq? (entity-state provider) 'started)
                    (launch-provider! runtime provider-id adapter)
                    (submission-step
                     'start-provider submission)))))])))

  (define (drive-effect-dispatch! runtime state obligation)
    (let* ([payload (obligation-payload obligation)]
           [effect-id
            (and (list? payload)
                 (= (length payload) 4)
                 (eq? (car payload) 'effect)
                 (cadr payload))]
           [digest (and effect-id (caddr payload))]
           [adapter (and effect-id (cadddr payload))])
      (if (not effect-id)
          `(driver-error effect-dispatch malformed-payload ,payload)
          (let* ([evidence
                  (guard
                      [condition
                       (else
                        `(failed
                          (adapter-error
                           ,(condition-message condition))))]
                    (tool-precondition-evidence state effect-id))]
                 [submission
                  (runtime-submit-as!
                   runtime
                   (driver-id
                    runtime 'start-effect (obligation-id obligation))
                   (runtime-runtime-identity runtime)
                   `(start-effect
                     ,(obligation-id obligation)
                     ,effect-id
                     ,digest
                     ,adapter
                     ,evidence
                     ,((runtime-clock runtime))))])
            (if (not
                 (memq
                  (submission-status submission)
                  '(accepted duplicate)))
                (submission-step 'start-effect submission)
                (let ([effect
                       (state-entity
                        (runtime-state runtime)
                        'effect-attempt
                        effect-id)])
                  (if (eq? (entity-state effect) 'started)
                      (launch-effect! runtime effect-id)
                      (submission-step 'start-effect submission))))))))

  ;; Run a promotion the reducer has accepted: observe the session workspace,
  ;; refuse unless it is still the base the cell forked from, and apply the
  ;; cell's world over it when it is. The merge happens here and not in the
  ;; reducer because the reducer is pure and "the session's current world" is
  ;; a git observation -- the one rule promote cannot check against durable
  ;; facts. The outcome goes back through `deliver', which the reducer turns
  ;; into the promotion's landed or refused state. research/PROMOTE-AUTHORITY.md.
  (define (drive-promotion! runtime state obligation)
    (let* ([payload (obligation-payload obligation)]
           [promotion
            (match-tagged-list
             payload
             [(promotion promotion-id)
              (state-entity state 'promotion promotion-id)]
             [else #f])])
      (if (not promotion)
          `(driver-error run-promotion malformed-payload ,payload)
          (let* ([base (entity-field promotion 'base)]
                 [target (entity-field promotion 'target)]
                 [workspace (session-workspace state)]
                 ;; base and target are world positions the reducer checked;
                 ;; match them at this boundary rather than index them.
                 [base-oid
                  (match-tagged-list base
                                     [(world oid) oid]
                                     [else #f])]
                 [target-oid
                  (match-tagged-list target
                                     [(world oid) oid]
                                     [else #f])]
                 [outcome
                  (guard
                      [condition
                       (else
                        `(promotion-refused
                          promotion-error
                          ,(condition-message condition)))]
                    (world-promotion-merge!
                     workspace base-oid target-oid))]
                 [submission
                  (runtime-submit-as!
                   runtime
                   (driver-id
                    runtime 'run-promotion (obligation-id obligation))
                   (runtime-runtime-identity runtime)
                   `(deliver ,(obligation-id obligation) ,outcome))])
            (submission-step 'run-promotion submission)))))

  (define (drive-verification! runtime state obligation)
    (let* ([payload (obligation-payload obligation)]
           [verification-id
            (and (list? payload)
                 (= (length payload) 2)
                 (eq? (car payload) 'verification)
                 (cadr payload))])
      (if (not verification-id)
          `(driver-error verification malformed-payload ,payload)
          (let ([submission
                 (runtime-submit-as!
                  runtime
                  (driver-id
                   runtime
                   'start-verification
                   (obligation-id obligation))
                  (runtime-runtime-identity runtime)
                  `(start-verification
                    ,(obligation-id obligation)
                    ,verification-id
                    (verifier "builtin:argv:v1")))])
            (if (not
                 (memq
                  (submission-status submission)
                  '(accepted duplicate)))
                (submission-step 'start-verification submission)
                (let ([verification
                       (state-entity
                        (runtime-state runtime)
                        'verification
                        verification-id)])
                  (if (eq? (entity-state verification) 'running)
                      (launch-verification!
                       runtime verification-id)
                      (submission-step
                       'start-verification submission))))))))

  (define (drive-internal! runtime obligation)
    (let* ([kind (obligation-kind obligation)]
           [payload
            (if (memq
                 kind
                 '(validate-proposal apply-grant apply-provider-next))
                `(deliver
                  ,(obligation-id obligation)
                  ,((runtime-clock runtime)))
                `(deliver ,(obligation-id obligation)))]
           [submission
            (runtime-submit-as!
             runtime
             (driver-id
              runtime 'deliver (obligation-id obligation))
             (runtime-runtime-identity runtime)
             payload)])
      (submission-step kind submission)))

  (define (drive-obligation! runtime state obligation)
    (case (obligation-kind obligation)
      [(compile-provider-request)
       (drive-compile! runtime state obligation)]
      [(provider-dispatch)
       (drive-provider-dispatch! runtime state obligation)]
      [(effect-dispatch)
       (drive-effect-dispatch! runtime state obligation)]
      [(run-verification)
       (drive-verification! runtime state obligation)]
      [(run-promotion)
       (drive-promotion! runtime state obligation)]
      [else (drive-internal! runtime obligation)]))

  (define (due-approval state now)
    (find
     (lambda (approval)
       (and
        (eq? (entity-state approval) 'waiting)
        (integer? (entity-field approval 'expires-at))
        (>= now (entity-field approval 'expires-at))))
     (list-sort
      (lambda (left right)
        (string<? (entity-id left) (entity-id right)))
      (state-entities state 'approval))))

  (define (expire-one! runtime state)
    (let* ([now ((runtime-clock runtime))]
           [approval (due-approval state now)])
      (and
       approval
       (submission-step
        'expire-approval
        (runtime-submit-as!
         runtime
         (driver-id
          runtime 'expire-approval (entity-id approval))
         (runtime-runtime-identity runtime)
         `(expire-approval ,(entity-id approval) ,now))))))

  ;; Fold when the history outgrows what a request can carry, which is the
  ;; smaller of the policy's own mark and the route's context allowance. Those
  ;; two are not the same number and the allowance is the lower of them at
  ;; every shipped setting: 122176 against a trigger of 195904 by default. A
  ;; path between them is over the allowance -- so `context-exhaustion` starts
  ;; refusing tool-bearing turns -- and under the trigger, so nothing schedules
  ;; a fold to bring it back down. The cell would spend its corrections and end
  ;; while the one mechanism that could have rescued it sat idle, waiting for a
  ;; mark the path may never reach. Taking the minimum makes the bound that
  ;; stops the work also the bound that starts the compaction.
  (define (route-fold-trigger route)
    (let ([mark
           (context-policy-fold-trigger
            (entity-field route 'context-policy)
            (entity-field route 'output-limit))]
          [allowance (route-context-allowance route)])
      (if (positive? allowance)
          (min mark allowance)
          mark)))

  (define (compile-pressure runtime state obligation)
    (and
     (eq? (obligation-kind obligation) 'compile-provider-request)
     (match-tagged-list
      (obligation-payload obligation)
      [(provider provider-id scope-id route-id lineage head stimulus tail)
       (let* ([provider
               (state-entity
                state 'provider-attempt provider-id)]
              [route
               (and
                provider
                (not
                 (eq?
                  (entity-field provider 'consumer-kind)
                  'fold-generation))
                (state-entity
                 state 'route (entity-field provider 'route)))]
              [adapter
               (and
                route
                (runtime-provider
                 runtime (entity-field route 'provider)))])
         (and
          adapter
          (guard
              [condition (else #f)]
            (let* ([size
                    (provider-request-size
                     (runtime-store runtime)
                     state
                     obligation
                     adapter)]
                   [trigger (route-fold-trigger route)])
              (and
               (>= size trigger)
               (make-fold-pressure
                route size trigger lineage head))))))]
      [else #f])))

  (define (pending-fold-pressure runtime state)
    (let* ([pending
            (filter-map
             (lambda (obligation)
               (compile-pressure runtime state obligation))
             (ready-obligations state))]
           [session
            (state-entity
             state 'session (state-session-id state))]
           [lineage
            (and session (entity-field session 'lineage))]
           [head
            (and lineage (state-context-head state lineage))]
           [root-scope
            (find
             (lambda (scope)
               (and
                (eq? (entity-state scope) 'active)
                (not (entity-field scope 'parent))))
             (state-entities state 'scope))]
           [at-rest
            (if (and lineage head root-scope)
                (filter-map
                 (lambda (route)
                   (let ([adapter
                          (runtime-provider
                           runtime
                           (entity-field route 'provider))])
                     (and
                      adapter
                      (guard
                          [condition (else #f)]
                        (let* ([size
                                (provider-context-size
                                 (runtime-store runtime)
                                 state
                                 route
                                 (entity-id root-scope)
                                 lineage
                                 head)]
                               [trigger
                                (route-fold-trigger route)])
                          (and
                           (>= size trigger)
                           (make-fold-pressure
                            route size trigger lineage head)))))))
                 (filter
                  (lambda (route)
                    (eq? (entity-state route) 'active))
                  (state-entities state 'route)))
                '())]
           ;; The same probe, once per running cell, over that cell's OWN
           ;; frame and its own route.
           ;;
           ;; The probe above only ever looked at the session's lineage,
           ;; which was every cell's lineage until delegated cells got their
           ;; own frames. Now a child that accumulates between requests --
           ;; the exact case this at-rest probe exists for -- was invisible
           ;; to it: no pending compile obligation at that instant, and a
           ;; frame nothing scanned. It would run to `context-exhausted`
           ;; with a fold available the whole time, which is the failure the
           ;; capacity arithmetic was built to make impossible.
           ;;
           ;; A cell names its route, so this measures each frame under the
           ;; route that actually compiles it rather than against every
           ;; route in the session.
           [per-cell
            (if root-scope
                (filter-map
                 (lambda (work)
                   (let* ([cell-frame (entity-field work 'lineage)]
                          [cell-head
                           (and cell-frame
                                (state-context-head state cell-frame))]
                          [route
                           (state-entity
                            state 'route (entity-field work 'route))]
                          [adapter
                           (and route
                                (runtime-provider
                                 runtime
                                 (entity-field route 'provider)))])
                     (and
                      cell-head
                      adapter
                      (not (equal? cell-frame lineage))
                      (eq? (entity-state route) 'active)
                      (guard
                          [condition (else #f)]
                        (let ([size
                               (provider-context-size
                                (runtime-store runtime)
                                state
                                route
                                (entity-id root-scope)
                                cell-frame
                                cell-head)]
                              [trigger (route-fold-trigger route)])
                          (and
                           (>= size trigger)
                           (make-fold-pressure
                            route size trigger
                            cell-frame cell-head)))))))
                 (filter
                  (lambda (work)
                    (eq? (entity-state work) 'running))
                  (state-entities state 'work-attempt)))
                '())]
           ;; Only routes a summary can relieve. `summary-capacity' declares
           ;; that a selection is bounded by the summaries it renders --
           ;; `selection-summarized' drops what a summary covers, so a fold
           ;; shrinks its view. `selection-full-history' renders the covered
           ;; nodes *and* the summary, so a fold bought on its pressure makes
           ;; its render strictly larger: a provider round trip spent making
           ;; things worse. Such a route is not folded for; it runs until the
           ;; room check refuses it `context-exhausted' at its own allowance,
           ;; which is what running an unbounded selection honestly means.
           [pressures
            (filter
             (lambda (pressure)
               (selection-requires?
                (entity-field
                 (fold-pressure-route pressure) 'selection)
                'summary-capacity))
             (append pending at-rest per-cell))])
      (and
       (pair? pressures)
       (car
        (list-sort
         (lambda (left right)
           (let ([left-size (fold-pressure-request-size left)]
                 [left-trigger (fold-pressure-trigger left)]
                 [right-size (fold-pressure-request-size right)]
                 [right-trigger (fold-pressure-trigger right)]
                 [left-route (fold-pressure-route left)]
                 [right-route (fold-pressure-route right)])
             (or
              (> (* left-size right-trigger)
                 (* right-size left-trigger))
              (and
               (= (* left-size right-trigger)
                  (* right-size left-trigger))
               (string<?
                (entity-id left-route)
                (entity-id right-route))))))
         pressures)))))

  (define (fold-source-key source)
    (domain-hash
     'nom.fold-source-key.v1
     (fold-source-lineage source)
     (fold-source-anchor source)
     (fold-source-nodes source)
     (fold-source-head source)))

  (define (fold-configuration-generation runtime route)
    (let ([adapter
           (runtime-provider
            runtime (entity-field route 'provider))])
      (ensure 'schedule-fold!
              adapter
              "fold route has no provider adapter"
              (entity-id route))
      (domain-hash
       'nom.fold-configuration.v1
       (entity-id route)
       (entity-revision route)
       (entity-fields route)
       (provider-adapter-identity adapter))))

  (define (latest-fold-attempt state source-key configuration)
    (let ([matching
           (filter
            (lambda (fold)
              (and
               (string=?
                (entity-field fold 'source-key)
                source-key)
               (string=?
                (entity-field fold 'configuration-generation)
                configuration)))
            (state-entities state 'fold-request))])
      (and
       (pair? matching)
       (car
        (list-sort
         (lambda (left right)
           (> (entity-field left 'attempt)
              (entity-field right 'attempt)))
         matching)))))

  (define (next-fold-attempt latest now)
    (if (not latest)
        (make-fold-attempt-plan 0 0)
        (case (entity-field latest 'retry-class)
          [(transient)
           (and
            (entity-field latest 'retry-after-ms)
            (>= now (entity-field latest 'retry-after-ms))
            (make-fold-attempt-plan
             (+ 1 (entity-field latest 'attempt))
             (entity-field latest 'manual-generation)))]
          [(superseded manual-requested)
           (make-fold-attempt-plan
            (+ 1 (entity-field latest 'attempt))
            (entity-field latest 'manual-generation))]
          [else #f])))

  (define (active-fold? state)
    (exists
     (lambda (fold)
       (memq
        (entity-state fold)
        '(requested generating candidate)))
     (state-entities state 'fold-request)))

  (define (discover-fold-schedule-source runtime state)
    (let* ([pressure (pending-fold-pressure runtime state)]
           ;; The frame under pressure, taken from the request that is over
           ;; the trigger rather than from the session.
           [lineage (and pressure (fold-pressure-lineage pressure))]
           [head (and pressure (fold-pressure-head pressure))]
           [route (and pressure lineage head (fold-pressure-route pressure))]
           [trigger (and route (fold-pressure-trigger pressure))])
      (and
       route
       (not (active-fold? state))
       (let* ([policy (entity-field route 'context-policy)]
              ;; The view, not the stored path. Appending leaves covered
              ;; nodes behind the head, so the two diverge the moment a fold
              ;; lands, and the trigger this feeds must measure the history
              ;; the prompt actually carries -- otherwise a lineage that has
              ;; just been folded still reads as over pressure and folds
              ;; again immediately, over bytes no longer in the request.
              [path-tokens
               (apply
                + 0
                (map
                 (lambda (node)
                   (entity-field node 'token-estimate))
                 (selection-summarized #f state lineage head #f)))]
              ;; Exact serialization pressure includes INIT, schemas, pins,
              ;; protocol, nested receipts, and dynamic tails. If those push
              ;; the request over the half-window before raw history alone
              ;; reaches it, fold the largest available closed prefix now.
              [source-trigger
               (max 1 (min trigger path-tokens))]
              [source
               (select-fold-source
                state
                lineage
                head
                source-trigger
                (context-policy-fold-limits policy))])
         (and
          (fold-source? source)
          (let* ([source-key (fold-source-key source)]
                 [configuration
                  (fold-configuration-generation runtime route)]
                 [latest
                  (latest-fold-attempt
                   state source-key configuration)])
            (make-fold-schedule-source
             route source source-key configuration latest)))))))

  (define (current-fold-retry-at runtime state)
    (let ([candidate
           (discover-fold-schedule-source runtime state)])
      (and
       candidate
       (let ([latest (fold-schedule-source-latest candidate)])
         (and
          latest
          (eq? (entity-field latest 'retry-class) 'transient)
          (entity-field latest 'retry-after-ms))))))

  (define (schedule-fold! runtime state)
    (let ([candidate
           (discover-fold-schedule-source runtime state)])
      (and
       candidate
       (let* ([now ((runtime-clock runtime))]
              [route (fold-schedule-source-route candidate)]
              [source (fold-schedule-source-source candidate)]
              [source-key (fold-schedule-source-source-key candidate)]
              [configuration
               (fold-schedule-source-configuration candidate)]
              [next
               (next-fold-attempt
                (fold-schedule-source-latest candidate)
                now)])
         (and
          next
          (let* ([attempt (fold-attempt-plan-attempt next)]
                 [manual-generation
                  (fold-attempt-plan-manual-generation next)]
                 [fold-id
                  (derived-id
                   'fold
                   source-key
                   configuration
                   attempt
                   manual-generation)]
                 [provider-id
                  (derived-id 'provider fold-id)]
                 [root-scope
                  (find
                   (lambda (scope)
                     (and
                      (not (entity-field scope 'parent))
                      (eq? (entity-state scope) 'active)))
                   (state-entities state 'scope))]
                 [submission
                  (begin
                    (ensure 'schedule-fold!
                            root-scope
                            "session has no root scope")
                    (runtime-submit-as!
                     runtime
                     ;; The id has to cover what the payload carries, not
                     ;; just the fold it names. A source is identified by
                     ;; its nodes, but the request also carries the causal
                     ;; frontier and the clock, and both move between
                     ;; attempts. `fold-id` alone therefore re-submits a
                     ;; changed payload under an id the store has already
                     ;; bound, which is `idempotency-conflict` -- and since
                     ;; a refused fold leaves no entity behind, the same
                     ;; source is re-derived and re-submitted under the same
                     ;; id forever. One rejected fold wedged folding for the
                     ;; rest of the session, silently: the skip above is
                     ;; what keeps the drive alive, and it also means nobody
                     ;; is told. Observed here, and it explains a live audit
                     ;; that folded once, was refused, and then ran to
                     ;; `context-exhausted` with the trigger long past.
                     (driver-id
                      runtime 'request-fold fold-id
                      (fold-source-digest source)
                      now)
                     (runtime-runtime-identity runtime)
                     `(request-fold
                       ,fold-id
                       ,(entity-id root-scope)
                       ,source
                       ,provider-id
                       ,(entity-id route)
                       ,(fold-retry-spec->datum
                         (make-fold-retry-spec
                          attempt
                          configuration
                          manual-generation)))))])
            ;; A refused fold must not stop the drive. Folding runs beside the
            ;; work rather than in front of it, and now that a live request
            ;; can fold, the source it was selected from is being extended
            ;; while the request submits it -- so `fold-source-stale` is an
            ;; ordinary race, not a fault. Reporting it as a driver error
            ;; halted `runtime-drive-until-blocked!` with ready obligations
            ;; still waiting, which is the work the fold exists to help.
            ;; Skipping instead falls through to that ready obligation and
            ;; re-derives a fresh source next step; the drive still advances,
            ;; so this is not the spin `submission-step` guards against, and
            ;; a deterministically rejected source is held off by
            ;; `next-fold-attempt` rather than re-requested here.
            (let ([step
                   (submission-step 'request-fold submission)])
              (and (step-progress? step) step))))))))

  (define (drive-one/unlocked! runtime)
    (let ([completion (pop-completion! runtime)])
      (if completion
          (handle-completion! runtime completion)
          (let* ([state (runtime-state runtime)]
                 [ready (select-ready state)])
            (cond
             [(and ready (cancellation-obligation? ready))
              (drive-obligation! runtime state ready)]
             [(expire-one! runtime state) => (lambda (step) step)]
             [(and
               (state-entity
                state 'session (state-session-id state))
               (schedule-fold! runtime state))
              => (lambda (step) step)]
             [ready
              (drive-obligation! runtime state ready)]
             ;; Last, and only when there is nothing else to do: a terminal
             ;; cell's mount is a working tree held against the mount bound
             ;; by a cell that will never run another effect. One per step,
             ;; so it is bounded, visible in the drive log, and terminates --
             ;; each release removes the thing that made it eligible.
             [(release-one-mount! runtime state) => (lambda (step) step)]
             [else
              `(idle ,(runtime-blockers runtime))])))))

  (define (release-one-mount! runtime state)
    (and
     (state-entity state 'session (state-session-id state))
     (let loop ([rest (state-entities state 'work-attempt)])
       (and (pair? rest)
            (let ([released
                   (guard [condition (else #f)]
                     (release-cell-mount! state (car rest)))])
              (if released
                  `(progress (mount-released ,(entity-id (car rest))))
                  (loop (cdr rest))))))))

  (define (runtime-drive-one! runtime)
    (check-runtime 'runtime-drive-one! runtime)
    (mutex-acquire (runtime-drive-lock runtime))
    (dynamic-wind
        (lambda () (void))
        (lambda () (drive-one/unlocked! runtime))
        (lambda () (mutex-release (runtime-drive-lock runtime)))))

  (define (step-progress? step)
    (and (pair? step)
         (memq (car step) '(progress started))))

  (define (runtime-drive-until-blocked! runtime . maybe-maximum)
    (check-runtime 'runtime-drive-until-blocked! runtime)
    (ensure 'runtime-drive-until-blocked!
            (or (null? maybe-maximum)
                (null? (cdr maybe-maximum)))
            "expected at most one step bound")
    (let ([maximum
           (if (null? maybe-maximum)
               10000
               (car maybe-maximum))])
      (ensure 'runtime-drive-until-blocked!
              (and (integer? maximum) (positive? maximum))
              "invalid drive bound"
              maximum)
      (let loop ([count 0] [last '(not-started)])
        (if (= count maximum)
            `(drive-limit ,count ,last ,(runtime-blockers runtime))
            (let ([step (runtime-drive-one! runtime)])
              (if (step-progress? step)
                  (loop (+ count 1) step)
                  `(drive-stopped
                    ,(+ count 1)
                    ,step
                    ,(runtime-blockers runtime))))))))

  (define (runtime-has-completion? runtime)
    (with-queue-lock
     runtime
     (lambda () (pair? (runtime-completions runtime)))))

  (define (runtime-queue-status runtime)
    (with-queue-lock
     runtime
     (lambda ()
       (cond
        [(pair? (runtime-completions runtime)) 'completion]
        [(pair? (runtime-live runtime)) 'live]
        [else 'idle]))))

  (define (monotonic-ms)
    (let ([time (current-time 'time-monotonic)])
      (+ (* (time-second time) 1000)
         (quotient (time-nanosecond time) 1000000))))

  (define wait-duration
    (make-time 'time-duration 10000000 0))

  (define (runtime-wait! runtime timeout-ms)
    (check-runtime 'runtime-wait! runtime)
    (ensure 'runtime-wait!
            (and (integer? timeout-ms) (>= timeout-ms 0))
            "invalid wait timeout"
            timeout-ms)
    (let ([deadline (+ (monotonic-ms) timeout-ms)])
      (let loop ()
        (let* ([now ((runtime-clock runtime))]
               [retry-at
                (current-fold-retry-at
                 runtime (runtime-state runtime))]
               [queue-status (runtime-queue-status runtime)])
          (cond
           [(eq? queue-status 'completion) #t]
           [(and retry-at (<= retry-at now)) #t]
           ;; `#f` means quiescent: no worker can later make progress and no
           ;; fold retry is pending.  A timeout while work is live or a retry
           ;; is in backoff still returns `#t`, telling a drive loop to keep
           ;; ownership of the open runtime.  Live -> completion is atomic
           ;; under the queue lock, so this has no observation gap.
           [(>= (monotonic-ms) deadline)
            (or
             (eq? queue-status 'live)
             (and retry-at #t))]
           [(and
             (eq? queue-status 'idle)
             (not retry-at))
            #f]
           [else
            (sleep wait-duration)
            (loop)])))))

  (define (ids-in-state state kind predicate)
    (map
     entity-id
     (filter predicate (state-entities state kind))))

  (define (latest-fold-generations state)
    (let ([latest (make-hashtable equal-hash equal?)])
      (for-each
       (lambda (fold)
         (let* ([key
                 (list
                  (entity-field fold 'source-key)
                  (entity-field fold 'configuration-generation))]
                [prior (hashtable-ref latest key #f)])
           (when
               (or
                (not prior)
                (> (entity-field fold 'attempt)
                   (entity-field prior 'attempt)))
             (hashtable-set! latest key fold))))
       (state-entities state 'fold-request))
      (vector->list (hashtable-values latest))))

  (define (actionable-fold-retries state)
    (list-sort
     (lambda (left right)
       (string<? (entity-id left) (entity-id right)))
     (filter
      (lambda (fold)
        (memq
         (entity-field fold 'retry-class)
         '(transient deterministic exhausted)))
      (latest-fold-generations state))))

  ;; Why folding is, or is not, happening -- recomputed from state.
  ;;
  ;; A refused fold is skipped so the drive advances, and skipping means nobody
  ;; is told. A live audit spent all four of its corrections on
  ;; `context-exhausted` while every fold attempt was being refused on its
  ;; first try, and the only way to learn that was to instrument the scheduler
  ;; and re-drive a copy of the store. Nothing about the refusal needed
  ;; instrumenting: selection and validation are pure functions of state, so
  ;; the report a stalled drive already prints can carry the reason.
  ;;
  ;; Reported only under pressure. Below the trigger there is nothing to
  ;; explain, and a section that is always present is a section nobody reads.
  (define (fold-blocker runtime state)
    (guard
        [condition
         (else `((fold (probe-failed ,(condition-message condition)))))]
      ;; The frame under pressure, taken from the pressure itself.
      ;;
      ;; This read the SESSION's lineage and head while taking its route and
      ;; its size from a pressure that may belong to a child. So `nom status`
      ;; told an operator whose delegated cell was wedged against its window
      ;; that the frame under pressure held twenty-two bytes in one node,
      ;; while that frame held three hundred kilobytes. The same one-lineage
      ;; assumption as the scheduler's, in the projection whose job is to
      ;; explain the scheduler.
      (let* ([pressure (pending-fold-pressure runtime state)]
             [lineage (and pressure (fold-pressure-lineage pressure))]
             [head (and pressure (fold-pressure-head pressure))])
        (cond
         [(not (and pressure lineage head)) '()]
         [(active-fold? state) '((fold (in-progress)))]
         [else
          (let* ([route (fold-pressure-route pressure)]
                 [limits
                  (context-policy-fold-limits
                   (entity-field route 'context-policy))]
                 [trigger (fold-pressure-trigger pressure)]
                 ;; The same list selection walks, for the same reason: a
                 ;; blocker that measured the stored path would report a
                 ;; pressure figure no fold can ever relieve, because the
                 ;; bytes it counts are the ones a summary already replaced.
                 [path (selection-summarized #f state lineage head #f)]
                 [path-bytes
                  (apply
                   + 0
                   (map
                    (lambda (node)
                      (entity-field node 'token-estimate))
                    path))]
                 [source
                  (select-fold-source
                   state lineage head
                   (max 1 (min trigger path-bytes))
                   limits)])
            `((fold
               (route ,(entity-id route))
               (size ,(fold-pressure-request-size pressure))
               (trigger ,trigger)
               (path ,path-bytes ,(length path))
               ,(cond
                 [(not source) '(under-trigger)]
                 [(not (fold-source? source)) `(unselectable ,source)]
                 [else (fold-source-blocker state source limits)]))))]))))

  ;; `rebase-bound-exceeded` names its bound without saying against what, and
  ;; that bound partitions the history with the source bound: one caps what is
  ;; left of the split, the other what is right of it. Reading the reason
  ;; alone, a history with no legal split point anywhere is indistinguishable
  ;; from an ordinary race with a request that is still growing. The numbers
  ;; below are what tell them apart. The tail's node count is reported without
  ;; a bound beside it because it no longer has one -- it is here because it
  ;; says how the tail's bytes are distributed, which is what a byte total on
  ;; its own cannot.
  (define (fold-source-blocker state source limits)
    (let* ([outcome (validate-fold-source state source)]
           [nodes
            (map
             (lambda (id)
               (state-entity state 'context-node id))
             (fold-source-nodes source))]
           [source-bytes
            (apply
             + 0
             (map
              (lambda (node)
                (and node (entity-field node 'token-estimate)))
              (filter values nodes)))]
           [descendants
            (guard
                [condition (else #f)]
              (context-descendants-after
               state
               (fold-source-lineage source)
               (fold-source-head source)
               (state-context-head
                state (fold-source-lineage source))))]
           [tail-bytes
            (and descendants
                 (apply
                  + 0
                  (map
                   (lambda (node)
                     (entity-field node 'token-estimate))
                   descendants)))])
      `(,(if (eq? (car outcome) 'valid) 'selected 'refused)
        ,(if (eq? (car outcome) 'valid) '(valid) (cadr outcome))
        (source ,source-bytes (limit ,(fold-limits-source-bytes limits)))
        (tail ,tail-bytes (limit ,(fold-limits-tail-reserve-bytes limits)))
        (tail-nodes ,(and descendants (length descendants))))))

  (define (runtime-blockers runtime)
    (check-runtime 'runtime-blockers runtime)
    (let ([state (runtime-state runtime)])
      `(blockers
        ,@(fold-blocker runtime state)
        (ready
         ,(map
           (lambda (obligation)
             `(,(obligation-id obligation)
               ,(obligation-kind obligation)))
           (ready-obligations state)))
        (approvals
         ,(ids-in-state
           state 'approval
           (lambda (value)
             (eq? (entity-state value) 'waiting))))
        (questions
         ,(ids-in-state
           state 'question
           (lambda (value)
             (eq? (entity-state value) 'open))))
        (in-doubt-effects
         ,(ids-in-state
           state 'effect-attempt
           (lambda (value)
             (eq? (entity-state value) 'in-doubt))))
        (unsettled-reservations
         ,(ids-in-state
           state 'reservation
           (lambda (value)
             (eq? (entity-state value) 'unsettled))))
        (unobserved-providers
         ,(ids-in-state
           state 'provider-attempt
           (lambda (value)
             (eq? (entity-state value) 'started))))
        (unobserved-effects
         ,(ids-in-state
           state 'effect-attempt
           (lambda (value)
             (eq? (entity-state value) 'started))))
        (unobserved-verifications
         ,(ids-in-state
           state 'verification
           (lambda (value)
             (eq? (entity-state value) 'running))))
        (fold-retries
         ,(map
           (lambda (fold)
             `(,(entity-id fold)
               (attempt ,(entity-field fold 'attempt))
               (class ,(entity-field fold 'retry-class))
               (retry-at ,(entity-field fold 'retry-after-ms))
               (recovery
                ,(case (entity-field fold 'retry-class)
                   [(transient) 'automatic]
                   [(deterministic exhausted)
                    `(retry-fold ,(entity-id fold))]
                   [else 'none]))))
           (actionable-fold-retries state)))
        (live ,(runtime-live-operations runtime)))))

  (define (runtime-recover! runtime)
    (check-runtime 'runtime-recover! runtime)
    (mutex-acquire (runtime-drive-lock runtime))
    (dynamic-wind
        (lambda () (void))
        (lambda ()
          ;; The second check closes a concurrent recover/close race after the
          ;; caller's initial validation but before it acquired the drive lock.
          (check-runtime 'runtime-recover! runtime)
          (let ([live (runtime-live-operations runtime)])
            (ensure 'runtime-recover!
                    (null? live)
                    "cannot recover while adapters are live"
                    live))
          (ensure 'runtime-recover!
                  (not (runtime-has-completion? runtime))
                  "drive queued completions before recovery")
          (let loop ([steps 0])
            (let* ([head
                    (state-head-sequence (runtime-state runtime))]
                   [submission
                    (runtime-submit-as!
                     runtime
                     (driver-id runtime 'recover head)
                     (runtime-recovery-identity runtime)
                     '(recover))]
                   [result (submission-result submission)])
              (ensure 'runtime-recover!
                      (memq
                       (submission-status submission)
                       '(accepted duplicate))
                      "recovery input was rejected"
                      (submission-status submission)
                      result)
              (if (and (list? result)
                       (eq? (car result) 'recovery-stable))
                  `(recovered ,(+ steps 1) ,result)
                  (loop (+ steps 1))))))
        (lambda ()
          (mutex-release (runtime-drive-lock runtime)))))

  (define (runtime-close! runtime)
    (check-runtime 'runtime-close! runtime)
    (mutex-acquire (runtime-drive-lock runtime))
    (dynamic-wind
        (lambda () (void))
        (lambda ()
          (check-runtime 'runtime-close! runtime)
          (let ([live (runtime-live-operations runtime)])
            (ensure 'runtime-close!
                    (null? live)
                    "cannot close while adapters are live"
                    live))
          (ensure 'runtime-close!
                  (not (runtime-has-completion? runtime))
                  "drive queued completions before closing")
          (close-store! (runtime-store runtime))
          (runtime-closed?-set! runtime #t)
          (void))
        (lambda ()
          (mutex-release (runtime-drive-lock runtime)))))
  )
