(library (nom reducer)
  (export reduce
          command->datum
          rejection?
          rejection-code
          make-local-principal
          make-runtime-identity
          make-provider-identity
          make-effect-identity
          make-recovery-identity
          derived-id
          known-await-targets
          known-provider-consumer-kinds
          cell-world
          session-produced-world?
          principal-commands
          validate-oracle-response
          validate-oracle-call
          provider-consumer-kind-horizon
          await-target-horizon
          command-algebra-horizon)
  (import (chezscheme)
          (matchable)
          (nom base)
          (nom artifact)
          (nom context)
          (nom domain)
          (nom policy))

  (define-record-type send-message-command
    (fields scope message artifact request work continuation provider
            work-kind verification request-ceiling attempt-allocation
            complexity))

  (define-record-type provider-prepared-command
    (fields obligation provider request-artifact prefix-key adapter reservation
            maximum-micros context-digest))

  (define-record-type start-effect-command
    (fields obligation effect digest adapter precondition-evidence now))

  (define (parse-send-message-command payload)
    (match-tagged-list
     payload
     [(send-message scope message artifact request work continuation provider
                    work-kind verification request-ceiling attempt-allocation
                    complexity)
      (make-send-message-command
       scope message artifact request work continuation provider work-kind
       verification request-ceiling attempt-allocation complexity)]
     [else #f]))

  (define (parse-provider-prepared-command payload)
    (match-tagged-list
     payload
     [(provider-prepared obligation provider request-artifact prefix-key
                         adapter reservation maximum-micros context-digest)
      (make-provider-prepared-command
       obligation provider request-artifact prefix-key adapter reservation
       maximum-micros context-digest)]
     [else #f]))

  (define (parse-start-effect-command payload)
    (match-tagged-list
     payload
     [(start-effect obligation effect digest adapter precondition-evidence now)
      (make-start-effect-command
       obligation effect digest adapter precondition-evidence now)]
     [else #f]))

  (define (derived-id kind . values)
    (string-append
     (symbol->string kind)
     ":"
     (domain-hash 'nom.derived-id.v1 kind values)))

  (define (make-local-principal id)
    (require-id 'make-local-principal id)
    `(principal ,id))

  (define (make-runtime-identity id implementation deployment)
    (for-each (lambda (value) (require-id 'make-runtime-identity value))
              (list id implementation deployment))
    `(runtime ,id ,implementation ,deployment))

  (define (make-provider-identity id implementation deployment configuration)
    (for-each (lambda (value) (require-id 'make-provider-identity value))
              (list id implementation deployment configuration))
    `(provider-adapter ,id ,implementation ,deployment ,configuration))

  (define (make-effect-identity id implementation deployment)
    (for-each (lambda (value) (require-id 'make-effect-identity value))
              (list id implementation deployment))
    `(effect-adapter ,id ,implementation ,deployment))

  (define (make-recovery-identity id)
    (require-id 'make-recovery-identity id)
    `(recovery ,id))

  (define (identity? value tag expected-length)
    (and (list? value)
         (= (length value) expected-length)
         (eq? (car value) tag)
         (for-all valid-id? (cdr value))))

  (define (principal? value) (identity? value 'principal 2))
  (define (runtime? value) (identity? value 'runtime 4))
  (define (provider-identity? value)
    (identity? value 'provider-adapter 5))
  (define (effect-identity? value)
    (identity? value 'effect-adapter 4))
  (define (recovery-identity? value)
    (identity? value 'recovery 2))

  (define (rejection code . details)
    `(rejected ,code ,@details))

  (define (rejection? value)
    (and (pair? value) (eq? (car value) 'rejected)))

  (define (rejection-code value)
    (ensure 'rejection-code (rejection? value) "not a rejection" value)
    (cadr value))

  (define (distinct-values? values)
    (let loop ([rest values] [seen '()])
      (cond
       [(null? rest) #t]
       [(member (car rest) seen) #f]
       [else
        (loop (cdr rest) (cons (car rest) seen))])))

  (define (queued-tool-reserves-key? state key)
    (and
     (pair? key)
     (memq (car key) '(proposal await))
     (valid-id? (cdr key))
     (exists
      (lambda (work)
        (and
         (eq? (entity-state work) 'running)
         (exists
          (lambda (response)
            (match-tagged-list
             response
             [(tool proposal-id ignored-tool ignored-schema
                    ignored-artifact ignored-args)
              (case (car key)
                [(proposal)
                 (string=? (cdr key) proposal-id)]
                [(await)
                 (string=?
                  (cdr key)
                  (derived-id 'await proposal-id))]
                [else #f])]
             [else #f]))
          (entity-field work 'pending-tools))))
      (state-entities state 'work-attempt))))

  (define (first-entity-collision state keys)
    (let loop ([rest keys] [seen '()])
      (if (null? rest)
          #f
          (let ([key (car rest)])
            (cond
             [(or
               (not (pair? key))
               (not (symbol? (car key)))
               (not (valid-id? (cdr key))))
              `(invalid ,(format "~s" key))]
             [(member key seen)
              `(within-transition ,(car key) ,(cdr key))]
             [(queued-tool-reserves-key? state key)
              `(queued-tool ,(car key) ,(cdr key))]
             [(state-entity state (car key) (cdr key))
              `(existing ,(car key) ,(cdr key))]
             [else
              (loop (cdr rest) (cons key seen))])))))

  (define (created entity)
    `(entity-created ,entity))

  (define (changed old new)
    `(entity-transitioned ,(entity-revision old) ,new))

  (define (material-change? old new)
    (not
     (and
      (eq? (entity-state old) (entity-state new))
      (equal? (entity-fields old) (entity-fields new)))))

  (define (reaccount-budget budget reserved settled unsettled reason)
    (let ([exhausted?
           (or
            (eq? (entity-state budget) 'exhausted)
            (> (+ reserved settled unsettled)
               (entity-field budget 'session-ceiling)))])
      (if exhausted?
          (entity-change-state
           budget
           'exhausted
           'reserved reserved
           'settled settled
           'unsettled unsettled
           'reason
           (if (eq? (entity-state budget) 'exhausted)
               (entity-field budget 'reason)
               reason))
          (entity-set
           budget
           'reserved reserved
           'settled settled
           'unsettled unsettled))))

  (define (consumed obligation)
    `(obligation-consumed ,(obligation-id obligation)))

  (define (entity-live? entity)
    (and entity
         (case (entity-kind entity)
           [(scope) (not (eq? (entity-state entity) 'stopped))]
           [(work-request)
            (not (memq (entity-state entity)
                       '(completed failed cancelled)))]
           [(work-attempt) (eq? (entity-state entity) 'running)]
           [(workflow-cont) (eq? (entity-state entity) 'pending)]
           [(await) (eq? (entity-state entity) 'waiting)]
           [(join) (eq? (entity-state entity) 'waiting)]
           [else #t])))

  (define (scope-accepts-work? state scope-id)
    (let ([scope (state-entity state 'scope scope-id)])
      (and scope (eq? (entity-state scope) 'active))))

  (define (session-entity state)
    (state-entity state 'session (state-session-id state)))

  ;; The frame a cell writes into. `session-lineage' is the ROOT frame and
  ;; is no longer the answer for every cell: a delegated cell has its own,
  ;; and reading the session's here is what welded every child's working
  ;; history into its caller's context.
  (define (cell-lineage work)
    (entity-field work 'lineage))

  (define (cell-world work)
    (entity-field work 'world))

  (define (cell-environment work)
    (entity-field work 'environment))

  ;; The empty premise set `initialize' creates and every principal-initiated
  ;; fork inherits. research/ASSUMPTION-AUTHORITY.md.
  (define root-environment-id "environment:root")

  (define (session-lineage state)
    (let ([session (session-entity state)])
      (and session (entity-field session 'lineage))))

  (define (session-budget state)
    (let* ([session (session-entity state)]
           [budget-id (and session (entity-field session 'budget))])
      (and budget-id (state-entity state 'budget budget-id))))

  (define (reservation-exposure reservation)
    (case (entity-state reservation)
      [(reserved unsettled)
       (entity-field reservation 'reserved-micros)]
      [(settled reconciled)
       (entity-field reservation 'settled-micros)]
      [(released) 0]
      [else 0]))

  (define (reservation-total state field owner-id)
    (apply
     +
     0
     (map
      reservation-exposure
      (filter
       (lambda (reservation)
         (let ([owner (entity-field reservation field)])
           (and owner
                (string=? owner owner-id))))
       (state-entities state 'reservation)))))

  (define (exact-list? value tag expected-length)
    (and (list? value)
         (= (length value) expected-length)
         (eq? (car value) tag)))

  (define (require-artifact who value)
    (ensure who (artifact-ref? value) "expected artifact reference" value)
    value)

  (define (make-request request-id scope origin goal verification ceiling
                        attempts)
    (make-entity
     'work-request request-id 0 'open
     `((scope ,scope)
       (origin ,origin)
       (goal-artifact ,goal)
       (verification ,verification)
       (budget-ceiling ,ceiling)
       (attempts ,attempts)
       (terminal-reason #f))))

  (define (make-continuation continuation-id attempt-id on-success
                             on-failure on-cancel)
    (make-entity
     'workflow-cont continuation-id 0 'pending
     `((attempt ,attempt-id)
       (on-success ,on-success)
       (on-failure ,on-failure)
       (on-cancel ,on-cancel)
       (consumed-branch #f)
       (consumed-by #f))))

  ;; WORLD defaults to #f -- the session's workspace -- because that is what
  ;; every cell has had until now and what every caller that does not care
  ;; should keep getting. A cell that names one runs in a mount of it instead.
  ;; ENVIRONMENT is the premise set the cell runs under and is required: every
  ;; cell runs in one, even if it is the empty root. research/ASSUMPTION-AUTHORITY.md.
  (define (make-work work-id request-id scope continuation-id cell-kind route
                     allocation lineage environment . maybe-world)
    (require-id 'make-work lineage)
    (require-id 'make-work environment)
    (ensure 'make-work
            (or (null? maybe-world) (null? (cdr maybe-world)))
            "expected at most one world")
    (make-entity
     'work-attempt work-id 0 'running
     `((request ,request-id)
       (scope ,scope)
       (continuation ,continuation-id)
       (cell-kind ,cell-kind)
       (route ,route)
       (context-policy context-compiler-v1)
       (allocation ,allocation)
       (lineage ,lineage)
       (world ,(if (null? maybe-world) #f (car maybe-world)))
       (environment ,environment)
       (waiting-await #f)
       (pending-tools ())
       (artifacts ())
       (terminal-reason #f))))

  (define (make-provider-plan provider-id scope consumer-kind consumer-id route
                              context-head)
    (make-entity
     'provider-attempt provider-id 0 'planned
     `((scope ,scope)
       (consumer-kind ,consumer-kind)
       (consumer-id ,consumer-id)
       (route ,(entity-id route))
       (adapter ,(entity-field route 'adapter))
       (model ,(entity-field route 'model))
       (request-artifact #f)
       (context-head ,context-head)
       (prefix-key #f)
       (reservation #f)
       (next unselected)
       (outcome #f)
       (usage #f)
       (start-obligation #f)
       (terminal-event #f))))

  (define (compile-spec provider scope route lineage head stimulus local-tail)
    (make-obligation-spec
     0
     'compile-provider-request
     `(provider
       ,provider
       ,scope
       ,(entity-id route)
       ,lineage
       ,head
       ,stimulus
       ,local-tail)))

  (define (make-message message-id scope role channel artifact context-node
                        reply-to)
    (ensure 'make-message
            (memq channel '(relationship development))
            "invalid message channel"
            channel)
    (make-entity
     'message message-id 0 'committed
     `((scope ,scope)
       (role ,role)
       (channel ,channel)
       (artifact ,artifact)
       (context-node ,context-node)
       (reply-to ,reply-to))))

  (define (work-message-channel state work)
    (let* ([continuation
            (state-entity
             state
             'workflow-cont
             (entity-field work 'continuation))]
           [action
            (and
             continuation
             (entity-field continuation 'on-success))])
      (if (and
           (pair? action)
           (eq? (car action) 'report-join))
          'development
          'relationship)))

  ;; The only node maker that is told its parent rather than reading the
  ;; frame's head: a fork's first node hangs off the fork point, in a frame
  ;; whose head is still #f.
  (define (make-user-node lineage parent artifact author source)
    (make-context-node
     lineage parent 'user-message artifact author 'user '(user) '()
     (artifact-ref-length artifact)
     source))

  (define (make-assistant-node state lineage artifact provider
                               protocol-closed?)
    (let ([parent (state-context-head state lineage)])
      (make-context-node
       lineage parent 'assistant-message artifact
       `(provider-attempt ,provider)
       'model
       '(assistant)
       `(,provider)
       (artifact-ref-length artifact)
       `((protocol-closed ,protocol-closed?)
         (provider-attempt ,provider)))))

  (define (provider-route-segment-limit state provider)
    (let ([route
           (state-entity
            state 'route (entity-field provider 'route))])
      (ensure 'provider-response
              route
              "provider route is unavailable"
              (entity-id provider))
      (route-segment-limit route)))

  (define (state-segment-limit state)
    (let ([routes
           (filter
            (lambda (route)
              (eq? (entity-state route) 'active))
            (state-entities state 'route))])
      (ensure 'segment-limit
              (pair? routes)
              "session has no active route")
      (apply min (map route-segment-limit routes))))

  ;; A tool-result node cites the receipt envelope, and the prompt renderer
  ;; splices the receipt's linked output artifact into the same segment
  ;; (`artifact-text/linked`). Estimating the node at the envelope alone
  ;; therefore under-reports what the prompt will actually carry by whatever
  ;; the tool returned -- an envelope of a few hundred bytes in front of a
  ;; file of sixty thousand. Every consumer of `token-estimate` is a bound:
  ;; fold pressure, fold-source selection, and the source-byte cap all read it,
  ;; and all three fail in the same direction when it is short. Counting the
  ;; linked output here over-counts a file read twice, because the renderer
  ;; emits a placeholder the second time; that is the safe direction for a
  ;; bound and the only one worth erring in.
  ;;
  ;; `closing` is the effect in its terminal revision when this result ends its
  ;; turn, and #f when the turn has further calls queued. Closing here is what
  ;; lets a fold run inside a live request at all: before it, the only node
  ;; ever minted closed was the verification node a request emits when it
  ;; finishes, so nothing inside a request was ever a checkpoint. A multi-call
  ;; turn stays open until its last result, so the fold cannot split an
  ;; assistant turn from the results that belong to it.
  (define (make-tool-node state lineage artifact output effect closing)
    (let ([parent (state-context-head state lineage)])
      (make-context-node
       lineage parent 'tool-result artifact
       `(effect-attempt ,effect)
       'tool
       '(tool)
       `(,effect)
       (+ (artifact-ref-length artifact)
          (if output (artifact-ref-length output) 0))
       (if closing
           `((protocol-closed #t)
             (closure-certificate
              (effect
               ,effect
               ,(entity-field closing 'scope)
               ,(entity-state closing)
               ,(entity-revision closing)))
             (effect-attempt ,effect))
           `((protocol-closed #f)
             (effect-attempt ,effect))))))

  (define (route-split-children route)
    (route-split-child-kinds route))

  (define (validate-configuration! who policy routes version)
    (ensure who
            (and
             (integer? version)
             (positive? version))
            "invalid configuration version"
            version)
    (ensure who
            (and (entity? policy)
                 (eq? (entity-kind policy) 'policy)
                 (eq? (entity-state policy) 'active)
                 (= (entity-field policy 'version) version))
            "invalid policy revision"
            policy
            version)
    (ensure who
            (and (pair? routes)
                 (for-all
                  (lambda (route)
                    (and (entity? route)
                         (eq? (entity-kind route) 'route)
                         (eq? (entity-state route) 'active)
                         (= (entity-field route 'version) version)))
                  routes))
            "invalid route revision table"
            version)
    (ensure who
            (for-all
             (lambda (route)
               (memq (entity-field route 'selection) known-selections))
             routes)
            "invalid route selection"
            (map
             (lambda (route)
               (entity-field route 'selection))
             routes))
    (ensure who
            (distinct-values? (map entity-id routes))
            "duplicate route identifier")
    (let ([work-kinds
           (map
            (lambda (route)
              (entity-field route 'work-kind))
            routes)])
      (ensure who
              (and
               (for-all symbol? work-kinds)
               (not (memq 'synthesis work-kinds))
               (distinct-values? work-kinds))
              "route work kinds must be unique")
      (for-each
       (lambda (route)
         (canonical-tool-schemas (entity-field route 'tools))
         (for-each
          (lambda (child-kind)
            (ensure who
                    (memq child-kind work-kinds)
                    "split child has no route in its configuration"
                    (entity-id route)
                    child-kind
                    version))
          (route-split-children route)))
       routes)
      ;; initialize and revise decode their policy through datum->entity,
      ;; which never runs make-policy's validation -- so the registry's
      ;; shape and distinctness are enforced here, on the authority path
      ;; where the decoded entity is actually consumed.
      (ensure who
              (let ([adapters (entity-field policy 'adapters)])
                (and (list? adapters)
                     (for-all
                      (lambda (entry)
                        (or (tool-adapter-entry? entry)
                            (oracle-entry? entry)))
                      adapters)
                     (distinct-values? (map cadr adapters))))
              "invalid adapter registry"
              (entity-id policy))
      ;; Oracle declarations are the policy's authority witness: once a
      ;; configuration declares any, every route must name a declared
      ;; provider. A policy that declares none is the pre-unification
      ;; shape and stays unrestricted, so existing sessions replay.
      (let ([oracle-declarations
             (filter
              (lambda (entry)
                (eq? (car entry) 'oracle))
              (entity-field policy 'adapters))])
        (when (pair? oracle-declarations)
          (for-each
           (lambda (route)
             (ensure who
                     (find
                      (lambda (declaration)
                        (string=?
                         (cadr declaration)
                         (entity-field route 'provider)))
                      oracle-declarations)
                     "route provider has no policy oracle declaration"
                     (entity-id route)
                     (entity-field route 'provider)))
           routes))))
    #t)

  (define (initialize state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (or (session-entity state)
                (not (exact-list? payload 'initialize 8)))
            (rejection
             (if (session-entity state)
                 'already-initialized
                 'malformed-input))
            (match-tagged-list
             payload
             [(initialize workspace init-artifact policy-datum route-data
                          budget-datum lineage root-scope)
              (let ([policy (datum->entity policy-datum)]
                    [routes (map datum->entity route-data)]
                    [budget (datum->entity budget-datum)])
                (guard
                    [condition
                     (else
                      (rejection
                       'invalid-initialization
                       (condition-message condition)))]
                  (ensure 'initialize
                          (and (string? workspace)
                               (positive? (string-length workspace)))
                          "invalid workspace")
                  (require-artifact 'initialize init-artifact)
                  (validate-configuration! 'initialize policy routes 1)
                  (ensure 'initialize
                          (and (entity? budget)
                               (eq? (entity-kind budget) 'budget)
                               (eq? (entity-state budget) 'active))
                          "invalid budget")
                  (require-id 'initialize lineage)
                  (require-id 'initialize root-scope)
                  (let ([session
                         (make-entity
                          'session
                          (state-session-id state)
                          0
                          'active
                          `((workspace ,workspace)
                            (init-artifact ,init-artifact)
                            (lineage ,lineage)
                            (policy ,(entity-id policy))
                            (budget ,(entity-id budget))
                            (route-revision 1)))]
                        [scope
                         (make-entity
                          'scope root-scope 0 'active
                          `((session ,(state-session-id state))
                            (parent #f)
                            (reason #f)))]
                        ;; The empty premise set every cell inherits unless a
                        ;; fork names or extends one. research/ASSUMPTION-AUTHORITY.md.
                        [environment
                         (make-entity
                          'environment root-environment-id 0 'active
                          '((parent #f)
                            (assumptions ())))])
                    (make-transition
                     `(initialized ,(state-session-id state))
                     (append
                      (list (created session)
                            (created policy)
                            (created budget)
                            (created scope)
                            (created environment))
                      (map created routes)
                      `((fact initialized
                              (principal ,(cadr identity)))))
                     '()))))]
             [else (rejection 'malformed-input)]))))

  (define (configuration-successor routes old-route revision)
    (let ([successor
           (find
            (lambda (route)
              (eq?
               (entity-field route 'work-kind)
               (entity-field old-route 'work-kind)))
            routes)])
      (if successor
          (entity-id successor)
          `(retired ,revision))))

  (define (revise-configuration state identity payload)
    (cond
     [(not (principal? identity))
      (rejection 'principal-required)]
     [else
      (match-tagged-list
       payload
       [(revise-configuration expected policy-datum route-data)
        (let ([session (session-entity state)]
              [policy (datum->entity policy-datum)]
              [routes (map datum->entity route-data)])
          (guard
              [condition
               (else
                (rejection
                 'invalid-configuration-revision
                 (condition-message condition)))]
            (ensure 'revise-configuration
                    session
                    "session is not initialized")
            (ensure 'revise-configuration
                    (and
                     (integer? expected)
                     (positive? expected)
                     (= expected
                        (entity-field session 'route-revision)))
                    "stale configuration revision"
                    expected
                    (entity-field session 'route-revision))
            (let* ([next-version (+ expected 1)]
                   [active-policy (find-active-policy state)]
                   [active-routes
                    (filter
                     (lambda (route)
                       (eq? (entity-state route) 'active))
                     (state-entities state 'route))]
                   [new-keys
                    (cons
                     (cons 'policy (entity-id policy))
                     (map
                      (lambda (route)
                        (cons 'route (entity-id route)))
                      routes))]
                   [collision
                    (first-entity-collision state new-keys)])
              (validate-configuration!
               'revise-configuration
               policy
               routes
               next-version)
              (ensure 'revise-configuration
                      (= (entity-field active-policy 'version) expected)
                      "active policy version disagrees with session"
                      (entity-field active-policy 'version)
                      expected)
              (ensure 'revise-configuration
                      (for-all
                       (lambda (route)
                         (= (entity-field route 'version) expected))
                       active-routes)
                      "active route version disagrees with session"
                      expected)
              (ensure 'revise-configuration
                      (not collision)
                      "configuration entity identifier collision"
                      collision)
              (let* ([session-next
                      (entity-set
                       session
                       'policy (entity-id policy)
                       'route-revision next-version)]
                     [policy-next
                      (entity-change-state
                       active-policy
                       'superseded
                       'superseded-by
                       (entity-id policy))]
                     [route-events
                      (map
                       (lambda (route)
                         (changed
                          route
                          (entity-change-state
                           route
                           'superseded
                           'superseded-by
                           (configuration-successor
                            routes route next-version))))
                       active-routes)])
                (make-transition
                 `(configuration-revised
                   ,expected
                   ,next-version
                   ,(entity-id policy))
                 (append
                  (list
                   (changed session session-next)
                   (changed active-policy policy-next))
                  route-events
                  (list (created policy))
                  (map created routes))
                 '())))))]
       [else (rejection 'malformed-input)])]))

  (define (send-message state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'send-message 13))
            (rejection 'malformed-input)
            (open-work
             state identity (parse-send-message-command payload)
             (session-lineage state)
             (state-context-head state (session-lineage state))
             'send-message 'invalid-message
             ;; A principal-initiated send has no caller but the session, so
             ;; the premise set is the empty root; `fork-context' is where a
             ;; different one can be named.
             root-environment-id
             ;; `send-message' opens work in the session's workspace, as it
             ;; always has. Naming a world is what `fork-context' adds.
             #f
             '()))))

  ;; Opening work is one operation with one free value: the FRAME it runs in,
  ;; and with it the node its first context node hangs off. `send-message'
  ;; opens at the session frame's head. `fork-context' opens a fresh frame at
  ;; an existing node -- a frame whose head is still #f while its first node's
  ;; PARENT is the fork point, which is why the two are separate arguments
  ;; nowhere else in the tree needs to tell apart.
  ;;
  ;; The body below spelled `(session-lineage state)' into itself three
  ;; times, so a principal could open work at exactly one point in the
  ;; record: the end. Naming the frame is the whole of what makes any other
  ;; point reachable.
  ;;
  ;; WHO and REJECTION-TAG name the caller. Without them a fork refused for a
  ;; closed scope raised `(error 'send-message ...)` and came back tagged
  ;; `invalid-message', so `fork-context''s own tag was reachable only for the
  ;; four checks it makes before calling here.
  ;;
  ;; WORLD is the cell's filesystem: #f for the session's workspace, which is
  ;; every cell `send-message' opens, or a position a fork named. ENVIRONMENT
  ;; is the premise set the cell runs under, and PRELUDE holds the entities
  ;; that premise set needs written -- a fork that extends the root creates an
  ;; environment entity here, and every caller that only names one passes '().
  (define (open-work state identity command lineage parent who rejection-tag
                     environment world prelude)
    (let* ([scope-id (send-message-command-scope command)]
           [message-id (send-message-command-message command)]
           [artifact (send-message-command-artifact command)]
           [request-id (send-message-command-request command)]
           [work-id (send-message-command-work command)]
           [continuation-id
            (send-message-command-continuation command)]
           [provider-id (send-message-command-provider command)]
           [work-kind (send-message-command-work-kind command)]
           [verification-contract
            (send-message-command-verification command)]
           [request-ceiling
            (send-message-command-request-ceiling command)]
           [attempt-allocation
            (send-message-command-attempt-allocation command)]
           [complexity (send-message-command-complexity command)])
      (guard
          [condition
           (else
            (rejection rejection-tag (condition-message condition)))]
        (for-each
         (lambda (value) (require-id who value))
         (list scope-id message-id request-id work-id continuation-id
               provider-id))
        (require-artifact who artifact)
        (ensure who
                (symbol? work-kind)
                "invalid work kind")
        (ensure who
                (and (integer? request-ceiling)
                     (positive? request-ceiling)
                     (integer? attempt-allocation)
                     (positive? attempt-allocation)
                     (<= attempt-allocation request-ceiling)
                     (integer? complexity)
                     (>= complexity 0))
                "invalid work allocation")
        (ensure who
                (scope-accepts-work? state scope-id)
                "scope does not accept work")
        (for-each
         (lambda (kind-id)
           (ensure who
                   (not
                    (state-entity
                     state
                     (car kind-id)
                     (cdr kind-id)))
                   "duplicate domain identifier"
                   kind-id))
         (list
          (cons 'message message-id)
          (cons 'work-request request-id)
          (cons 'work-attempt work-id)
          (cons 'workflow-cont continuation-id)
          (cons 'provider-attempt provider-id)))
        (let* ([route (find-route state work-kind)]
               [_segment-bound
                (ensure
                 who
                 (<=
                  (artifact-ref-length artifact)
                  (route-segment-limit route))
                 "user message exceeds route segment bound"
                 (artifact-ref-length artifact)
                 (route-segment-limit route))]
               [node
                (make-user-node
                 lineage
                 parent
                 artifact
                 identity
                 `((protocol-closed #f)
                   (message ,message-id)))]
               [message
                (make-message
                 message-id
                 scope-id
                 'user
                 'relationship
                 artifact
                 (entity-id node) #f)]
               [route-decision
                (route-work
                 state work-kind complexity attempt-allocation)]
               [request
                (make-request
                 request-id scope-id message-id artifact
                 verification-contract request-ceiling
                 `(,work-id))]
               [continuation
                (make-continuation
                 continuation-id work-id
                 `(verify
                   ,request-id
                   ,(derived-id 'verification request-id work-id)
                   ,verification-contract)
                 `(close-request ,request-id failed)
                 `(close-request ,request-id cancelled))]
               [work
                (make-work
                 work-id request-id scope-id continuation-id
                 (if (eq? (car route-decision) 'split)
                     'coordinator
                     work-kind)
                 (entity-id route)
                 attempt-allocation
                 lineage
                 environment
                 world)]
               [context-payloads
                (append-context-payloads
                 state lineage node parent)]
               [base-events
                (append
                 (map created prelude)
                 context-payloads
                 (list
                  (created message)
                  (created request)
                  (created continuation)
                  (created work)))])
          (if (eq? (car route-decision) 'single)
              (let ([provider
                     (make-provider-plan
                      provider-id scope-id 'work-turn work-id route
                      (entity-id node))])
                (make-transition
                 `(message-accepted ,message-id ,request-id)
                 (append base-events (list (created provider)))
                 (list
                  (make-obligation-spec
                   (length base-events)
                   'compile-provider-request
                   `(provider
                     ,provider-id
                     ,scope-id
                     ,(entity-id route)
                     ,lineage
                     ,(entity-id node)
                     ,artifact
                     ())))))
              (let* ([join-id (derived-id 'join request-id work-id)]
                     [children
                      (map
                       (lambda (kind)
                         `(child
                           ,kind
                           ,(derived-id 'request join-id kind)
                           ,(derived-id 'work join-id kind)
                           ,(derived-id 'continuation join-id kind)
                           ,(derived-id 'provider join-id kind)))
                       (caddr route-decision))]
                     [join
                      (make-entity
                       'join join-id 0 'waiting
                       `((scope ,scope-id)
                         (parent-attempt ,work-id)
                         (children ,children)
                         (context-head ,(entity-id node))
                         (stimulus-artifact ,artifact)
                         (outcomes ())
                         (on-release
                          (synthesize ,provider-id))
                         (on-cancel
                          (finish-parent cancellation))
                         (released-by #f)))]
                     [collision
                      (first-entity-collision
                       state
                       (append
                        (list (cons 'join join-id))
                        (apply
                         append
                         (map
                          (lambda (child)
                            (list
                             (cons
                              'work-request
                              (list-ref child 2))
                             (cons
                              'work-attempt
                              (list-ref child 3))
                             (cons
                              'workflow-cont
                              (list-ref child 4))
                             (cons
                              'provider-attempt
                              (list-ref child 5))))
                          children))))])
                (if collision
                    (rejection
                     'duplicate-domain-identifier
                     collision)
                    (make-transition
                     `(message-accepted
                       ,message-id
                       ,request-id
                       (split ,join-id))
                     (append
                      base-events
                      (list (created join)))
                     (list
                      (make-obligation-spec
                       (length base-events)
                       'start-children
                       `(join ,join-id)))))))))))

  ;; Open work in a fresh frame rooted at an existing node.
  ;;
  ;; This is `send-message` with the frame as an argument. The payload is a
  ;; send-message payload plus the node to fork at, and everything else --
  ;; validation, ids, budget, scope, the verification contract -- is the
  ;; same code, because it is the same act: a principal starting work.
  ;;
  ;; What makes it a continuation rather than a new conversation is where it
  ;; starts. `context-path` walks the parent chain, and a lineage is a named
  ;; position in that chain rather than a set of nodes (see `context-path`),
  ;; so a frame seeded at NODE inherits everything up to NODE and nothing
  ;; after it. Two forks at one node are two futures from one past.
  ;;
  ;; It rewinds the CONTEXT and not the STATE, and that is a safety
  ;; property, not an implementation detail. Every entity stays at its
  ;; current revision: a consumed single-use authorization stays consumed, a
  ;; settled reservation stays settled, an observed effect stays observed.
  ;; Implemented instead as "replay to sequence N and continue" -- the
  ;; obvious reading of forking a log -- it would hand a principal a state
  ;; in which spent authority was unspent. See research/FORK-AUTHORITY.md.
  ;;
  ;; Scope: a fork carries one like any work, so cancellation reaches it and
  ;; it cannot outlive the scope it opened in. Verification: it carries its
  ;; own contract, so it cannot satisfy the request it forked from.
  ;;
  ;; What this does NOT fork is the world. Two cells forked from one point
  ;; share a workspace, and the authority model keeps that honest rather
  ;; than safe-and-useful: both hold the same stale `expected` digest, so
  ;; the second write is refused rather than clobbering. Branching over
  ;; conversation works; branching over edits is `(fork-context NODE WORLD
  ;; ...)`, where WORLD is a position a receipt records. research/WORLD-AUTHORITY.md.
  ;; The authority rule, and the reason it is a lookup rather than a git call:
  ;; a reducer must be pure or replay is not replay, so it cannot ask a
  ;; repository whether an oid exists. What it can ask is whether THIS
  ;; session's log records producing that world -- which is the same set,
  ;; because the only worlds nom writes are the ones its own effects left
  ;; behind, and a tree from anywhere else is not an object where the objects
  ;; are. research/WORLD-AUTHORITY.md §3.
  ;;
  ;; Mounting is otherwise an unaudited bulk write: `write-file` needs an
  ;; approval per file and a mount materialises a whole tree with none. The
  ;; restriction is not caution about principals, it is what stops mounting
  ;; from being a hole in the effect model.
  (define (session-produced-world? state world)
    (exists
     (lambda (receipt) (equal? (entity-field receipt 'world) world))
     (state-entities state 'receipt)))

  ;; The environment a fork runs under. `#f' inherits the caller's -- for a
  ;; principal-initiated fork, the root; `(environment ID)' names one the log
  ;; records; `(extend ID ...)' creates a child of the caller's environment
  ;; (the root, since a fork is principal-initiated) holding assumptions the
  ;; session already holds. A fork may never mint a premise.
  ;; research/ASSUMPTION-AUTHORITY.md section 3.
  (define (fork-environment state datum)
    (match datum
      [('environment id)
       (let ([environment (state-entity state 'environment id)])
         (ensure 'fork-context
                 environment
                 "environment was not produced by this session"
                 id)
         (values id #f))]
      [('extend . additions)
       (ensure 'fork-context
               (and (pair? additions)
                    (for-all string? additions)
                    (distinct-values? additions))
               "invalid assumption additions"
               additions)
       ;; The position is a set, so its id is derived from the sorted ids: two
       ;; forks that add the same premises in different orders name one
       ;; environment, not two.
       (let ([additions (list-sort string<? additions)])
         (for-each
          (lambda (id)
            (let ([assumption (state-entity state 'assumption id)])
              (ensure 'fork-context
                      (and assumption
                           (eq? (entity-state assumption) 'held))
                      "assumption addition is not held"
                      id)))
          additions)
         (let* ([id (derived-id 'environment root-environment-id additions)]
                [existing (state-entity state 'environment id)])
           (if existing
               (values id #f)
               (values
                id
                (make-entity
                 'environment id 0 'active
                 `((parent ,root-environment-id)
                   (assumptions ,additions)))))))]
      [#f (values root-environment-id #f)]
      [else
       (ensure 'fork-context #f "invalid fork environment" datum)
       (values root-environment-id #f)]))

  (define (fork-context state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'fork-context 16))
            (rejection 'malformed-input)
            (let ([node-id (cadr payload)]
                  [world (caddr payload)]
                  [environment-datum (list-ref payload 3)])
              (guard
                  [condition
                   (else
                    (rejection 'invalid-fork (condition-message condition)))]
                (require-id 'fork-context node-id)
                (let ([node
                       (state-entity state 'context-node node-id)]
                      [command
                       (parse-send-message-command
                        (cons 'send-message (cddddr payload)))])
                  (ensure 'fork-context
                          node
                          "fork point is not a context node"
                          node-id)
                  ;; #f is the session's own workspace, which is what a fork
                  ;; over conversation wants and what every fork got before
                  ;; worlds existed.
                  (ensure 'fork-context
                          (or (not world)
                              (and (session-produced-world? state world)
                                   #t))
                          "world was not produced by this session"
                          world)
                  ;; And that is the ONLY condition. Two candidate
                  ;; restrictions were considered and both refused; see
                  ;; research/FORK-AUTHORITY.md.
                  ;;
                  ;; Not "a node in the session's own frame": a lineage is a
                  ;; position, every frame is already readable session-wide
                  ;; through `client-context`, and authority does not travel
                  ;; with context -- a fork inherits nodes, never
                  ;; authorizations. An ownership rule would add a concept
                  ;; nothing else in the system has, to withhold what a
                  ;; principal can already read.
                  ;;
                  ;; Not "a protocol-closed node", which is what `fold`
                  ;; requires: `make-user-node` writes `(protocol-closed #f)`
                  ;; on every user message, so that rule forbids forking at a
                  ;; prompt -- the most useful fork point there is. `fold`
                  ;; needs it because a summary REPLACES a mid-turn group in
                  ;; the durable record and destroys the call/result pairing
                  ;; for good. A fork replaces nothing; it opens a new frame,
                  ;; and a mid-group prefix degrades to a fenced turn in that
                  ;; frame's prompts alone -- the same fallback every
                  ;; non-native provider already gets.
                  ;;
                  ;; A frame is named by the INVOCATION that opened it, not
                  ;; by the position it starts at. That is what makes the
                  ;; second fork at one node a second frame -- one
                  ;; continuation, invoked twice, giving two futures, which is
                  ;; the case a stack cannot express and this verb exists for.
                  ;;
                  ;; It was `(derived-id 'lineage node-id work-id)`, and the
                  ;; commit that added it claimed the pair. Only the
                  ;; invocation carries weight: work ids are swept for
                  ;; collisions by `open-work` already, so the position
                  ;; disambiguates nothing the work id has not, and dropping
                  ;; it fails no check. It also made a duplicate work id read
                  ;; as "fork frame already exists" -- a frame collision --
                  ;; when what happened was a reused identifier, which
                  ;; `open-work` reports under its own name.
                  (let-values ([(environment-id environment-entity)
                                (fork-environment state environment-datum)])
                    (open-work
                     state
                     identity
                     command
                     (derived-id
                      'lineage (send-message-command-work command))
                     ;; No seed event: the frame's first node simply has the
                     ;; fork point as its parent. A fork writes nothing that
                     ;; opening work does not already write.
                     node-id
                     'fork-context
                     'invalid-fork
                     environment-id
                     world
                     (if environment-entity
                         (list environment-entity)
                         '())))))))))

  ;; The most recent world a terminal cell's receipts record, oldest first.
  ;; This is the world a promotion would land: the cell's `world` field names
  ;; where it STARTED, which is the base; what it produced is in the receipts.
  ;; A cell with no world-bearing receipt made no position, so there is
  ;; nothing to promote and `promote` refuses.
  (define (cell-final-receipt-world state work-id)
    (let ([positions
           (filter
            (lambda (world)
              (match-tagged-list
               world
               [(world oid) (world-oid? oid)]
               [else #f]))
            (map
             (lambda (receipt) (entity-field receipt 'world))
             (filter
              (lambda (receipt)
                (let ([effect
                       (state-entity
                        state 'effect-attempt
                        (entity-field receipt 'effect))])
                  (and effect
                       (string=? (entity-field effect 'work) work-id))))
              (state-entities state 'receipt))))])
      (and (pair? positions)
           (let loop ([rest positions])
             (if (null? (cdr rest))
                 (car rest)
                 (loop (cdr rest)))))))

  ;; PROMOTE moves the session's world to a forked cell's outcome. It is the
  ;; reconciliation THREE-FORKS.md §5 names: two cells forked from one point
  ;; can both proceed because they write to different worlds, and promotion is
  ;; how one of them wins. It is a merge, merges fail, and there is no honest
  ;; automatic form of either -- so it is a command, with the authority path
  ;; research/PROMOTE-AUTHORITY.md works out.
  ;;
  ;; The reducer checks everything that is durable: the cell exists, is
  ;; terminal (a running cell has no recorded world to promote), carried a
  ;; world (promoting a session-workspace cell is a no-op dressed as a merge),
  ;; and ended at a position this session's log records. The one rule a pure
  ;; reducer cannot check -- that the session's world is still the base the
  ;; cell forked from -- is why this is an obligation and not a synchronous
  ;; transition: the runtime observes the workspace and refuses or applies.
  (define (promote state identity payload)
    (cond
     [(not (principal? identity)) (rejection 'principal-required)]
     [else
      (match-tagged-list
       payload
       [(promote cell-id promotion-id)
        (guard
            [condition
             (else
              (rejection
               'invalid-promotion (condition-message condition)))]
          (require-id 'promote cell-id)
          (require-id 'promote promotion-id)
          (let ([cell (state-entity state 'work-attempt cell-id)])
            (cond
             [(not cell) (rejection 'unknown-cell cell-id)]
             [(state-entity state 'promotion promotion-id)
              (rejection 'duplicate-promotion promotion-id)]
             [(not (memq (entity-state cell)
                         '(completed failed cancelled)))
              (rejection
               'cell-not-terminal cell-id (entity-state cell))]
             [(not (cell-world cell))
              (rejection 'cell-has-no-world cell-id)]
             [else
              (let ([target (cell-final-receipt-world state cell-id)])
                (if (not target)
                    (rejection 'cell-recorded-no-world cell-id)
                    (let ([promotion
                           (make-entity
                            'promotion promotion-id 0 'requested
                            `((scope ,(entity-field cell 'scope))
                              (cell ,cell-id)
                              (base ,(cell-world cell))
                              (target ,target)
                              (landed-world #f)
                              (reason #f)))])
                      (make-transition
                       `(promotion-requested ,promotion-id ,cell-id)
                       (list (created promotion))
                       (list
                        (make-obligation-spec
                         0
                         'run-promotion
                         `(promotion ,promotion-id)))))))])))]
       [else (rejection 'malformed-input)])]))

  ;; The runtime's report-back for a `run-promotion' obligation. The merge has
  ;; either landed -- and the world the workspace now records is the entity's
  ;; landed-world -- or refused with the reason the runtime observed. Either
  ;; way the promotion is a recorded fact with a recorded outcome, which is
  ;; what makes the command an audit trail rather than a side effect.
  (define (apply-promotion state identity payload)
    (cond
     [(not (runtime? identity))
      (rejection 'runtime-identity-required)]
     [else
      (match-tagged-list
       payload
       [(deliver obligation-id outcome)
        (let* ([obligation
                (lookup-ready-obligation
                 state obligation-id 'run-promotion)]
               [data (and obligation (obligation-payload obligation))]
               [promotion
                (match-tagged-list
                 data
                 [(promotion promotion-id)
                  (state-entity state 'promotion promotion-id)]
                 [else #f])])
          (cond
           [(not obligation)
            (rejection 'duplicate-or-invalid-delivery obligation-id)]
           [(not promotion)
            (rejection 'unknown-promotion data)]
           [(not (eq? (entity-state promotion) 'requested))
            (rejection 'promotion-not-pending
                       (entity-id promotion)
                       (entity-state promotion))]
           [else
            (match outcome
              [(promoted world)
               (if (not (world-oid? world))
                   (rejection 'malformed-promotion-outcome outcome)
                   (make-transition
                    `(promotion-landed ,(entity-id promotion) ,world)
                    (list
                     (consumed obligation)
                     (changed
                      promotion
                      (entity-change-state
                       promotion 'landed
                       'landed-world `(world ,world))))
                    '()))]
              [(promotion-refused . reason)
               ;; A refusal carries the reason the runtime observed as the
               ;; remainder of the outcome -- variable-length by design,
               ;; since different refusals name different facts.
               (make-transition
                `(promotion-refused-event
                  ,(entity-id promotion)
                  ,reason)
                (list
                 (consumed obligation)
                 (changed
                  promotion
                  (entity-change-state
                   promotion 'refused 'reason reason)))
                '())]
              [else
               (rejection 'malformed-promotion-outcome outcome)])]))]
       [else (rejection 'malformed-input)])]))

  ;; A lineage is a frame some cell is actually running in, or the session's
  ;; own. Steering is the one place a principal names a frame that need not
  ;; exist yet -- a delegated cell's frame is empty until its first turn -- so
  ;; the check is that a cell claims it, not that it has a head. Without this
  ;; a typo'd lineage would be accepted and open a frame nobody runs in, which
  ;; is the failure `client-context`'s own lineage check exists to prevent.
  (define (claimed-lineage? state lineage)
    (or (string=? lineage (session-lineage state))
        (exists
         (lambda (work) (string=? (cell-lineage work) lineage))
         (state-entities state 'work-attempt))))

  ;; STEER names the frame it corrects. It used to read
  ;; `(session-lineage state)`, so a delegated or forked cell -- every cell
  ;; whose frame is not the session's -- could not be steered at all: the
  ;; correction went into the root frame, which that cell does not compile.
  ;; The third of the three sites the frames work parameterised on the write
  ;; side and left reading the session on the read side.
  (define (steer state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'steer 5))
            (rejection 'malformed-input)
            (let ([scope-id (cadr payload)]
                  [message-id (caddr payload)]
                  [artifact (cadddr payload)]
                  [lineage (list-ref payload 4)])
              (guard
                  [condition
                   (else
                    (rejection 'invalid-steering
                               (condition-message condition)))]
                (require-id 'steer scope-id)
                (require-id 'steer message-id)
                (require-id 'steer lineage)
                (require-artifact 'steer artifact)
                (ensure 'steer
                        (scope-accepts-work? state scope-id)
                        "scope is not active")
                (ensure 'steer
                        (claimed-lineage? state lineage)
                        "no cell runs in that frame"
                        lineage)
                (let* ([node
                        (make-user-node
                         lineage
                         (state-context-head state lineage)
                         artifact identity
                         `((protocol-closed #f)
                           (steering ,message-id)))]
                       [message
                        (make-message
                         message-id
                         scope-id
                         'user
                         'relationship
                         artifact
                         (entity-id node) #f)])
                  (make-transition
                   `(steering-accepted ,message-id)
                   (append
                    (append-context-payloads state lineage node)
                    (list (created message)))
                   '())))))))

  (define (reaction-glyph? value)
    (and
     (string? value)
     (positive? (string-length value))
     (<= (string-length value) 16)
     (<= (bytevector-length (string->utf8 value)) 64)
     (for-all
      (lambda (character)
        (let ([code (char->integer character)])
          (and (not (< code 32))
               (not (= code 127)))))
      (string->list value))))

  (define (identity-principal-id identity)
    (match-tagged-list
     identity
     [(principal id) id]
     [else #f]))

  (define (add-reaction state identity payload)
    (cond
     [(not (principal? identity))
      (rejection 'principal-required)]
     [else
      (match-tagged-list
       payload
       [(react reaction-id message-id emoji)
        (let ([message
               (state-entity state 'message message-id)])
          (cond
           [(not (valid-id? reaction-id))
            (rejection 'invalid-reaction-id reaction-id)]
           [(not message)
            (rejection 'unknown-message message-id)]
           [(not (reaction-glyph? emoji))
            (rejection 'invalid-reaction-glyph emoji)]
           [(state-entity state 'reaction reaction-id)
            (rejection 'duplicate-reaction reaction-id)]
           [else
            (let ([reaction
                   (make-entity
                    'reaction reaction-id 0 'active
                    `((message ,message-id)
                      (scope ,(entity-field message 'scope))
                      (emoji ,emoji)
                      (principal
                       ,(identity-principal-id identity))
                      (reason #f)))])
              (make-transition
               `(reaction-added
                 ,reaction-id
                 ,message-id
                 ,emoji)
               (list (created reaction))
               '()))]))]
       [else (rejection 'malformed-input)])]))

  ;; A judgement formed after the fact, recorded and never consulted. The
  ;; subject is a work request or #f for the session as a whole; the evidence
  ;; is an artifact reference like every other artifact-valued field; the
  ;; head-sequence pins which trajectory prefix was judged, so a later reader
  ;; can reproject exactly what the judge saw; criteria and score are opaque
  ;; canonical data -- the store asserts who judged what and when, never what
  ;; the numbers mean. Nothing in the reducer or runtime reads an assessment
  ;; back: recording one gates nothing, retries nothing, and schedules
  ;; nothing. That is the SYNTHESIS.md §3 discipline -- record outcomes as
  ;; evidence, decide nothing -- and it is what keeps a 23%-error sensor
  ;; (LaaV's own worked case) from ever being an authority here.
  (define (record-assessment state identity payload)
    (cond
     ;; Principal-only, as command-algebra-horizon claims: assessments are
     ;; judgements about the work, and no shipped runtime sender exists.
     [(not (principal? identity))
      (rejection 'principal-required)]
     [else
      (match-tagged-list
       payload
       [(record-assessment assessment-id subject head-sequence judge
                           criteria score evidence)
        (cond
         [(not (valid-id? assessment-id))
          (rejection 'invalid-assessment-id assessment-id)]
         [(state-entity state 'assessment assessment-id)
          (rejection 'duplicate-assessment assessment-id)]
         [(and subject
               (not (state-entity state 'work-request subject)))
          (rejection 'unknown-work-request subject)]
         [(not (and (integer? head-sequence)
                    (<= 0 head-sequence)
                    (<= head-sequence (state-head-sequence state))))
          (rejection 'invalid-assessment-sequence head-sequence)]
         [(not (valid-id? judge))
          (rejection 'invalid-assessment-judge judge)]
         [(not (canonical-datum? criteria))
          (rejection 'invalid-assessment-criteria)]
         [(not (canonical-datum? score))
          (rejection 'invalid-assessment-score)]
         [(and evidence (not (artifact-ref? evidence)))
          (rejection 'invalid-assessment-evidence)]
         [else
          (let ([assessment
                 (make-entity
                  'assessment assessment-id 0 'recorded
                  `((subject ,subject)
                    (head-sequence ,head-sequence)
                    (judge ,judge)
                    (criteria ,criteria)
                    (score ,score)
                    (evidence ,evidence)))])
            (make-transition
             `(assessment-recorded
               ,assessment-id
               ,subject
               ,judge)
             (list (created assessment))
             '()))])]
       [else (rejection 'malformed-input)])]))

  (define (remove-reaction state identity payload)
    (cond
     [(not (principal? identity))
      (rejection 'principal-required)]
     [else
      (match-tagged-list
       payload
       [(remove-reaction reaction-id reason)
        (let ([reaction
               (state-entity state 'reaction reaction-id)])
          (cond
           [(not reaction)
            (rejection 'unknown-reaction reaction-id)]
           [(not
             (string=?
              (entity-field reaction 'principal)
              (identity-principal-id identity)))
            (rejection 'reaction-owner-required reaction-id)]
           [(not (eq? (entity-state reaction) 'active))
            (rejection 'reaction-not-active reaction-id)]
           [else
            (let ([removed
                   (entity-change-state
                    reaction 'removed 'reason reason)])
              (make-transition
               `(reaction-removed ,reaction-id ,reason)
               (list (changed reaction removed))
               '()))]))]
       [else (rejection 'malformed-input)])]))

  (define (find-route-by-id state route-id)
    (state-entity state 'route route-id))

  (define (cancel-planned-provider-transition obligation provider)
    (let ([cancelled
           (entity-change-state
            provider
            'cancelled-before-start
            'outcome '(cancelled scope-cancelled)
            'next '(pending cancelled))])
      (make-transition
       `(provider-cancelled-before-preparation ,(entity-id provider))
       (list
        (consumed obligation)
        (changed provider cancelled))
       (list
        (make-obligation-spec
         1
         'apply-provider-next
         `(provider ,(entity-id provider)))))))

  (define (fail-planned-provider-transition obligation provider reason)
    (let ([failed
           (entity-change-state
            provider
            'failed
            'outcome `(failed ,reason)
            'next '(pending failed))])
      (make-transition
       `(provider-preparation-failed
         ,(entity-id provider)
         ,reason)
       (list
        (consumed obligation)
        (changed provider failed))
       (list
        (make-obligation-spec
         1
         'apply-provider-next
         `(provider ,(entity-id provider)))))))

  (define (provider-compile-failed state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'provider-compile-failed 4))
            (rejection 'malformed-input)
            (let* ([obligation-id-value (cadr payload)]
                   [provider-id (caddr payload)]
                   [reason (cadddr payload)]
                   [obligation
                    (lookup-ready-obligation
                     state
                     obligation-id-value
                     'compile-provider-request)]
                   [provider
                    (state-entity
                     state 'provider-attempt provider-id)])
              (cond
               [(not obligation)
                (rejection
                 'duplicate-or-invalid-delivery obligation-id-value)]
               [(not provider)
                (rejection 'unknown-provider provider-id)]
               [(not (eq? (entity-state provider) 'planned))
                (rejection
                 'invalid-provider-state
                 provider-id
                 (entity-state provider))]
               [(not
                 (and
                  (list? (obligation-payload obligation))
                  (>= (length (obligation-payload obligation)) 2)
                  (eq? (car (obligation-payload obligation)) 'provider)
                  (string=?
                   (cadr (obligation-payload obligation))
                   provider-id)))
                (rejection 'dispatch-payload-mismatch
                           obligation-id-value)]
               [else
                (let ([failed
                       (entity-change-state
                        provider
                        'failed
                        'outcome `(failed (compile ,reason))
                        'next '(pending failed))])
                  (make-transition
                   `(provider-compile-failed ,provider-id)
                   (list
                    (consumed obligation)
                    (changed provider failed))
                   (list
                    (make-obligation-spec
                     1
                     'apply-provider-next
                     `(provider ,provider-id)))))])))))

  (define (provider-prepared state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'provider-prepared 9))
            (rejection 'malformed-input)
            (let* ([command (parse-provider-prepared-command payload)]
                   [compile-obligation-id
                    (provider-prepared-command-obligation command)]
                   [provider-id
                    (provider-prepared-command-provider command)]
                   [request-artifact
                    (provider-prepared-command-request-artifact command)]
                   [prefix-key
                    (provider-prepared-command-prefix-key command)]
                   [adapter
                    (provider-prepared-command-adapter command)]
                   [reservation-id
                    (provider-prepared-command-reservation command)]
                   [maximum-micros
                    (provider-prepared-command-maximum-micros command)]
                   [compiled-context-digest
                    (provider-prepared-command-context-digest command)]
                   [compile-obligation
                    (lookup-ready-obligation
                     state
                     compile-obligation-id
                     'compile-provider-request)]
                   [provider
                    (state-entity state 'provider-attempt provider-id)])
              (cond
               [(not compile-obligation)
                (rejection 'duplicate-or-invalid-delivery
                           compile-obligation-id)]
               [(not provider) (rejection 'unknown-provider provider-id)]
               [(not (eq? (entity-state provider) 'planned))
                (rejection 'invalid-provider-state
                           provider-id
                           (entity-state provider))]
               [(not (scope-accepts-work?
                      state
                      (entity-field provider 'scope)))
                (cancel-planned-provider-transition
                 compile-obligation provider)]
               [else
                (guard
                    [condition
                     (else
                      (rejection
                       'invalid-provider-preparation
                       (condition-message condition)))]
                  (require-artifact
                   'provider-prepared request-artifact)
                  (require-id 'provider-prepared reservation-id)
                  (ensure 'provider-prepared
                          (and
                           (provider-identity? adapter)
                           (equal?
                            adapter
                            (entity-field provider 'adapter))
                           (let ([route
                                  (find-route-by-id
                                   state
                                   (entity-field provider 'route))])
                             (and
                              route
                              (equal?
                               adapter
                               (entity-field route 'adapter)))))
                          "provider adapter identity does not match pinned route"
                          adapter
                          (entity-field provider 'adapter))
                  (ensure 'provider-prepared
                          (and (integer? maximum-micros)
                               (>= maximum-micros 0))
                          "invalid reservation")
                  (let ([route
                         (find-route-by-id
                          state
                          (entity-field provider 'route))])
                    (ensure 'provider-prepared
                            route
                            "provider route is not active")
                    (ensure 'provider-prepared
                            (= maximum-micros
                               (route-reservation
                                route
                                (artifact-ref-length
                                 request-artifact)))
                            "reservation does not match durable route pricing"
                            maximum-micros
                            (route-reservation
                             route
                             (artifact-ref-length request-artifact))))
                  (ensure 'provider-prepared
                          (string? compiled-context-digest)
                          "invalid context digest")
                  (let* ([budget (session-budget state)]
                         [consumer-kind
                          (entity-field provider 'consumer-kind)]
                         [consumer-id
                          (entity-field provider 'consumer-id)]
                         [work
                          (and
                           (eq? consumer-kind 'work-turn)
                           (state-entity
                            state 'work-attempt consumer-id))]
                         [request-id
                          (if (eq? consumer-kind 'work-turn)
                              (entity-field
                               work
                               'request)
                              #f)])
                    (cond
                     [(and work
                           (> maximum-micros
                              (- (entity-field work 'allocation)
                                 (reservation-total
                                  state 'attempt consumer-id))))
                      (fail-planned-provider-transition
                       compile-obligation
                       provider
                       `(work-budget-exceeded
                         ,consumer-id
                         ,maximum-micros
                         ,(entity-field work 'allocation)
                         ,(reservation-total
                           state 'attempt consumer-id)))]
                     [(and request-id
                           (let ([request
                                  (state-entity
                                   state 'work-request request-id)])
                             (> maximum-micros
                                (- (entity-field
                                    request 'budget-ceiling)
                                   (reservation-total
                                    state 'request request-id)))))
                      (fail-planned-provider-transition
                       compile-obligation
                       provider
                       `(request-budget-exceeded
                         ,request-id
                         ,maximum-micros))]
                     [(not (budget-can-reserve?
                            budget maximum-micros))
                      (fail-planned-provider-transition
                       compile-obligation
                       provider
                       `(session-budget-exceeded
                         ,maximum-micros
                         ,(budget-available budget)))]
                     [else
                      (let* ([prepared
                              (entity-change-state
                               provider 'prepared
                               'request-artifact request-artifact
                               'prefix-key prefix-key
                               'adapter adapter
                               'reservation reservation-id
                               'outcome
                               `(compiled-context
                                 ,compiled-context-digest))]
                             [reservation
                              (make-entity
                               'reservation reservation-id 0 'reserved
                               `((scope
                                  ,(entity-field provider 'scope))
                                 (request ,request-id)
                                 (attempt ,consumer-id)
                                 (provider-attempt ,provider-id)
                                 (reserved-micros ,maximum-micros)
                                 (settled-micros 0)
                                 (usage #f)
                                 (evidence #f)
                                 (reason #f)))]
                             [budget-next
                              (entity-set
                               budget
                               'reserved
                               (+ (entity-field budget 'reserved)
                                  maximum-micros))]
                             [fold
                              (and
                               (eq? consumer-kind 'fold-generation)
                               (state-entity
                                state 'fold-request consumer-id))]
                             [fold-next
                              (and fold
                                   (eq? (entity-state fold) 'requested)
                                   (entity-change-state
                                    fold 'generating
                                    'provider provider-id))]
                             [events
                              (append
                               (list
                                (consumed compile-obligation)
                                (changed provider prepared)
                                (created reservation))
                               (if (material-change? budget budget-next)
                                   (list
                                    (changed budget budget-next))
                                   '())
                               (if fold-next
                                   (list (changed fold fold-next))
                                   '()))])
                        (make-transition
                         `(provider-prepared ,provider-id)
                         events
                         (list
                          (make-obligation-spec
                           1
                           'provider-dispatch
                           `(provider
                             ,provider-id
                             ,adapter)))))])))])))))

  (define (lookup-ready-obligation state id expected-kind)
    (let ([obligation (state-obligation state id)])
      (and obligation
           (eq? (obligation-state obligation) 'ready)
           (eq? (obligation-kind obligation) expected-kind)
           obligation)))

  (define (start-provider state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'start-provider 4))
            (rejection 'malformed-input)
            (let* ([obligation-id-value (cadr payload)]
                   [provider-id (caddr payload)]
                   [adapter (cadddr payload)]
                   [obligation
                    (lookup-ready-obligation
                     state obligation-id-value 'provider-dispatch)]
                   [provider
                    (state-entity state 'provider-attempt provider-id)])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery
                           obligation-id-value)]
               [(not provider) (rejection 'unknown-provider provider-id)]
               [(not (eq? (entity-state provider) 'prepared))
                (rejection 'invalid-provider-state
                           provider-id
                           (entity-state provider))]
               [(not (equal? (obligation-payload obligation)
                             `(provider ,provider-id ,adapter)))
                (rejection 'dispatch-payload-mismatch
                           obligation-id-value)]
               [(not (equal? adapter (entity-field provider 'adapter)))
                (rejection 'provider-adapter-mismatch provider-id)]
               [(not
                 (scope-accepts-work?
                  state
                  (entity-field provider 'scope)))
                (let* ([cancellation
                        (cancel-provider-data state provider)]
                       [provider-next (list-ref cancellation 1)]
                       [reservation (list-ref cancellation 2)]
                       [reservation-next (list-ref cancellation 3)]
                       [budget (list-ref cancellation 4)]
                       [budget-next (list-ref cancellation 5)]
                       [events
                        (append
                         (list
                          (consumed obligation)
                          (changed provider provider-next))
                         (if reservation
                             (append
                              (list
                               (changed
                                reservation reservation-next))
                              (if
                               (material-change? budget budget-next)
                               (list
                                (changed budget budget-next))
                               '()))
                             '()))])
                  (make-transition
                   `(provider-cancelled-before-launch ,provider-id)
                   events
                   (list
                    (make-obligation-spec
                     1
                     'apply-provider-next
                     `(provider ,provider-id)))))]
               [else
                (let ([started
                       (entity-change-state
                        provider
                        'started
                        'start-obligation
                        obligation-id-value)])
                  (make-transition
                   `(provider-started ,provider-id)
                   (list
                    (consumed obligation)
                    (changed provider started))
                   '()))])))))

  (define (usage-valid? usage)
    (and (list? usage)
         (= (length usage) 8)
         (eq? (car usage) 'usage)
         (for-all
          (lambda (value)
            (and (integer? value) (>= value 0)))
          (list (list-ref usage 1)
                (list-ref usage 2)
                (list-ref usage 3)
                (list-ref usage 4)
                (list-ref usage 5)
                (list-ref usage 6)))
         (canonical-datum? (list-ref usage 7))))

  (define (make-usage-entity provider prefix-key usage)
    (make-entity
     'usage
     (derived-id 'usage provider)
     0
     'recorded
     `((provider-attempt ,provider)
       (prefix-key ,prefix-key)
       (input-tokens ,(list-ref usage 1))
       (cache-read-tokens ,(list-ref usage 2))
       (cache-write-tokens ,(list-ref usage 3))
       (output-tokens ,(list-ref usage 4))
       (cost-micros ,(list-ref usage 5))
       (latency-ms ,(list-ref usage 6))
       (provider-report ,(list-ref usage 7)))))

  (define (provider-terminal-state outcome)
    (case (car outcome)
      [(completed) 'completed]
      [(failed) 'failed]
      [(cancelled) 'cancelled-after-start]
      [(lost) 'lost]
      [else #f]))

  (define (provider-terminal state identity payload)
    (if (not (or (provider-identity? identity)
                 (recovery-identity? identity)))
        (rejection 'provider-or-recovery-identity-required)
        (if (not (exact-list? payload 'provider-terminal 4))
            (rejection 'malformed-input)
            (let* ([provider-id (cadr payload)]
                   [outcome (caddr payload)]
                   [usage (cadddr payload)]
                   [provider
                    (state-entity state 'provider-attempt provider-id)]
                   [usage-cost
                    (and
                     provider
                     (usage-valid? usage)
                     (let ([route
                            (state-entity
                             state
                             'route
                             (entity-field provider 'route))])
                       (and
                        route
                        (route-usage-cost
                         route
                         (list-ref usage 1)
                         (list-ref usage 2)
                         (list-ref usage 3)
                         (list-ref usage 4)))))])
              (cond
               [(not provider) (rejection 'unknown-provider provider-id)]
               [(not (and (list? outcome)
                          (provider-terminal-state outcome)))
                (rejection 'invalid-provider-outcome outcome)]
               [(and (eq? (car outcome) 'lost)
                     (not (recovery-identity? identity)))
                (rejection 'recovery-identity-required)]
               [(not (or (eq? usage 'unknown) (usage-valid? usage)))
                (rejection 'invalid-provider-usage usage)]
               [(and (usage-valid? usage) (not usage-cost))
                (rejection 'invalid-provider-usage-partition usage)]
               [(and
                 usage-cost
                 (not (= usage-cost (list-ref usage 5))))
                (rejection
                 'provider-usage-cost-mismatch
                 usage-cost
                 (list-ref usage 5))]
               [(not (eq? (entity-state provider) 'started))
                ;; A terminal/cancel race loser is evidence only and cannot
                ;; apply another continuation.
                (if (memq (entity-state provider)
                          '(completed failed cancelled-before-start
                                      cancelled-after-start lost))
                    (make-transition
                     `(late-provider-evidence ,provider-id)
                     `((fact late-provider-outcome
                             (,provider-id ,outcome ,usage)))
                     '())
                    (rejection 'invalid-provider-state
                               provider-id
                               (entity-state provider)))]
               [(and (provider-identity? identity)
                     (not (equal? identity
                                  (entity-field provider 'adapter))))
                (rejection 'provider-adapter-mismatch provider-id)]
               [else
                (let* ([reservation
                        (state-entity
                         state
                         'reservation
                         (entity-field provider 'reservation))]
                       [budget (session-budget state)]
                       [reserved
                        (entity-field reservation 'reserved-micros)]
                       [known-cost
                        usage-cost]
                       [usage-entity
                        (and (usage-valid? usage)
                             (make-usage-entity
                              provider-id
                              (entity-field provider 'prefix-key)
                              usage))]
                       [reservation-next
                        (if known-cost
                            (entity-change-state
                             reservation 'settled
                             'settled-micros known-cost
                             'usage
                             (and usage-entity
                                  (entity-id usage-entity)))
                            (entity-change-state
                             reservation 'unsettled
                             'usage
                             (and usage-entity
                                  (entity-id usage-entity))
                             'reason
                             'unknown-provider-charge))]
                       [budget-next
                        (reaccount-budget
                         budget
                         (- (entity-field budget 'reserved) reserved)
                         (+ (entity-field budget 'settled)
                            (if known-cost known-cost 0))
                         (+ (entity-field budget 'unsettled)
                            (if known-cost 0 reserved))
                         `(provider-overrun ,provider-id))]
                       [terminal
                        (entity-change-state
                         provider
                         (provider-terminal-state outcome)
                         'outcome outcome
                         'usage
                         (and usage-entity (entity-id usage-entity))
                         'next
                         `(pending ,(car outcome)))]
                       [events
                        (append
                         (list
                          (changed provider terminal)
                          (changed reservation reservation-next))
                         (if (material-change? budget budget-next)
                             (list (changed budget budget-next))
                             '())
                         (if usage-entity
                             (list (created usage-entity))
                             '()))])
                  (make-transition
                   `(provider-terminal ,provider-id ,(car outcome))
                   events
                   (list
                    (make-obligation-spec
                     0
                     'apply-provider-next
                     `(provider ,provider-id)))))])))))

  (define (work-provider-owner state provider)
    (and (eq? (entity-field provider 'consumer-kind) 'work-turn)
         (state-entity
          state
          'work-attempt
          (entity-field provider 'consumer-id))))

  (define (provider-applied provider)
    (entity-set provider 'next 'applied))

  (define (provider-suppressed provider)
    (entity-set provider 'next 'suppressed))

  (define (make-tool-await await-id scope work-id proposal-id provider route
                           raw-artifact)
    (make-entity
     'await await-id 0 'waiting
     `((scope ,scope)
       (owner-kind work-attempt)
       (owner-id ,work-id)
       (awaited (tool-resolution ,proposal-id))
       (target
        (resume-provider
         ,provider
         (transcript ,raw-artifact)
         ,route
         ,(derived-id 'provider provider await-id)))
       (created-by ,provider)
       (outcome #f)
       (consumed-by #f))))

  (define (make-proposal proposal-id scope work provider tool schema
                         raw-artifact args)
    (make-entity
     'proposal proposal-id 0 'raw
     `((scope ,scope)
       (work ,work)
       (provider ,provider)
       (tool ,tool)
       (schema ,schema)
       (raw-artifact ,raw-artifact)
       (args ,args)
       (execution-binding #f)
       (approval #f)
       (authorization #f)
       (effect #f)
       (rejection #f)
       (outcome #f))))

  (define (apply-answer state obligation provider work response)
    (if (not (and (= (length response) 4)
                  (valid-id? (cadr response))
                  (artifact-ref? (caddr response))
                  (<=
                   (artifact-ref-length (caddr response))
                   (provider-route-segment-limit state provider))
                  (list? (cadddr response))
                  (for-all artifact-ref? (cadddr response))))
        (rejection 'malformed-provider-answer response)
        (let* ([message-id (cadr response)]
               [artifact (caddr response)]
               [artifacts (cadddr response)]
               [node
                (make-assistant-node state (cell-lineage work) artifact
                                     (entity-id provider) #f)]
               [message
                (make-message
                 message-id
                 (entity-field work 'scope)
                 'assistant
                 (work-message-channel state work)
                 artifact
                 (entity-id node)
                 #f)]
               [collision
                (first-entity-collision
                 state
                 (list
                  (cons 'message message-id)
                  (cons
                   'context-node
                   (entity-id node))))]
               [provider-next (provider-applied provider)]
               [base
                (append
                 (list
                  (consumed obligation)
                  (changed provider provider-next))
                 (append-context-payloads
                  state (cell-lineage work) node)
                 (list (created message)))])
          (if collision
              (provider-response-error
               state obligation
               provider
               work
               `(entity-id-collision ,collision))
              (make-transition
               `(provider-answer-applied ,(entity-id provider))
               base
               (list
                (make-obligation-spec
                 1
                 'finish-work
                 `(work
                   ,(entity-id work)
                   success
                   ,(cons artifact artifacts)
                   (provider-result
                    ,(entity-id provider)
                    #f)))))))))

  (define (tool-response-valid? state provider response)
    (and (list? response)
         (= (length response) 6)
         (eq? (car response) 'tool)
         (valid-id? (cadr response))
         (symbol? (caddr response))
         (integer? (list-ref response 3))
         (artifact-ref? (list-ref response 4))
         (<=
          (artifact-ref-length (list-ref response 4))
          (* 2 (provider-route-segment-limit state provider)))
         (list? (list-ref response 5))))

  ;; A provider turn may propose several tool calls. The first becomes the
  ;; waiting await exactly as a lone proposal would; the rest are held on the
  ;; work attempt and drained one at a time as each effect resolves, so the
  ;; effect dispatcher stays serialized and the reducer keeps its
  ;; one-await-at-a-time contract.
  (define (apply-tools state obligation provider work response)
    (let ([calls (cdr response)])
      (if (not (and (pair? calls)
                    (for-all
                     (lambda (call)
                       (tool-response-valid? state provider call))
                     calls)
                    (not (duplicate-ids? (map cadr calls)))))
          (rejection 'malformed-tool-proposal response)
          (let* ([node
                  (make-assistant-node
                   state
                   (cell-lineage work)
                   (list-ref (car calls) 4)
                   (entity-id provider)
                   #f)]
                 [collision
                  (first-entity-collision
                   state
                   (append
                    (tool-call-entity-keys calls)
                    (list
                     (cons
                      'context-node
                      (entity-id node)))))])
            (if collision
                (provider-response-error
                 state obligation
                 provider
                 work
                 `(entity-id-collision ,collision))
                (apply-tool-proposal
                 state obligation provider work
                 (car calls) (cdr calls)))))))

  (define (duplicate-ids? ids)
    (and (pair? ids)
         (or (member (car ids) (cdr ids))
             (duplicate-ids? (cdr ids)))
         #t))

  (define (tool-call-entity-keys calls)
    (let loop ([rest calls] [keys '()])
      (if (null? rest)
          (reverse keys)
          (match-tagged-list
           (car rest)
           [(tool proposal-id ignored-tool ignored-schema
                  ignored-artifact ignored-args)
            (loop
             (cdr rest)
             (cons
              (cons 'await (derived-id 'await proposal-id))
              (cons (cons 'proposal proposal-id) keys)))]
           [else
            ;; `apply-tools` validates the complete batch before reaching
            ;; this helper.
            (error 'tool-call-entity-keys
                   "invalid validated tool response"
                   (car rest))]))))

  (define (apply-tool state obligation provider work response)
    (if (not (tool-response-valid? state provider response))
        (rejection 'malformed-tool-proposal response)
        (apply-tool-proposal state obligation provider work response '())))

  (define (apply-tool-proposal state obligation provider work response pending)
    (let* ([proposal-id (cadr response)]
           [tool (caddr response)]
           [schema (list-ref response 3)]
           [raw-artifact (list-ref response 4)]
           [args (list-ref response 5)]
           [await-id (derived-id 'await proposal-id)]
           [await
            (make-tool-await
             await-id
             (entity-field work 'scope)
             (entity-id work)
             proposal-id
             (entity-id provider)
             (entity-field provider 'route)
             raw-artifact)]
           [proposal
            (make-proposal
             proposal-id
             (entity-field work 'scope)
             (entity-id work)
             (entity-id provider)
             tool schema raw-artifact args)]
           [node
            (make-assistant-node
             state (cell-lineage work) raw-artifact
             (entity-id provider) #f)]
           [collision
            (first-entity-collision
             state
             (list
              (cons 'proposal proposal-id)
              (cons 'await await-id)
              (cons
               'context-node
               (entity-id node))))]
           [work-next
            (entity-set work
                        'waiting-await await-id
                        'pending-tools pending)]
           [provider-next (provider-applied provider)]
           [events
            (append
             (list
              (consumed obligation)
              (changed provider provider-next))
             (append-context-payloads
              state (cell-lineage work) node)
             (list
              (created proposal)
              (created await)
              (changed work work-next)))])
      (if collision
          (provider-response-error
           state obligation
           provider
           work
           `(entity-id-collision ,collision))
          (make-transition
           `(tool-proposed ,proposal-id)
           events
           (list
            (make-obligation-spec
             (- (length events) 3)
             'validate-proposal
             `(proposal ,proposal-id)))))))

  (define (make-workflow-await await-id scope awaited target created-by)
    (make-entity
     'await await-id 0 'waiting
     `((scope ,scope)
       (owner-kind workflow-scope)
       (owner-id ,scope)
       (awaited ,awaited)
       (target ,target)
       (created-by ,created-by)
       (outcome #f)
       (consumed-by #f))))

  (define (apply-question state obligation provider work response)
    (if (not (and (= (length response) 4)
                  (valid-id? (cadr response))
                  (valid-id? (caddr response))
                  (artifact-ref? (cadddr response))
                  (<=
                   (artifact-ref-length (cadddr response))
                   (provider-route-segment-limit state provider))))
        (rejection 'malformed-provider-question response)
        (let* ([question-id (cadr response)]
               [await-id (caddr response)]
               [message-id (derived-id 'message (cadr response))]
               [artifact (cadddr response)]
               [scope (entity-field work 'scope)]
               [node
                (make-assistant-node
                 state (cell-lineage work) artifact
                 (entity-id provider) #f)]
               [await
                (make-workflow-await
                 await-id
                 scope
                 `(user-response ,question-id)
                 `(continue-after-user
                   (resume-work
                    ,(entity-id work)
                    ,(entity-id provider)
                    ,(entity-field provider 'route)
                    ,(derived-id 'provider
                                 (entity-id provider)
                                 await-id))
                   (cancel-work ,(entity-id work)))
                 (entity-id provider))]
               [question
                (make-entity
                 'question question-id 0 'open
                 `((scope ,scope)
                   (await ,await-id)
                   (event ,(entity-id provider))
                   (artifact ,artifact)
                   (response-event #f)
                   (response-artifact #f)
                   (reason #f)))]
               [message
                (make-message
                 message-id
                 scope
                 'assistant
                 'relationship
                 artifact
                 (entity-id node)
                 #f)]
               [collision
                (first-entity-collision
                 state
                 (list
                  (cons 'question question-id)
                  (cons 'message message-id)
                  (cons 'await await-id)
                  (cons
                   'context-node
                   (entity-id node))
                  (cons
                   'provider-attempt
                   (derived-id
                    'provider
                    (entity-id provider)
                    await-id))))]
               [provider-next (provider-applied provider)]
               [events
                (append
                 (list
                  (consumed obligation)
                  (changed provider provider-next))
                 (append-context-payloads
                  state (cell-lineage work) node)
                 (list
                  (created message)
                  (created await)
                  (created question)))])
          (if collision
              (provider-response-error
               state obligation
               provider
               work
               `(entity-id-collision ,collision))
              (make-transition
               `(question-opened ,question-id ,await-id)
               events
               '())))))

  (define (child-spec join-id kind)
    `(child
      ,kind
      ,(derived-id 'request join-id kind)
      ,(derived-id 'work join-id kind)
      ,(derived-id 'continuation join-id kind)
      ,(derived-id 'provider join-id kind)))

  ;; One node per child that returned something, chained onto the caller's
  ;; head so the whole set lands in one transition. Each cites the child's
  ;; own answer artifact, so the bytes are not copied -- the caller's frame
  ;; gains a reference to what the call produced, which is what a return
  ;; value is.
  (define (join-return-nodes state parent join)
    (let ([lineage (cell-lineage parent)])
      (let loop ([rest (entity-field join 'outcomes)]
                 [head (state-context-head state lineage)]
                 [nodes '()])
        (cond
         [(null? rest) (reverse nodes)]
         [else
          (let* ([outcome (car rest)]
                 [child-id (list-ref outcome 1)]
                 [branch (list-ref outcome 2)]
                 [artifacts (list-ref outcome 3)]
                 [artifact
                  (and (pair? artifacts) (car artifacts))])
            (if (not (artifact-ref? artifact))
                ;; A child that returned no artifact -- a failure, or a
                ;; cell that answered with nothing -- contributes no node
                ;; rather than a node citing nothing.
                (loop (cdr rest) head nodes)
                (let ([node
                       (make-context-node
                        lineage
                        head
                        'tool-result
                        artifact
                        `(join ,(entity-id join))
                        'tool
                        '(tool)
                        `(,child-id)
                        (artifact-ref-length artifact)
                        `((protocol-closed #t)
                          (child ,child-id)
                          (branch ,branch)))])
                  (loop
                   (cdr rest)
                   (entity-id node)
                   (cons node nodes)))))]))))

  (define (distinct-symbols? values)
    (let loop ([rest values] [seen '()])
      (cond
       [(null? rest) #t]
       [(memq (car rest) seen) #f]
       [else
        (loop (cdr rest) (cons (car rest) seen))])))

  (define (apply-delegation state obligation provider work response)
    (if (not (and (= (length response) 4)
                  (valid-id? (cadr response))
                  (artifact-ref? (caddr response))
                  (<=
                   (artifact-ref-length (caddr response))
                   (provider-route-segment-limit state provider))
                  (pair? (cadddr response))
                  (for-all symbol? (cadddr response))))
        (rejection 'malformed-delegation response)
        (let* ([join-id (cadr response)]
               [artifact (caddr response)]
               [kinds (cadddr response)]
               [exposure
                (reservation-total
                 state 'attempt (entity-id work))]
               [remaining
                (- (entity-field work 'allocation) exposure)]
               [parent-route
                (state-entity
                 state 'route (entity-field work 'route))]
               [route-version
                (and parent-route
                     (entity-field parent-route 'version))]
               [cell-routes
                (and
                 route-version
                 (guard
                     [condition (else #f)]
                   (append
                    (map
                     (lambda (kind)
                       (find-route-version
                        state kind route-version))
                     kinds)
                    (list parent-route))))]
               [funding-minimum
                (and
                 cell-routes
                 (apply
                  + 0
                  (map route-funding-minimum cell-routes)))]
               [children (map (lambda (kind) (child-spec join-id kind)) kinds)]
               [synthesis-provider-id
                (derived-id 'provider join-id 'synthesis)]
               [node
                (make-assistant-node
                 state (cell-lineage work) artifact
                 (entity-id provider) #f)]
               [join
                (make-entity
                 'join join-id 0 'waiting
                 `((scope ,(entity-field work 'scope))
                   (parent-attempt ,(entity-id work))
                   (children ,children)
                   (context-head ,(entity-id node))
                   (stimulus-artifact ,artifact)
                   (outcomes ())
                   (on-release
                    (synthesize
                     ,synthesis-provider-id))
                   (on-cancel (finish-parent cancellation))
                   (released-by #f)))]
               [provider-next (provider-applied provider)]
               [events
                (append
                 (list
                  (consumed obligation)
                  (changed provider provider-next))
                 (append-context-payloads
                  state (cell-lineage work) node)
                 (list (created join)))]
               [collision
                (first-entity-collision
                 state
                 (append
                  (list
                   (cons 'join join-id)
                   (cons
                    'context-node
                    (entity-id node))
                   (cons
                    'provider-attempt
                    synthesis-provider-id))
                  (apply
                   append
                   (map
                    (lambda (child)
                      (list
                       (cons
                        'work-request
                        (list-ref child 2))
                       (cons
                        'work-attempt
                        (list-ref child 3))
                       (cons
                        'workflow-cont
                        (list-ref child 4))
                       (cons
                        'provider-attempt
                        (list-ref child 5))))
                    children))))])
          (cond
           [(not (distinct-symbols? kinds))
            (provider-response-error
             state obligation provider work 'duplicate-cell-kind)]
           [(state-entity state 'join join-id)
            (provider-response-error
             state obligation provider work 'duplicate-join)]
           [collision
            (provider-response-error
             state obligation
             provider
             work
             `(entity-id-collision ,collision))]
           [(not cell-routes)
            (provider-response-error
             state obligation provider work 'unroutable-cell-kind)]
           [(< remaining funding-minimum)
            (provider-response-error
             state obligation
             provider
             work
             `(insufficient-cell-allocation
               ,remaining
               ,funding-minimum))]
           [else
            (make-transition
             `(delegation-started ,join-id)
             events
             (list
              (make-obligation-spec
               (- (length events) 1)
               'start-children
               `(join ,join-id))))]))))

  (define (fold-provider-owner state provider)
    (and (eq? (entity-field provider 'consumer-kind) 'fold-generation)
         (state-entity
          state
          'fold-request
          (entity-field provider 'consumer-id))))

  (define (apply-fold-provider state obligation provider fold outcome now)
    (let ([provider-next (provider-applied provider)])
      (if (and (eq? (entity-state provider) 'completed)
               (exact-list? outcome 'completed 2)
               (exact-list? (cadr outcome) 'fold-candidate 3)
               (artifact-ref? (cadr (cadr outcome)))
               (integer? (caddr (cadr outcome)))
               (positive? (caddr (cadr outcome))))
          (let* ([reported (cadr outcome)]
                 [artifact (cadr reported)]
                 ;; Provider token counts are telemetry. The durable context
                 ;; bound uses the tokenizer-independent byte upper bound.
                 [candidate
                  `(fold-candidate
                    ,artifact
                    ,(artifact-ref-length artifact))]
                 [fold-next
                  (entity-change-state
                   fold
                   'candidate
                   'candidate candidate)])
            (make-transition
             `(fold-candidate-ready ,(entity-id fold))
             (list
              (consumed obligation)
              (changed provider provider-next)
              (changed fold fold-next))
             (list
              (make-obligation-spec
               2
               'validate-fold-candidate
               `(fold ,(entity-id fold))))))
          (let* ([attempt (entity-field fold 'attempt)]
                 [transient?
                  (memq
                   (entity-state provider)
                   '(failed lost))]
                 [retry?
                  (and transient? (< attempt 2))]
                 [retry-class
                  (cond
                   [retry? 'transient]
                   [transient? 'exhausted]
                   [(memq
                     (entity-state provider)
                     '(cancelled-before-start cancelled-after-start))
                    'cancelled]
                   [else 'deterministic])]
                 [retry-after
                  (and
                   retry?
                   (+
                    now
                    (* 100 (expt 2 attempt))))]
                 [fold-next
                  (entity-change-state
                   fold
                   'failed
                   'reason
                   `(provider-terminal ,outcome)
                   'retry-class retry-class
                   'retry-after-ms retry-after)])
            (make-transition
             `(fold-failed
               ,(entity-id fold)
               ,retry-class
               ,retry-after)
             (list
              (consumed obligation)
              (changed provider provider-next)
              (changed fold fold-next))
             '())))))

  ;; A work turn used to be single-shot. Every provider response the domain
  ;; would not accept finished the work as `failure`, and `child-failure`
  ;; propagates that to a delegating parent, so one rejected response anywhere
  ;; killed the whole tree. Observed live: a model that delegated recursively
  ;; until a cell could not fund another split lost the entire run to
  ;; `insufficient-cell-allocation`, having done nothing wrong that it could
  ;; not have done differently if told.
  ;;
  ;; A rejection the model can act on now becomes another turn in the same work
  ;; cell, carrying the reason as invocation-local tail. The tail renders into
  ;; the dynamic half of the prompt, so a correction never enters the cacheable
  ;; prefix and cannot fragment the prefix cache.
  ;; Four, not two. Two was a guess made before any of this had run against a
  ;; model, and the argument for raising it is the asymmetry rather than any
  ;; particular number: too high spends a few turns from an allocation that
  ;; already bounds them, too low throws away a cell and with it every child
  ;; that cell was joining. One is cheap and recoverable, the other is not.
  ;;
  ;; The comparison agrees on direction. Hermes, opencode, OpenClaw and codex
  ;; do not cap corrections separately at all -- they feed the rejection back
  ;; and let the general turn budget stop it, which is effectively a much
  ;; larger number than either two or four. Nothing observed suggests a cap
  ;; this tight, and no live run has yet spent even the second correction.
  ;; --- closed vocabulary horizons ------------------------------------------
  ;; Each of these names what a closed set made inexpressible. Adding to the
  ;; underlying set must revisit the horizon; adding without revisiting is
  ;; a silent vocabulary extension, which is what horizons exist to prevent.

  ;; The provider consumer-kind set: what kinds of computation can own a
  ;; provider attempt. Adding a third kind (e.g. 'synthesis for post-join
  ;; merging) changes what the runtime can schedule and must be deliberate.
  (define known-provider-consumer-kinds '(work-turn fold-generation))

  (define provider-consumer-kind-horizon
    (string-append
     "provider consumer kinds are exactly two, and each names a scheduling"
     " category the runtime drives differently. (1) work-turn: computation"
     " on behalf of a user request, budgeted against the request's ceiling"
     " and folded like any other context consumer. (2) fold-generation:"
     " background compaction, budgeted against the session's fold policy"
     " and exempt from the work-turn correction path. A third kind -- say"
     " 'synthesis for post-join merging -- would mean the runtime schedules"
     " something that is neither user-driven nor compaction, which needs its"
     " own budget policy, its own fold interaction rules, and a decision"
     " about whose authority can start it."))

  ;; The await target algebra: which owner/target pairs can legally pair.
  ;; THEORY.md 7.2 pins this as WorkAttempt + ResumeProvider or
  ;; WorkflowScope + ContinueAfterUser/ContinueAfterApproval.
  (define known-await-targets
    '(resume-provider continue-after-user continue-after-approval))

  (define await-target-horizon
    (string-append
     "await targets are exactly three owner/target pairs, and each names a"
     " different party that may suspend and later resume computation. (1)"
     " resume-provider, owned by a work-attempt: an effect or question has"
     " resolved and the same cell's provider turn continues. (2)"
     " continue-after-user, owned by a workflow-scope: a principal's answer"
     " resumes the scope. (3) continue-after-approval, owned by a"
     " workflow-scope: an approval decision resumes it. A fourth target"
     " means a new protocol participant with its own authority model -- a"
     " party that can hold live computation hostage, which is precisely"
     " what the existing three were shaped to enumerate."))

  ;; The principal command algebra: what a principal may ask nom to do.
  ;; The census is derived from the dispatch in `reduce', which is the one
  ;; place command tags meet their handlers; every tag here carries a
  ;; `principal?' identity gate. Runtime-, effect- and verifier-identity
  ;; tags (provider-prepared, start-effect, recover, deliver, ...) form the
  ;; machine half of the same algebra and are deliberately not listed --
  ;; principals cannot issue them, so they are not authority paths a user
  ;; can open. A new principal command means a new way to affect session
  ;; state, which means validation and an audit trail.
  (define principal-commands
    '(initialize revise-configuration send-message fork-context steer
                 grant deny respond assume retract pin unpin cancel-scope
                 react remove-reaction record-assessment retry-fold
                 open-user-wait reconcile-effect reconcile-charge release-exposure
                 promote))

  (define command-algebra-horizon
    (string-append
     "principal commands are exactly the "
     (number->string (length principal-commands))
     " of principal-commands, in five classes by what they touch. (1)"
     " Session lifecycle: initialize and revise-configuration, which create"
     " the session and swap its immutable configuration generations. (2)"
     " Work direction: send-message, fork-context, steer, cancel-scope,"
     " open-user-wait and respond, through which a principal starts,"
     " corrects, stops and answers work. fork-context is send-message with"
     " the frame as an argument: it opens work in a fresh frame rooted at"
     " an existing context node, so the new cell inherits the record up to"
     " that node and nothing after it. It rewinds the context and not the"
     " state -- every entity keeps its current revision, so spent authority"
     " stays spent -- which is what keeps it a way to continue differently"
     " rather than a way to re-spend. steer names a frame for the same"
     " reason fork-context does: a correction belongs in the frame the cell"
     " being corrected compiles, and reading the session's frame meant no"
     " cell outside it could be steered at all. (3) Authority decisions:"
     " grant and deny, the two ways"
     " an approval resolves. (4) Annotation and assessment: pin, unpin,"
     " react, remove-reaction, record-assessment and retry-fold -- facts"
     " about the work rather than changes to it. promote is the one command"
     " that changes the world rather than the record: it moves the session's"
     " world position to a forked cell's outcome, and because that is a"
     " merge and merges fail it is a principal decision, validated against"
     " the durable facts here and executed by the runtime against the live"
     " workspace (research/PROMOTE-AUTHORITY.md). (5) Presupposition: assume"
     " and retract, the two commands about what the work takes as given. An"
     " assumption is a premise, not a fact about the work: it is defeasible,"
     " two cells may hold different premise sets at once, and retracting one"
     " is a decision the durable record has to carry"
     " (research/ASSUMPTION-AUTHORITY.md). The remaining census entries"
     " (reconcile-effect, reconcile-charge, release-exposure) reconcile"
     " external evidence with the ledger. A new command means a new way for"
     " a principal to affect session state, which means a new authority path"
     " that needs its own validation and audit trail."))

  (define maximum-work-corrections 4)

  ;; Not every rejection is the model's to fix. An id collision, an unavailable
  ;; route or a duplicate join reproduces exactly on a retry and would only
  ;; spend budget to fail identically. What a model can be told and do
  ;; differently is: a response that did not parse, a response shape that is
  ;; not in the protocol, a delegation naming one kind twice or a kind with no
  ;; route, and a split the cell cannot fund -- for which the answer is to stop
  ;; delegating and do the work.
  (define (correctable-rejection? reason)
    (and
     ;; Every pair-shaped reason reaching this predicate with car
     ;; 'invalid is produced by exactly one site: the uniform oracle
     ;; gate's verdicts (validate-oracle-response, this file). Extend
     ;; that enumeration there, not here; a future second producer must
     ;; decide explicitly whether its refusals deserve budget-spending
     ;; corrections or terminal failure.
     (or (memq
          (if (pair? reason) (car reason) reason)
          '(malformed-provider-response
            unknown-provider-response
            duplicate-cell-kind
            unroutable-cell-kind
            insufficient-cell-allocation
            context-exhausted))
         (and (pair? reason) (eq? (car reason) 'invalid)))
     #t))

  ;; What the context path already costs, in the measure every fold bound uses.
  ;;
  ;; The view, not the stored path. Appending a summary leaves the nodes it
  ;; covers on the lineage, so the two diverge the moment a fold lands, and
  ;; this figure gates whether a tool result still fits in the request. A raw
  ;; walk would count the bytes a summary has already replaced and refuse the
  ;; tool as `context-exhausted` over history the prompt no longer carries --
  ;; and no fold can relieve it, because the fold has already happened.
  (define (context-path-bytes state route lineage)
    (let* ([select
            (route-selection-selector
             (entity-field route 'selection))])
      (apply
       + 0
       (map
        (lambda (node)
          (entity-field node 'token-estimate))
        ;; The route's own selection, because the question is whether the
        ;; request *this route compiles* still has room, and the route is
        ;; what decides which nodes that request carries. Naming one
        ;; selection here would over-count a bounded one -- refusing a tool
        ;; turn a `selection-recent` route could afford -- and under-count
        ;; anything that renders more.
        ;;
        ;; The store is `#f`: `selection-retrieval` needs one to rank, and
        ;; without it falls through to `selection-recent`, which is the same
        ;; node count. That is the figure this check wants and not the
        ;; ranking, so the fall-through is not a loss here.
        (select #f state lineage (state-context-head state lineage) #f)))))

  ;; A tool result cannot be un-admitted once it exists, and no fold can run
  ;; inside a request to make room for it -- `protocol-boundary-closed?` needs
  ;; a terminal work-request and nothing is terminal mid-request. So the room
  ;; has to be checked before the tool runs. The result's size is not knowable
  ;; then, which is why `route-context-allowance` has already set a segment
  ;; aside for it rather than this check trying to guess.
  ;;
  ;; This is deliberately not a proposal-level refusal. Refusing the proposal
  ;; and handing the model an ordinary tool result leaves it free to propose
  ;; another one, and nothing in that loop reduces the context that caused the
  ;; refusal, so the cell spins until its budget is gone. Routing it through
  ;; the corrective path instead means the model is told once per turn, out of
  ;; a supply of four, and the cell ends with `(context-exhausted ...)` on the
  ;; record if it never answers. Answering is always still available: this
  ;; gates the tool-bearing responses only.
  (define (context-exhaustion state work)
    (let ([route
           (and work
                (state-entity
                 state 'route (entity-field work 'route)))])
      (and route
           (let ([allowance (route-context-allowance route)])
             (and (positive? allowance)
                  (let ([used
                         (context-path-bytes
                          state route (cell-lineage work))])
                    (and (> used allowance)
                         `(context-exhausted ,used ,allowance))))))))

  ;; The attempt number is derived, not stored. Probing the ids this function
  ;; would mint keeps the count out of the work entity, so no durable entity
  ;; shape changes, nothing has to migrate, and replay stays deterministic.
  (define (next-correction-provider-id state work)
    (let loop ([number 1])
      (and
       (<= number maximum-work-corrections)
       (let ([provider-id
              (derived-id
               'provider (entity-id work) 'correction number)])
         (if (state-entity state 'provider-attempt provider-id)
             (loop (+ number 1))
             provider-id)))))

  (define (work-correction-transition state obligation provider work reason)
    (let* ([provider-id (next-correction-provider-id state work)]
           [head (state-context-head state (cell-lineage work))]
           [route
            (and provider-id
                 (state-entity
                  state 'route (entity-field work 'route)))]
           [next
            (and route
                 (make-provider-plan
                  provider-id
                  (entity-field work 'scope)
                  'work-turn
                  (entity-id work)
                  route
                  head))]
           [collision
            (and next
                 (first-entity-collision
                  state
                  (list (cons 'provider-attempt provider-id))))])
      (and
       next
       (not collision)
       (let ([events
              (list
               (consumed obligation)
               (changed provider (provider-applied provider))
               (created next))])
         (make-transition
          `(provider-response-corrected
            ,(entity-id provider)
            ,provider-id
            ,reason)
          events
          (list
           (make-obligation-spec
            (- (length events) 1)
            'compile-provider-request
            `(provider
              ,provider-id
              ,(entity-field work 'scope)
              ,(entity-id route)
              ,(cell-lineage work)
              ,head
              #f
              ((rejected-response ,reason))))))))))

  (define (provider-response-error state obligation provider work reason)
    (or
     (and (correctable-rejection? reason)
          (work-correction-transition
           state obligation provider work reason))
     (make-transition
      `(provider-response-malformed ,(entity-id provider) ,reason)
      (list
       (consumed obligation)
       (changed provider (provider-applied provider)))
      (list
       (make-obligation-spec
        1
        'finish-work
        `(work ,(entity-id work) failure () ,reason))))))

  ;; --- uniform oracle gate ---------------------------------------------------
  ;;
  ;; One validation seam between oracle completion and interpretation. A
  ;; response arrives here identically whether the oracle was a model over
  ;; HTTP, a callback, a human, or the decision cache; this procedure checks
  ;; it against exactly one schema: ids, artifact bounds, route tool
  ;; membership, and the declared argument refinements -- before any arm of
  ;; the dispatch runs. What it deliberately does NOT read: reasoning traces
  ;; and free text, which have no schema. The point is that "the human is an
  ;; oracle" is architecture only if a human's malformed output is refused
  ;; through the same corrective turn a model's would be.
  (define (validate-oracle-call route call)
    (match-tagged-list call
                       [(tool proposal-id tool-name ordinal raw arguments)
                        (cond
                         [(not (valid-id? proposal-id))
                          '(invalid invalid-proposal-id)]
                         [(not (memq tool-name (entity-field route 'tools)))
                          `(invalid unknown-tool ,tool-name)]
                         [(not (and (integer? ordinal) (positive? ordinal)))
                          '(invalid invalid-proposal-ordinal)]
                         [(not (artifact-ref? raw))
                          '(invalid invalid-response-artifact)]
                         [(> (artifact-ref-length raw)
                             (* 2 (route-segment-limit route)))
                          '(invalid oversized-response)]
                         [else
                          (let ([verdict
                                 (validate-args
                                  tool-name arguments (route-segment-limit route))])
                            (if (eq? (car verdict) 'valid) 'ok verdict))])]
                       [else '(invalid malformed-tool-call)]))

  (define (validate-oracle-response route response)
    (define limit (route-segment-limit route))
    (define (bounded-artifact? reference)
      (and (artifact-ref? reference) (<= (artifact-ref-length reference) limit)))
    ;; The variadic tools shape sits outside match-tagged-list, which pins
    ;; exact lengths; its members are checked as fixed 6-element calls.
    (define (tool-batch-verdict calls)
      (cond
       [(not (and (pair? calls)
                  (for-all (lambda (call) (exact-list? call 'tool 6)) calls)))
        '(invalid malformed-tool-batch)]
       [(not (distinct-ids? calls))
        '(invalid duplicate-proposal-id)]
       [else
        (let loop ([rest calls])
          (cond
           [(null? rest) 'ok]
           [else
            (let ([verdict (validate-oracle-call route (car rest))])
              (if (eq? verdict 'ok) (loop (cdr rest)) verdict))]))]))
    (define (distinct-ids? calls)
      (let ([ids (map cadr calls)])
        (and (for-all valid-id? ids)
             (not (duplicate-ids? ids)))))
    (case (car response)
      [(answer)
       (match-tagged-list response
                          [(answer message-id artifact attachments)
                           (if (and (valid-id? message-id)
                                    (bounded-artifact? artifact)
                                    (list? attachments)
                                    ;; Attachments ride into later prompts unexamined
                                    ;; downstream, so they meet the same bound discipline
                                    ;; as every other artifact carrier: count, each, total.
                                    (<= (length attachments) 8)
                                    (for-all bounded-artifact? attachments)
                                    (<= (apply + 0
                                               (map artifact-ref-length attachments))
                                        (* 2 limit)))
                               'ok
                               '(invalid malformed-answer))]
                          [else '(invalid malformed-answer)])]
      [(tool) (validate-oracle-call route response)]
      [(tools) (tool-batch-verdict (cdr response))]
      [(question)
       (match-tagged-list response
                          [(question question-id await-id text-artifact)
                           (if (and (valid-id? question-id)
                                    (valid-id? await-id)
                                    (bounded-artifact? text-artifact))
                               'ok
                               '(invalid malformed-question))]
                          [else '(invalid malformed-question)])]
      [(delegate)
       (match-tagged-list response
                          [(delegate join-id prompt kinds)
                           (if (and (valid-id? join-id)
                                    (bounded-artifact? prompt)
                                    (pair? kinds)
                                    (<= (length kinds) 8)
                                    (for-all symbol? kinds)
                                    (for-all
                                     (lambda (kind) (memq kind '(coding research verification)))
                                     kinds)
                                    (distinct-symbols? kinds))
                               'ok
                               '(invalid malformed-delegation))]
                          [else '(invalid malformed-delegation)])]
      [else '(invalid unknown-provider-response)]))

  (define (apply-completed-provider state obligation provider work)
    (let* ([outcome (entity-field provider 'outcome)]
           [response
            (and (exact-list? outcome 'completed 2)
                 (cadr outcome))])
      (if (not (and (pair? response) (symbol? (car response))))
          (provider-response-error
           state obligation provider work 'malformed-provider-response)
          (let* ([route
                  (state-entity
                   state 'route (entity-field provider 'route))])
            ;; The gate runs before dispatch so every oracle kind -- model,
            ;; callback, human, cache -- is refused identically; the arms
            ;; below may trust shape.
            (if (not route)
                (provider-response-error
                 state obligation provider work 'provider-route-unavailable)
                (let ([verdict
                       (validate-oracle-response route response)])
                  (if (not (eq? verdict 'ok))
                      (provider-response-error
                       state obligation provider work verdict)
                      (case (car response)
                        [(answer)
                         (apply-answer state obligation provider work response)]
                        [(tool tools)
                         (cond
                          [(context-exhaustion state work)
                           => (lambda (reason)
                                (provider-response-error
                                 state obligation provider work reason))]
                          [(eq? (car response) 'tool)
                           (apply-tool state obligation provider work response)]
                          [else
                           (apply-tools state obligation provider work response)])]
                        [(question)
                         (apply-question state obligation provider work response)]
                        [(delegate)
                         (apply-delegation state obligation provider work response)]
                        [else
                         (provider-response-error
                          state obligation provider work 'unknown-provider-response)]))))))))

  ;; A response the adapter could not turn into a protocol value never reaches
  ;; provider-response-error -- it arrives here, as a terminal failed attempt.
  ;; That is where invalid tool arguments land, which is the model mistake a
  ;; live model actually makes most often, so the corrective path has to cover
  ;; it too. An HTTP or transport failure is deliberately not corrected here:
  ;; the transport already retried it, and re-asking would only repeat that.
  (define (model-authored-failure? provider)
    (let ([outcome (entity-field provider 'outcome)])
      (and (exact-list? outcome 'failed 2)
           (pair? (cadr outcome))
           (eq? (car (cadr outcome)) 'malformed-provider-response))))

  ;; A correction is only worth a turn if it says what to correct. The adapter
  ;; records `(malformed-provider-response ARTIFACT MESSAGE)`, where the message
  ;; is the decoder's own account of what it could not accept -- and this path
  ;; used to hand the model the bare tag, so it was told that its response was
  ;; refused but not why, and its best available move was to guess.
  ;;
  ;; The artifact reference is dropped rather than forwarded: it is the model's
  ;; own response, which it does not need read back to it, and it is the large
  ;; half of the pair.
  (define (model-authored-failure-reason provider)
    (let ([detail (cadr (entity-field provider 'outcome))])
      (if (and (exact-list? detail 'malformed-provider-response 3)
               (string? (caddr detail)))
          `(malformed-provider-response ,(caddr detail))
          'malformed-provider-response)))

  (define (apply-terminal-provider state obligation provider work)
    (let ([branch
           (if (memq (entity-state provider)
                     '(cancelled-before-start cancelled-after-start))
               'cancellation
               'failure)])
      (or
       (and (eq? branch 'failure)
            (model-authored-failure? provider)
            (work-correction-transition
             state obligation provider work
             (model-authored-failure-reason provider)))
       (make-transition
        `(provider-terminal-applied ,(entity-id provider) ,branch)
        (list
         (consumed obligation)
         (changed provider (provider-applied provider)))
        (list
         (make-obligation-spec
          1
          'finish-work
          `(work
            ,(entity-id work)
            ,branch
            ()
            (provider-result
             ,(entity-id provider)
             ,(entity-field provider 'outcome)))))))))

  (define (provider-steered? state provider work)
    (steering-after-context-head?
     state
     (cell-lineage work)
     (entity-field provider 'context-head)
     (entity-field work 'scope)))

  (define (steering-replan-transition state obligation provider work
                                      suppress-provider?)
    (let* ([head
            (state-context-head state (cell-lineage work))]
           [provider-id
            (derived-id
             'provider
             'steering
             (entity-id provider)
             head)]
           [route
            (state-entity
             state 'route (entity-field work 'route))]
           [next
            (and
             route
             (make-provider-plan
              provider-id
              (entity-field work 'scope)
              'work-turn
              (entity-id work)
              route
              head))]
           [collision
            (and
             next
             (first-entity-collision
              state
              (list
               (cons 'provider-attempt provider-id))))])
      (cond
       ((not route)
        (provider-response-error
         state obligation provider work
         '(steering-route-unavailable)))
       (collision
        (provider-response-error
         state obligation provider work
         `(entity-id-collision ,collision)))
       (else
        (let ([events
               (append
                (list (consumed obligation))
                (if suppress-provider?
                    (list
                     (changed
                      provider
                      (provider-suppressed provider)))
                    '())
                (list (created next)))])
          (make-transition
           `(provider-superseded-by-steering
             ,(entity-id provider)
             ,provider-id)
           events
           (list
            (make-obligation-spec
             (- (length events) 1)
             'compile-provider-request
             `(provider
               ,provider-id
               ,(entity-field work 'scope)
               ,(entity-id route)
               ,(cell-lineage work)
               ,head
               #f
               ((steered-from
                 ,(entity-id provider))))))))))))

  (define (apply-provider-next state identity payload)
    (cond
     [(not (runtime? identity))
      (rejection 'runtime-identity-required)]
     [(not (and
            (list? payload)
            (memv (length payload) '(2 3))
            (eq? (car payload) 'deliver)
            (or
             (= (length payload) 2)
             (and
              (integer? (caddr payload))
              (>= (caddr payload) 0)))))
      (rejection 'malformed-input)]
     [else
      (let* ([obligation-id-value (cadr payload)]
             [obligation
              (lookup-ready-obligation
               state obligation-id-value 'apply-provider-next)])
        (if (not obligation)
            (rejection
             'duplicate-or-invalid-delivery obligation-id-value)
            (let* ([data (obligation-payload obligation)]
                   [provider-id
                    (and (exact-list? data 'provider 2) (cadr data))]
                   [provider
                    (and provider-id
                         (state-entity
                          state 'provider-attempt provider-id))])
              (cond
               [(not provider)
                (rejection 'unknown-provider provider-id)]
               [(not
                 (and
                  (memq
                   (entity-state provider)
                   '(completed failed cancelled-before-start
                               cancelled-after-start lost))
                  (pair? (entity-field provider 'next))
                  (eq? (car (entity-field provider 'next)) 'pending)))
                (rejection 'provider-next-not-pending provider-id)]
               [else
                (let ([work (work-provider-owner state provider)]
                      [fold (fold-provider-owner state provider)])
                  (cond
                   [(and work
                         (not (eq? (entity-state work) 'running)))
                    (make-transition
                     `(provider-next-suppressed ,provider-id)
                     (list
                      (consumed obligation)
                      (changed
                       provider
                       (provider-suppressed provider)))
                     '())]
                   [(and work (provider-steered? state provider work))
                    (steering-replan-transition
                     state obligation provider work #t)]
                   [fold
                    (if (memq (entity-state fold)
                              '(generating requested))
                        (apply-fold-provider
                         state obligation provider fold
                         (entity-field provider 'outcome)
                         (if (= (length payload) 3)
                             (caddr payload)
                             0))
                        (make-transition
                         `(provider-next-suppressed ,provider-id)
                         (list
                          (consumed obligation)
                          (changed
                           provider
                           (provider-suppressed provider)))
                         '()))]
                   [(not work)
                    (rejection
                     'missing-provider-consumer provider-id)]
                   [(eq? (entity-state provider) 'completed)
                    (apply-completed-provider
                     state obligation provider work)]
                   [else
                    (apply-terminal-provider
                     state obligation provider work)]))]))))]))

  ;; Additional continuation handlers are defined below; reduce dispatch is at
  ;; the end of the library so every branch remains visible in one place.

  (define (tool-await-for state proposal-id work-id)
    (find
     (lambda (await)
       (and (eq? (entity-state await) 'waiting)
            (eq? (entity-field await 'owner-kind) 'work-attempt)
            (string=? (entity-field await 'owner-id) work-id)
            (equal? (entity-field await 'awaited)
                    `(tool-resolution ,proposal-id))))
     (state-entities state 'await)))

  (define (tool-rejection-transition state obligation proposal reason
                                     intermediate-state binding prefix-events)
    (let* ([work-id (entity-field proposal 'work)]
           [work (state-entity state 'work-attempt work-id)]
           [await (tool-await-for state (entity-id proposal) work-id)]
           [intermediate
            (entity-change-state
             proposal
             intermediate-state
             'execution-binding binding
             'rejection reason)]
           [rejected
            (entity-change-state
             intermediate
             'rejected
             'rejection reason)]
           [base
            (append
             (list (consumed obligation))
             prefix-events
             (list
              (changed proposal intermediate)
              (changed intermediate rejected)))])
      (if (and await work (eq? (entity-state work) 'running))
          (let* ([await-next
                  (entity-change-state
                   await
                   'consumed
                   'outcome
                   `(tool-rejected ,(entity-id proposal) ,reason)
                   'consumed-by
                   (entity-id proposal))]
                 [work-next
                  (entity-set work
                              'waiting-await #f
                              'pending-tools '())]
                 [events
                  (append
                   base
                   (list
                    (changed await await-next)
                    (changed work work-next)))])
            (make-transition
             `(tool-rejected ,(entity-id proposal) ,reason)
             events
             (list
              (make-obligation-spec
               (+ 2 (length prefix-events))
               'resume-provider
               `(await
                 ,(entity-id await)
                 ,(entity-field proposal 'provider)
                 ,work-id
                 ,(entity-field
                   (state-entity
                    state
                    'provider-attempt
                    (entity-field proposal 'provider))
                   'route)
                 (tool-rejected
                  ,(entity-id proposal)
                  ,reason))))))
          (make-transition
           `(tool-rejected-suppressed ,(entity-id proposal) ,reason)
           base
           '()))))

  (define (approval-default policy name fallback)
    (let* ([defaults (entity-field policy 'approval-defaults)]
           [entry
            (and (pair? defaults)
                 (find
                  (lambda (value)
                    (and (list? value)
                         (= (length value) 2)
                         (eq? (car value) name)))
                  (cdr defaults)))])
      (if entry (cadr entry) fallback)))

  (define (policy-for-proposal state proposal)
    (let* ([work
            (state-entity
             state
             'work-attempt
             (entity-field proposal 'work))]
           [route
            (and
             work
             (state-entity
              state 'route (entity-field work 'route)))])
      (ensure 'policy-for-proposal
              route
              "proposal has no owned route revision"
              (entity-id proposal))
      (find-policy-version
       state (entity-field route 'version))))

  (define (effect-adapter-identity validated)
    (let ([adapter (validated-adapter validated)])
      `(effect-adapter
        ,(symbol->string (validated-tool validated))
        ,(list-ref adapter 3)
        ,(list-ref adapter 4))))

  ;; Authorization construction takes the matched await explicitly; no engine
  ;; is allowed to reconstruct control ownership from proposal prose.
  (define (authorize-proposal-transition state obligation proposal validated
                                         approval-id prefix-events)
    (let* ([await
            (tool-await-for
             state
             (entity-id proposal)
             (entity-field proposal 'work))]
           [proposal-id (entity-id proposal)]
           [authorization-id (derived-id 'authorization proposal-id)]
           [effect-id (derived-id 'effect proposal-id)]
           [digest (validated-execution-digest validated)])
      (if (not await)
          (make-transition
           `(authorization-suppressed ,proposal-id)
           (append prefix-events (list (consumed obligation)))
           '())
          (let* ([proposal-next
                  (entity-change-state
                   proposal
                   'authorized
                   'execution-binding
                   (validated-execution-binding validated)
                   'approval approval-id
                   'authorization authorization-id
                   'effect effect-id)]
                 [authorization
                  (make-entity
                   'authorization authorization-id 0 'available
                   `((scope ,(entity-field proposal 'scope))
                     (proposal ,proposal-id)
                     (execution-digest ,digest)
                     (approval ,approval-id)
                     (single-use #t)
                     (consumed-by #f)
                     (reason #f)))]
                 [authorization-used
                  (entity-change-state
                   authorization 'consumed
                   'consumed-by effect-id)]
                 [effect
                  (make-entity
                   'effect-attempt effect-id 0 'prepared
                   `((scope ,(entity-field proposal 'scope))
                     (work ,(entity-field proposal 'work))
                     (proposal ,proposal-id)
                     (authorization ,authorization-id)
                     (await ,(entity-id await))
                     (execution-digest ,digest)
                     (adapter ,(effect-adapter-identity validated))
                     (containment ,(validated-containment validated))
                     (footprint ,(validated-footprint validated))
                     (preconditions
                      ,(validated-preconditions validated))
                     (start-obligation #f)
                     (outcome #f)
                     (receipt #f)
                     (reconciliation #f)))]
                 [events
                  (append
                   prefix-events
                   (list
                    (consumed obligation)
                    (changed proposal proposal-next)
                    (created authorization)
                    (changed authorization authorization-used)
                    (created effect)))]
                 [effect-index (- (length events) 1)])
            (make-transition
             `(effect-prepared ,effect-id)
             events
             (list
              (make-obligation-spec
               effect-index
               'effect-dispatch
               `(effect
                 ,effect-id
                 ,digest
                 ,(effect-adapter-identity validated)))))))))

  (define (request-tool-approval state obligation proposal
                                 validated-proposal validated now)
    (let* ([policy (policy-for-proposal state proposal)]
           [proposal-id (entity-id proposal)]
           [approval-id (derived-id 'approval proposal-id)]
           [allowed
            (approval-default
             policy 'allowed-principals '("principal:local"))]
           [duration
            (approval-default policy 'expires-after-ms 300000)]
           [expires
            (and now (integer? now) (+ now duration))]
           [waiting
            (entity-change-state
             validated-proposal 'awaiting-approval
             'approval approval-id)]
           [approval
            (make-entity
             'approval approval-id 0 'waiting
             `((scope ,(entity-field proposal 'scope))
               (proposal ,proposal-id)
               (execution-digest
                ,(validated-execution-digest validated))
               (allowed-principals ,allowed)
               (expires-at ,expires)
               (decided-by #f)
               (decision #f)
               (reason #f)))])
      (make-transition
       `(approval-requested ,approval-id)
       (list
        (consumed obligation)
        (changed proposal validated-proposal)
        (changed validated-proposal waiting)
        (created approval))
       '())))

  (define (apply-validated-proposal state obligation proposal validated now)
    (let* ([validated-proposal
            (entity-change-state
             proposal
             'validated
             'args (validated-args validated)
             'execution-binding
             (validated-execution-binding validated))]
           [prefix (list (changed proposal validated-proposal))])
      (case (validated-decision validated)
        [(deny)
         (tool-rejection-transition
          state
          obligation
          validated-proposal
          '(policy-denied)
          'denied
          (validated-execution-binding validated)
          prefix)]
        [(auto)
         (authorize-proposal-transition
          state obligation validated-proposal validated #f prefix)]
        [(approval)
         (request-tool-approval
          state obligation proposal validated-proposal validated now)]
        [else
         (rejection
          'unknown-policy-decision
          (validated-decision validated))])))

  (define (validate-proposal-delivery state identity payload)
    (cond
     [(not (runtime? identity))
      (rejection 'runtime-identity-required)]
     [(not (and (list? payload)
                (memv (length payload) '(2 3))
                (eq? (car payload) 'deliver)))
      (rejection 'malformed-input)]
     [else
      (let* ([obligation-id-value (cadr payload)]
             [now (and (= (length payload) 3) (caddr payload))]
             [obligation
              (lookup-ready-obligation
               state obligation-id-value 'validate-proposal)])
        (if (not obligation)
            (rejection
             'duplicate-or-invalid-delivery obligation-id-value)
            (let* ([data (obligation-payload obligation)]
                   [proposal-id
                    (and (exact-list? data 'proposal 2) (cadr data))]
                   [proposal
                    (and proposal-id
                         (state-entity state 'proposal proposal-id))])
              (cond
               [(not proposal)
                (rejection 'unknown-proposal proposal-id)]
               [(not (eq? (entity-state proposal) 'raw))
                (rejection
                 'invalid-proposal-state
                 proposal-id
                 (entity-state proposal))]
               [else
                (let ([validated
                       (validate-tool-proposal
                        state
                        (state-session-id state)
                        (entity-field proposal 'scope)
                        proposal-id
                        (entity-field proposal 'tool)
                        (entity-field proposal 'schema)
                        (entity-field proposal 'args))])
                  (if (validated-proposal? validated)
                      (apply-validated-proposal
                       state obligation proposal validated now)
                      (tool-rejection-transition
                       state
                       obligation
                       proposal
                       validated
                       'invalid
                       #f
                       '())))]))))]))

  (define (approval-proposal-validation state approval)
    (let* ([proposal
            (state-entity
             state 'proposal
             (entity-field approval 'proposal))]
           [validated
            (and proposal
                 (validate-tool-proposal
                  state
                  (state-session-id state)
                  (entity-field proposal 'scope)
                  (entity-id proposal)
                  (entity-field proposal 'tool)
                  (entity-field proposal 'schema)
                  (entity-field proposal 'args)))])
      (and proposal
           (validated-proposal? validated)
           (string=?
            (entity-field approval 'execution-digest)
            (validated-execution-digest validated))
           (list proposal validated))))

  (define (grant-approval state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'grant 3))
            (rejection 'malformed-input)
            (let* ([approval-id (cadr payload)]
                   [execution-digest (caddr payload)]
                   [approval
                    (state-entity state 'approval approval-id)])
              (cond
               [(not approval) (rejection 'unknown-approval approval-id)]
               [(not (eq? (entity-state approval) 'waiting))
                (rejection 'approval-not-waiting approval-id)]
               [(not
                 (member
                  (cadr identity)
                  (entity-field approval 'allowed-principals)))
                (rejection 'principal-not-allowed (cadr identity))]
               [(not
                 (string=?
                  execution-digest
                  (entity-field approval 'execution-digest)))
                (rejection 'approval-binding-mismatch approval-id)]
               [(not (approval-proposal-validation state approval))
                (rejection 'approval-binding-stale approval-id)]
               [else
                ;; The principal's durable request is time-free and therefore
                ;; idempotent. A runtime continuation samples the trusted
                ;; clock before it can create an authorization.
                (make-transition
                 `(approval-grant-requested ,approval-id)
                 `((fact
                    approval-grant-requested
                    (,approval-id ,(cadr identity))))
                 (list
                  (make-obligation-spec
                   0
                   'apply-grant
                   `(approval-grant
                     ,approval-id
                     ,execution-digest
                     ,(cadr identity)))))])))))

  (define (apply-grant state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 3))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'apply-grant)]
                   [now (caddr payload)]
                   [data (and obligation
                              (obligation-payload obligation))]
                   [approval-id
                    (and
                     (exact-list? data 'approval-grant 4)
                     (cadr data))]
                   [execution-digest
                    (and approval-id (caddr data))]
                   [principal-id
                    (and approval-id (cadddr data))]
                   [approval
                    (and approval-id
                         (state-entity
                          state 'approval approval-id))])
              (cond
               [(not obligation)
                (rejection
                 'duplicate-or-invalid-delivery
                 (cadr payload))]
               [(not (and (integer? now) (>= now 0)))
                (rejection 'invalid-trusted-time now)]
               [(not approval)
                (make-transition
                 `(approval-grant-suppressed ,approval-id missing)
                 (list
                  (consumed obligation)
                  `(fact
                    approval-grant-suppressed
                    (,approval-id missing)))
                 '())]
               [(not (eq? (entity-state approval) 'waiting))
                (make-transition
                 `(approval-grant-suppressed
                   ,approval-id
                   ,(entity-state approval))
                 (list
                  (consumed obligation)
                  `(fact
                    approval-grant-suppressed
                    (,approval-id ,(entity-state approval))))
                 '())]
               [(or
                 (not
                  (member
                   principal-id
                   (entity-field
                    approval 'allowed-principals)))
                 (not
                  (string=?
                   execution-digest
                   (entity-field
                    approval 'execution-digest))))
                (let ([denied
                       (entity-change-state
                        approval 'denied
                        'decided-by principal-id
                        'decision 'denied
                        'reason 'grant-request-stale)])
                  (make-transition
                   `(approval-grant-stale ,approval-id)
                   (list
                    (consumed obligation)
                    (changed approval denied))
                   (list
                    (make-obligation-spec
                     1
                     'continue-after-approval
                     `(approval ,approval-id denied)))))]
               [(and
                 (entity-field approval 'expires-at)
                 (>= now
                     (entity-field approval 'expires-at)))
                (let ([expired
                       (entity-change-state
                        approval 'expired
                        'decided-by principal-id
                        'decision 'expired
                        'reason 'deadline)])
                  (make-transition
                   `(approval-expired ,approval-id)
                   (list
                    (consumed obligation)
                    (changed approval expired))
                   (list
                    (make-obligation-spec
                     1
                     'continue-after-approval
                     `(approval ,approval-id expired)))))]
               [else
                (let ([pair
                       (approval-proposal-validation
                        state approval)])
                  (if (not pair)
                      (let ([denied
                             (entity-change-state
                              approval 'denied
                              'decided-by principal-id
                              'decision 'denied
                              'reason 'approval-binding-stale)])
                        (make-transition
                         `(approval-grant-stale ,approval-id)
                         (list
                          (consumed obligation)
                          (changed approval denied))
                         (list
                          (make-obligation-spec
                           1
                           'continue-after-approval
                           `(approval ,approval-id denied)))))
                      (let* ([proposal (car pair)]
                             [validated (cadr pair)]
                             [proposal-id (entity-id proposal)]
                             [await
                              (tool-await-for
                               state proposal-id
                               (entity-field proposal 'work))]
                             [authorization-id
                              (derived-id
                               'authorization proposal-id)]
                             [effect-id
                              (derived-id 'effect proposal-id)])
                        (if (or
                             (not await)
                             (state-entity
                              state
                              'authorization
                              authorization-id)
                             (state-entity
                              state 'effect-attempt effect-id))
                            (let ([denied
                                   (entity-change-state
                                    approval 'denied
                                    'decided-by principal-id
                                    'decision 'denied
                                    'reason
                                    'authorization-collision)])
                              (make-transition
                               `(approval-grant-suppressed
                                 ,approval-id
                                 authorization-unavailable)
                               (list
                                (consumed obligation)
                                (changed approval denied))
                               (list
                                (make-obligation-spec
                                 1
                                 'continue-after-approval
                                 `(approval
                                   ,approval-id
                                   denied)))))
                            (let* ([granted
                                    (entity-change-state
                                     approval 'granted
                                     'decided-by principal-id
                                     'decision 'granted)]
                                   [authorized
                                    (entity-change-state
                                     proposal 'authorized
                                     'authorization authorization-id
                                     'effect effect-id)]
                                   [authorization
                                    (make-entity
                                     'authorization
                                     authorization-id 0 'available
                                     `((scope
                                        ,(entity-field
                                          proposal 'scope))
                                       (proposal ,proposal-id)
                                       (execution-digest
                                        ,execution-digest)
                                       (approval ,approval-id)
                                       (single-use #t)
                                       (consumed-by #f)
                                       (reason #f)))]
                                   [used
                                    (entity-change-state
                                     authorization 'consumed
                                     'consumed-by effect-id)]
                                   [effect
                                    (make-entity
                                     'effect-attempt
                                     effect-id 0 'prepared
                                     `((scope
                                        ,(entity-field
                                          proposal 'scope))
                                       (work
                                        ,(entity-field
                                          proposal 'work))
                                       (proposal ,proposal-id)
                                       (authorization
                                        ,authorization-id)
                                       (await ,(entity-id await))
                                       (execution-digest
                                        ,execution-digest)
                                       (adapter
                                        ,(effect-adapter-identity
                                          validated))
                                       (containment
                                        ,(validated-containment
                                          validated))
                                       (footprint
                                        ,(validated-footprint
                                          validated))
                                       (preconditions
                                        ,(validated-preconditions
                                          validated))
                                       (start-obligation #f)
                                       (outcome #f)
                                       (receipt #f)
                                       (reconciliation #f)))])
                              (make-transition
                               `(approval-granted
                                 ,approval-id
                                 ,effect-id)
                               (list
                                (consumed obligation)
                                (changed approval granted)
                                (changed proposal authorized)
                                (created authorization)
                                (changed authorization used)
                                (created effect))
                               (list
                                (make-obligation-spec
                                 5
                                 'effect-dispatch
                                 `(effect
                                   ,effect-id
                                   ,execution-digest
                                   ,(effect-adapter-identity
                                     validated))))))))))])))))

  (define (denial-transition state identity approval reason)
    (let* ([proposal
            (state-entity
             state 'proposal (entity-field approval 'proposal))]
           [denied-approval
            (entity-change-state
             approval 'denied
             'decided-by (cadr identity)
             'decision 'denied
             'reason reason)]
           [denied-proposal
            (entity-change-state
             proposal 'denied
             'rejection `(approval-denied ,reason))]
           [rejected
            (entity-change-state
             denied-proposal 'rejected
             'rejection `(approval-denied ,reason))]
           [work
            (state-entity
             state 'work-attempt
             (entity-field proposal 'work))]
           [await
            (tool-await-for
             state (entity-id proposal) (entity-id work))]
           [base
            (list
             (changed approval denied-approval)
             (changed proposal denied-proposal)
             (changed denied-proposal rejected))])
      (if (and await (eq? (entity-state work) 'running))
          (let* ([await-next
                  (entity-change-state
                   await 'consumed
                   'outcome
                   `(tool-rejected
                     ,(entity-id proposal)
                     (approval-denied ,reason))
                   'consumed-by
                   (entity-id approval))]
                 [work-next
                  (entity-set work
                              'waiting-await #f
                              'pending-tools '())]
                 [events
                  (append base
                          (list
                           (changed await await-next)
                           (changed work work-next)))])
            (make-transition
             `(approval-denied ,(entity-id approval))
             events
             (list
              (make-obligation-spec
               2
               'resume-provider
               `(await
                 ,(entity-id await)
                 ,(entity-field proposal 'provider)
                 ,(entity-id work)
                 ,(entity-field
                   (state-entity
                    state 'provider-attempt
                    (entity-field proposal 'provider))
                   'route)
                 (tool-rejected
                  ,(entity-id proposal)
                  (approval-denied ,reason)))))))
          (make-transition
           `(approval-denied-suppressed ,(entity-id approval))
           base
           '()))))

  (define (deny-approval state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'deny 3))
            (rejection 'malformed-input)
            (let* ([approval-id (cadr payload)]
                   [reason (caddr payload)]
                   [approval
                    (state-entity state 'approval approval-id)])
              (cond
               [(not approval) (rejection 'unknown-approval approval-id)]
               [(not (eq? (entity-state approval) 'waiting))
                (rejection 'approval-not-waiting approval-id)]
               [(not
                 (member
                  (cadr identity)
                  (entity-field approval 'allowed-principals)))
                (rejection 'principal-not-allowed (cadr identity))]
               [else
                (denial-transition state identity approval reason)])))))

  (define (expire-approval state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'expire-approval 3))
            (rejection 'malformed-input)
            (let* ([approval-id (cadr payload)]
                   [now (caddr payload)]
                   [approval
                    (state-entity state 'approval approval-id)])
              (cond
               [(not approval)
                (rejection 'unknown-approval approval-id)]
               [(not (eq? (entity-state approval) 'waiting))
                (rejection 'approval-not-waiting approval-id)]
               [(not (and (integer? now)
                          (entity-field approval 'expires-at)
                          (>= now
                              (entity-field approval 'expires-at))))
                (rejection
                 'approval-not-expired
                 approval-id
                 now
                 (entity-field approval 'expires-at))]
               [else
                (let ([expired
                       (entity-change-state
                        approval 'expired
                        'decided-by (cadr identity)
                        'decision 'expired
                        'reason 'deadline)])
                  (make-transition
                   `(approval-expired ,approval-id)
                   (list (changed approval expired))
                   (list
                    (make-obligation-spec
                     0
                     'continue-after-approval
                     `(approval ,approval-id expired)))))])))))

  (define (abort-effect-transition state obligation effect reason)
    (let* ([proposal
            (state-entity
             state 'proposal (entity-field effect 'proposal))]
           [await
            (state-entity state 'await (entity-field effect 'await))]
           [work
            (state-entity state 'work-attempt (entity-field effect 'work))]
           [aborted
            (entity-change-state
             effect 'aborted-before-start
             'outcome `(tool-rejected ,reason))]
           [rejected
            (and (eq? (entity-state proposal) 'authorized)
                 (entity-change-state
                  proposal 'rejected
                  'rejection reason))]
           [base
            (append
             (list (consumed obligation)
                   (changed effect aborted))
             (if rejected
                 (list (changed proposal rejected))
                 '()))])
      (if (and await work
               (eq? (entity-state await) 'waiting)
               (eq? (entity-state work) 'running))
          (let* ([await-next
                  (entity-change-state
                   await 'consumed
                   'outcome
                   `(tool-rejected
                     ,(entity-id proposal)
                     ,reason)
                   'consumed-by
                   (entity-id effect))]
                 [work-next
                  (entity-set work
                              'waiting-await #f
                              'pending-tools '())]
                 [events
                  (append
                   base
                   (list
                    (changed await await-next)
                    (changed work work-next)))])
            (make-transition
             `(effect-aborted ,(entity-id effect) ,reason)
             events
             (list
              (make-obligation-spec
               1
               'resume-provider
               `(await
                 ,(entity-id await)
                 ,(entity-field proposal 'provider)
                 ,(entity-id work)
                 ,(entity-field
                   (state-entity
                    state 'provider-attempt
                    (entity-field proposal 'provider))
                   'route)
                 (tool-rejected
                  ,(entity-id proposal)
                  ,reason))))))
          (make-transition
           `(effect-aborted-suppressed ,(entity-id effect) ,reason)
           base
           '()))))

  (define (start-effect state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'start-effect 7))
            (rejection 'malformed-input)
            (let* ([command (parse-start-effect-command payload)]
                   [obligation-id-value
                    (start-effect-command-obligation command)]
                   [effect-id (start-effect-command-effect command)]
                   [digest (start-effect-command-digest command)]
                   [adapter (start-effect-command-adapter command)]
                   [precondition-evidence
                    (start-effect-command-precondition-evidence command)]
                   [now (start-effect-command-now command)]
                   [obligation
                    (lookup-ready-obligation
                     state obligation-id-value 'effect-dispatch)]
                   [effect
                    (state-entity state 'effect-attempt effect-id)])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery
                           obligation-id-value)]
               [(not effect) (rejection 'unknown-effect effect-id)]
               [(not (eq? (entity-state effect) 'prepared))
                (rejection 'invalid-effect-state
                           effect-id
                           (entity-state effect))]
               [(not
                 (equal?
                  (obligation-payload obligation)
                  `(effect ,effect-id ,digest ,adapter)))
                (rejection 'dispatch-payload-mismatch
                           obligation-id-value)]
               [else
                (let* ([proposal
                        (state-entity
                         state 'proposal
                         (entity-field effect 'proposal))]
                       [current-digest
                        (and proposal
                             (recompute-execution-digest
                              state
                              (state-session-id state)
                              (entity-field proposal 'scope)
                              (entity-id proposal)
                              (entity-field proposal 'tool)
                              (entity-field proposal 'schema)
                              (entity-field proposal 'args)))]
                       [expected-preconditions
                        (entity-field effect 'preconditions)])
                  (cond
                   [(not
                     (scope-accepts-work?
                      state (entity-field effect 'scope)))
                    (abort-effect-transition
                     state obligation effect 'scope-cancelled)]
                   [(not (and current-digest
                              (string=? current-digest digest)
                              (string=?
                               digest
                               (entity-field effect 'execution-digest))))
                    (abort-effect-transition
                     state obligation effect 'binding-changed)]
                   [(not (equal? adapter
                                 (entity-field effect 'adapter)))
                    (abort-effect-transition
                     state obligation effect 'adapter-changed)]
                   [(not
                     (equal?
                      precondition-evidence
                      `(checked ,expected-preconditions)))
                    (abort-effect-transition
                     state obligation effect 'precondition-failed)]
                   [else
                    (let ([started
                           (entity-change-state
                            effect 'started
                            'start-obligation
                            obligation-id-value
                            'outcome
                            `(started-at ,now))])
                      (make-transition
                       `(effect-started ,effect-id)
                       (list
                        (consumed obligation)
                        (changed effect started))
                       '()))]))])))))

  ;; Index 7 is the world this effect left the workspace in, or #f; the shape
  ;; predicates live in (nom domain) beside the world-bearing schemas.
  (define (receipt-data? value)
    (and (list? value)
         (= (length value) 8)
         (eq? (car value) 'receipt)
         (artifact-ref? (cadr value))
         (or (not (caddr value))
             (artifact-ref? (caddr value)))
         (world-datum? (list-ref value 7))
         (canonical-datum? value)))

  ;; Open the next queued tool call from a multi-call provider turn. The
  ;; assistant node and the resolved result are already in `base` and `node`;
  ;; only a fresh proposal and await are added, so the work attempt still waits
  ;; on exactly one await and the effect dispatcher still runs one at a time.
  (define (drain-pending-tool state proposal work node await-event base pending)
    (let* ([response (car pending)]
           [rest (cdr pending)]
           [provider-id (entity-field proposal 'provider)]
           [provider (state-entity state 'provider-attempt provider-id)]
           [proposal-id (cadr response)]
           [tool (caddr response)]
           [schema (list-ref response 3)]
           [raw-artifact (list-ref response 4)]
           [args (list-ref response 5)]
           [await-id (derived-id 'await proposal-id)]
           [next-await
            (make-tool-await
             await-id
             (entity-field work 'scope)
             (entity-id work)
             proposal-id
             provider-id
             (entity-field provider 'route)
             raw-artifact)]
           [next-proposal
            (make-proposal
             proposal-id
             (entity-field work 'scope)
             (entity-id work)
             provider-id
             tool schema raw-artifact args)]
           [work-next
            (entity-set work
                        'waiting-await await-id
                        'pending-tools rest)]
           [events
            (append
             base
             (append-context-payloads
              state (cell-lineage work) node)
             (list
              await-event
              (created next-proposal)
              (created next-await)
              (changed work work-next)))])
      ;; Every queued proposal/await identity was checked atomically when the
      ;; provider batch was applied.  Discovering a collision only after a
      ;; preceding effect ran would make its conclusive terminal evidence
      ;; impossible to accept.
      (make-transition
       `(tool-proposed ,proposal-id)
       events
       (list
        (make-obligation-spec
         (- (length events) 3)
         'validate-proposal
         `(proposal ,proposal-id))))))

  (define (complete-effect state effect terminal-state outcome receipt-data
                           reconciled?)
    (let* ([proposal
            (state-entity
             state 'proposal (entity-field effect 'proposal))]
           [await
            (state-entity state 'await (entity-field effect 'await))]
           [work
            (state-entity state 'work-attempt (entity-field effect 'work))]
           [receipt-id (derived-id 'receipt (entity-id effect))]
           [receipt
            (make-entity
             'receipt receipt-id 0 'recorded
             `((effect ,(entity-id effect))
               (execution-digest
                ,(entity-field effect 'execution-digest))
               (outcome ,outcome)
               (output-artifact ,(caddr receipt-data))
               (before ,(list-ref receipt-data 3))
               (after ,(list-ref receipt-data 4))
               (usage ,(list-ref receipt-data 5))
               (reconciliation-class ,(list-ref receipt-data 6))
               (world ,(list-ref receipt-data 7))))]
           [effect-next
            (entity-change-state
             effect terminal-state
             'outcome outcome
             'receipt receipt-id
             'reconciliation
             (and reconciled? outcome))]
           [proposal-next
            (and (eq? (entity-state proposal) 'authorized)
                 (entity-change-state
                  proposal 'resolved
                  'outcome
                  `(tool-resolved ,(entity-id effect) ,outcome)))]
           [base
            (append
             (list (changed effect effect-next)
                   (created receipt))
             (if proposal-next
                 (list (changed proposal proposal-next))
                 '()))]
           ;; Provider-visible tool context is the canonical receipt envelope.
           ;; It binds output to exact preconditions and before/after evidence;
           ;; the prompt renderer expands its bounded linked output artifact.
           [context-artifact (cadr receipt-data)]
           [output-artifact (caddr receipt-data)])
      (if (and await work
               (eq? (entity-state await) 'waiting)
               (eq? (entity-state work) 'running))
          (let* ([node
                  (make-tool-node
                   state (cell-lineage work)
                   context-artifact output-artifact
                   (entity-id effect)
                   ;; `effect-next` carries the revision the certificate has
                   ;; to name; reading the pre-transition entity would pin a
                   ;; revision that never becomes terminal.
                   (and (null? (entity-field work 'pending-tools))
                        effect-next))]
                 [await-next
                  (entity-change-state
                   await 'consumed
                   'outcome
                   `(tool-resolved
                     ,(entity-id proposal)
                     ,(entity-id effect)
                     ,outcome
                     ,receipt-id)
                   'consumed-by
                   (entity-id effect))]
                 [pending (entity-field work 'pending-tools)]
                 [work-next
                  (entity-set work
                              'waiting-await #f
                              'pending-tools '())]
                 [events
                  (append
                   base
                   (append-context-payloads
                    state (cell-lineage work) node)
                   (list
                    (changed await await-next)
                    (changed work work-next)))])
            (if (pair? pending)
                ;; The turn proposed several calls. Its assistant node and this
                ;; result are already recorded; open the next proposal instead
                ;; of returning to the provider, so one prompt buys every call.
                (drain-pending-tool
                 state proposal work node
                 (changed await await-next) base pending)
                (make-transition
                 `(effect-resolved ,(entity-id effect) ,outcome)
                 events
                 (list
                  (make-obligation-spec
                   0
                   'resume-provider
                   `(await
                     ,(entity-id await)
                     ,(entity-field proposal 'provider)
                     ,(entity-id work)
                     ,(entity-field
                       (state-entity
                        state 'provider-attempt
                        (entity-field proposal 'provider))
                       'route)
                     (tool-resolved
                      ,(entity-id proposal)
                      ,(entity-id effect)
                      ,outcome
                      ,receipt-id)))))))
          (make-transition
           `(effect-evidence-recorded ,(entity-id effect) ,outcome)
           base
           '()))))

  (define (effect-terminal state identity payload)
    (if (not (effect-identity? identity))
        (rejection 'effect-identity-required)
        (if (not (exact-list? payload 'effect-terminal 3))
            (rejection 'malformed-input)
            (let* ([effect-id (cadr payload)]
                   [outcome (caddr payload)]
                   [effect
                    (state-entity state 'effect-attempt effect-id)])
              (cond
               [(not effect) (rejection 'unknown-effect effect-id)]
               [(not (equal? identity (entity-field effect 'adapter)))
                (rejection 'effect-adapter-mismatch effect-id)]
               [(not (eq? (entity-state effect) 'started))
                (if (memq (entity-state effect)
                          '(observed in-doubt reconciled
                                     aborted-before-start))
                    (make-transition
                     `(late-effect-evidence ,effect-id)
                     `((fact late-effect-outcome
                             (,effect-id ,outcome)))
                     '())
                    (rejection 'invalid-effect-state
                               effect-id
                               (entity-state effect)))]
               [(and (exact-list? outcome 'observed 3)
                     (memq (cadr outcome) '(succeeded failed))
                     (receipt-data? (caddr outcome)))
                (complete-effect
                 state effect 'observed
                 `(,(cadr outcome) ,(entity-id effect))
                 (caddr outcome)
                 #f)]
               [(exact-list? outcome 'indeterminate 2)
                (let ([in-doubt
                       (entity-change-state
                        effect 'in-doubt
                        'outcome outcome)])
                  (make-transition
                   `(effect-in-doubt ,effect-id)
                   (list (changed effect in-doubt))
                   '()))]
               [else (rejection 'invalid-effect-outcome outcome)])))))

  (define (reconcile-effect state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'reconcile-effect 4))
            (rejection 'malformed-input)
            (let* ([effect-id (cadr payload)]
                   [classification (caddr payload)]
                   [receipt-data (cadddr payload)]
                   [effect
                    (state-entity state 'effect-attempt effect-id)])
              (cond
               [(not effect) (rejection 'unknown-effect effect-id)]
               [(not (eq? (entity-state effect) 'in-doubt))
                (rejection 'effect-not-in-doubt effect-id)]
               [(not (memq classification '(succeeded failed)))
                (rejection 'invalid-reconciliation classification)]
               [(not (receipt-data? receipt-data))
                (rejection 'invalid-receipt receipt-data)]
               [else
                (complete-effect
                 state effect 'reconciled
                 `(,classification
                   (reconciled-by ,(cadr identity)))
                 receipt-data
                 #t)])))))

  (define (plan-resumed-provider state obligation await work route outcome)
    (let* ([target (entity-field await 'target)]
           [next-provider-id
            (and (exact-list? target 'resume-provider 5)
                 (list-ref target 4))])
      (if (not next-provider-id)
          (rejection 'invalid-resume-target target)
          (let* ([provider
                  (make-provider-plan
                   next-provider-id
                   (entity-field work 'scope)
                   'work-turn
                   (entity-id work)
                   route
                   (state-context-head
                    state (cell-lineage work)))]
                 [request
                  (state-entity
                   state
                   'work-request
                   (entity-field work 'request))])
            (make-transition
             `(provider-resume-planned ,next-provider-id)
             (list
              (consumed obligation)
              (created provider))
             (list
              (make-obligation-spec
               1
               'compile-provider-request
               `(provider
                 ,next-provider-id
                 ,(entity-field work 'scope)
                 ,(entity-id route)
                 ,(cell-lineage work)
                 ,(state-context-head state (cell-lineage work))
                 ,(entity-field request 'goal-artifact)
                 ((resume-outcome ,outcome))))))))))

  (define (resume-provider state identity payload)
    (cond
     [(not (runtime? identity))
      (rejection 'runtime-identity-required)]
     [(not (exact-list? payload 'deliver 2))
      (rejection 'malformed-input)]
     [else
      (let* ([obligation-id-value (cadr payload)]
             [obligation
              (lookup-ready-obligation
               state obligation-id-value 'resume-provider)])
        (if (not obligation)
            (rejection
             'duplicate-or-invalid-delivery obligation-id-value)
            (let ([data (obligation-payload obligation)])
              (if (not (exact-list? data 'await 6))
                  (rejection 'invalid-resume-payload data)
                  (let* ([await-id (list-ref data 1)]
                         [prior-id (list-ref data 2)]
                         [work-id (list-ref data 3)]
                         [route-id (list-ref data 4)]
                         [outcome (list-ref data 5)]
                         [await
                          (state-entity state 'await await-id)]
                         [work
                          (state-entity
                           state 'work-attempt work-id)]
                         [prior
                          (state-entity
                           state 'provider-attempt prior-id)]
                         [route (find-route-by-id state route-id)])
                    (cond
                     [(or (not await) (not prior) (not route))
                      (rejection 'invalid-resume-owner data)]
                     [(or
                       (not work)
                       (not (eq? (entity-state work) 'running))
                       (not
                        (scope-accepts-work?
                         state (entity-field work 'scope)))
                       (eq? (entity-state await) 'cancelled))
                      (make-transition
                       `(resume-suppressed ,await-id)
                       (list (consumed obligation))
                       '())]
                     [(not (eq? (entity-state await) 'consumed))
                      (rejection 'await-not-consumed await-id)]
                     [else
                      (plan-resumed-provider
                       state obligation await work route outcome)]))))))]))

  (define (continuation-action continuation branch)
    (case branch
      [(success) (entity-field continuation 'on-success)]
      [(failure) (entity-field continuation 'on-failure)]
      [(cancellation) (entity-field continuation 'on-cancel)]
      [else #f]))

  (define (terminal-work-state branch)
    (case branch
      [(success) 'completed]
      [(failure) 'failed]
      [(cancellation) 'cancelled]
      [else #f]))

  (define (finish-work state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation-id-value (cadr payload)]
                   [obligation
                    (lookup-ready-obligation
                     state obligation-id-value 'finish-work)])
              (if (not obligation)
                  (rejection 'duplicate-or-invalid-delivery
                             obligation-id-value)
                  (let ([data (obligation-payload obligation)])
                    (if (not (exact-list? data 'work 5))
                        (rejection 'invalid-finish-payload data)
                        (let* ([work-id (list-ref data 1)]
                               [branch (list-ref data 2)]
                               [artifacts (list-ref data 3)]
                               [reason (list-ref data 4)]
                               [work
                                (state-entity
                                 state 'work-attempt work-id)]
                               [continuation
                                (and work
                                     (state-entity
                                      state
                                      'workflow-cont
                                      (entity-field
                                       work 'continuation)))]
                               [source-provider
                                (and
                                 (exact-list?
                                  reason 'provider-result 3)
                                 (state-entity
                                  state
                                  'provider-attempt
                                  (cadr reason)))])
                          (cond
                           [(not (terminal-work-state branch))
                            (rejection 'invalid-work-branch branch)]
                           [(not (and (list? artifacts)
                                      (for-all artifact-ref? artifacts)))
                            (rejection 'invalid-work-artifacts artifacts)]
                           [(or (not work) (not continuation))
                            (rejection 'unknown-work work-id)]
                           [(or (not (eq? (entity-state work) 'running))
                                (not
                                 (eq? (entity-state continuation)
                                      'pending)))
                            (make-transition
                             `(finish-work-suppressed ,work-id)
                             (list (consumed obligation))
                             '())]
                           [(and
                             source-provider
                             (provider-steered?
                              state source-provider work))
                            (steering-replan-transition
                             state
                             obligation
                             source-provider
                             work
                             #f)]
                           [else
                            (let* ([work-next
                                    (entity-change-state
                                     work
                                     (terminal-work-state branch)
                                     'artifacts artifacts
                                     'waiting-await #f
                                     'pending-tools '()
                                     'terminal-reason reason)]
                                   [continuation-next
                                    (entity-change-state
                                     continuation
                                     'consumed
                                     'consumed-branch branch
                                     'consumed-by
                                     obligation-id-value)]
                                   [action
                                    (continuation-action
                                     continuation branch)]
                                   [base
                                    (list
                                     (consumed obligation)
                                     (changed work work-next)
                                     (changed
                                      continuation
                                      continuation-next))])
                              (case (and (pair? action) (car action))
                                [(verify)
                                 (let* ([request-id (cadr action)]
                                        [verification-id
                                         (caddr action)]
                                        [contract (cadddr action)]
                                        [request
                                         (state-entity
                                          state
                                          'work-request
                                          request-id)])
                                   (if (not
                                        (and request
                                             (eq? (entity-state request)
                                                  'open)))
                                       (make-transition
                                        `(work-finished-suppressed
                                          ,work-id)
                                        base
                                        '())
                                       (let* ([request-next
                                               (entity-change-state
                                                request 'verifying)]
                                              [verification
                                               (make-entity
                                                'verification
                                                verification-id
                                                0
                                                'pending
                                                `((request ,request-id)
                                                  (work ,work-id)
                                                  (contract ,contract)
                                                  (evidence #f)
                                                  (reason #f)))]
                                              [events
                                               (append
                                                base
                                                (list
                                                 (changed
                                                  request
                                                  request-next)
                                                 (created
                                                  verification)))])
                                         (make-transition
                                          `(work-completed
                                            ,work-id
                                            ,verification-id)
                                          events
                                          (list
                                           (make-obligation-spec
                                            (- (length events) 1)
                                            'run-verification
                                            `(verification
                                              ,verification-id)))))))]
                                [(close-request)
                                 (make-transition
                                  `(work-finished ,work-id ,branch)
                                  base
                                  (list
                                   (make-obligation-spec
                                    2
                                    'close-request
                                    action)))]
                                [(report-join)
                                 (let* ([join-id (cadr action)]
                                        [join
                                         (state-entity
                                          state 'join join-id)])
                                   (if (not
                                        (and join
                                             (eq? (entity-state join)
                                                  'waiting)))
                                       (make-transition
                                        `(join-report-suppressed
                                          ,join-id work-id)
                                        base
                                        '())
                                       (let* ([request
                                               (state-entity
                                                state
                                                'work-request
                                                (entity-field
                                                 work 'request))]
                                              [request-next
                                               (entity-change-state
                                                request
                                                (terminal-work-state
                                                 branch)
                                                'terminal-reason
                                                reason)]
                                              [join-next
                                               (entity-set
                                                join
                                                'outcomes
                                                (append
                                                 (entity-field
                                                  join 'outcomes)
                                                 `((child-outcome
                                                    ,work-id
                                                    ,branch
                                                    ,artifacts
                                                    ,reason))))]
                                              [events
                                               (append
                                                base
                                                (list
                                                 (changed
                                                  request
                                                  request-next)
                                                 (changed
                                                  join
                                                  join-next)))])
                                         (make-transition
                                          `(join-child-reported
                                            ,join-id
                                            ,work-id)
                                          events
                                          (list
                                           (make-obligation-spec
                                            (- (length events) 1)
                                            'evaluate-join
                                            `(join ,join-id)))))))]
                                [else
                                 (rejection
                                  'unknown-continuation-action
                                  action)]))])))))))))

  (define (close-request state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'close-request)]
                   [data (and obligation
                              (obligation-payload obligation))])
              (if (not obligation)
                  (rejection 'duplicate-or-invalid-delivery (cadr payload))
                  (if (not (exact-list? data 'close-request 3))
                      (rejection 'invalid-close-request data)
                      (let* ([request
                              (state-entity
                               state 'work-request (cadr data))]
                             [status (caddr data)])
                        (if (or (not request)
                                (memq (entity-state request)
                                      '(completed failed cancelled)))
                            (make-transition
                             `(close-request-suppressed ,(cadr data))
                             (list (consumed obligation))
                             '())
                            (let ([next
                                   (entity-change-state
                                    request
                                    status
                                    'terminal-reason status)])
                              (make-transition
                               `(request-closed ,(cadr data) ,status)
                               (list
                                (consumed obligation)
                                (changed request next))
                               '()))))))))))

  (define (start-verification state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'start-verification 4))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'run-verification)]
                   [verification-id (caddr payload)]
                   [adapter (cadddr payload)]
                   [verification
                    (state-entity
                     state 'verification verification-id)])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery (cadr payload))]
               [(not (equal? (obligation-payload obligation)
                             `(verification ,verification-id)))
                (rejection 'verification-payload-mismatch)]
               [(not (and verification
                          (eq? (entity-state verification) 'pending)))
                (rejection 'verification-not-pending verification-id)]
               [else
                (let ([running
                       (entity-change-state
                        verification 'running
                        'reason `(adapter ,adapter))])
                  (make-transition
                   `(verification-started ,verification-id)
                   (list
                    (consumed obligation)
                    (changed verification running))
                   '()))])))))

  (define (verification-terminal state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'verification-terminal 3))
            (rejection 'malformed-input)
            (let* ([verification-id (cadr payload)]
                   [result (caddr payload)]
                   [verification
                    (state-entity
                     state 'verification verification-id)])
              (cond
               [(not verification)
                (rejection 'unknown-verification verification-id)]
               [(not (and (list? result)
                          (= (length result) 3)
                          (memq (car result) '(passed failed))
                          (artifact-ref? (cadr result))
                          (canonical-datum? (caddr result))))
                (rejection 'invalid-verification-result result)]
               [(memq
                 (entity-state verification)
                 '(passed failed cancelled))
                ;; A verifier may finish after cancellation, or its queued
                ;; completion may be delivered after recovery. Preserve the
                ;; evidence without reopening a terminal request.
                (make-transition
                 `(verification-late-evidence
                   ,verification-id
                   ,(entity-state verification))
                 `((fact
                    late-verification-evidence
                    (,verification-id
                     ,(entity-state verification)
                     ,result)))
                 '())]
               [(not (eq? (entity-state verification) 'running))
                (rejection 'verification-not-running verification-id)]
               [else
                (let* ([request
                        (state-entity
                         state 'work-request
                         (entity-field verification 'request))]
                       ;; The verdict belongs to the cell that was verified,
                       ;; in the cell's own frame. This read said
                       ;; `(session-lineage state)': every forked or
                       ;; delegated cell's verification landed in the root
                       ;; frame, so the fork never recorded the outcome of
                       ;; its own work and the frame it forked FROM
                       ;; accumulated its verdicts -- the past collecting the
                       ;; futures, which is the opposite of what a fork is
                       ;; for. `verification` carries `work` for exactly this.
                       [lineage
                        (cell-lineage
                         (state-entity
                          state 'work-attempt
                          (entity-field verification 'work)))]
                       [passed? (eq? (car result) 'passed)]
                       [verification-next
                        (entity-change-state
                         verification
                         (if passed? 'passed 'failed)
                         'evidence (cadr result)
                         'reason (caddr result))]
                       [request-next
                        (entity-change-state
                         request
                         (if passed? 'completed 'failed)
                         'terminal-reason
                         (and (not passed?) (caddr result)))]
                       [node
                        (make-context-node
                         lineage
                         (state-context-head state lineage)
                         'verification
                         (cadr result)
                         `(verification ,verification-id)
                         'verified-runtime
                         '(tool)
                         `(,verification-id)
                         (artifact-ref-length (cadr result))
                         `((protocol-closed #t)
                           (closure-certificate
                            (request
                             ,(entity-id request-next)
                             ,(entity-field request-next 'scope)
                             ,(entity-state request-next)
                             ,(entity-revision request-next)
                             ,(domain-hash
                               'nom.request-terminal.v1
                               (entity-field
                                request-next
                                'terminal-reason))))
                           (verification ,verification-id)))]
                       [events
                        (append
                         (list
                          (changed verification verification-next)
                          (changed request request-next))
                         (append-context-payloads
                          state lineage node))])
                  (make-transition
                   `(verification-finished
                     ,verification-id
                     ,(car result))
                   events
                   '()))])))))

  (define (weighted-allocations total routes)
    (ensure 'weighted-allocations
            (and (integer? total)
                 (positive? total)
                 (list? routes)
                 (pair? routes)
                 (>=
                  total
                  (apply
                   + 0
                   (map route-funding-minimum routes))))
            "allocation cannot cover every continuation"
            total
            (map route-funding-minimum routes))
    (let* ([weights
            (map
             route-funding-minimum
             routes)]
           [weight-total (apply + weights)]
           [discretionary (- total weight-total)]
           [base
            (map
             (lambda (weight)
               (+ weight
                  (quotient
                   (* discretionary weight)
                   weight-total)))
             weights)]
           [remainder (- total (apply + base))])
      (let loop ([rest base] [index 0])
        (if (null? rest)
            '()
            (cons
             (+ (car rest) (if (< index remainder) 1 0))
             (loop (cdr rest) (+ index 1)))))))

  (define (start-children state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'start-children)]
                   [data (and obligation
                              (obligation-payload obligation))]
                   [join-id
                    (and (exact-list? data 'join 2) (cadr data))]
                   [join
                    (and join-id (state-entity state 'join join-id))])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery (cadr payload))]
               [(not (and join
                          (eq? (entity-state join) 'waiting)))
                (rejection 'join-not-waiting join-id)]
               [else
                (guard
                    [condition
                     (else
                      (rejection
                       'invalid-child-route
                       (condition-message condition)))]
                  (let* ([parent
                          (state-entity
                           state 'work-attempt
                           (entity-field join 'parent-attempt))]
                         [parent-request
                          (state-entity
                           state 'work-request
                           (entity-field parent 'request))]
                         [children (entity-field join 'children)]
                         [child-keys
                          (apply
                           append
                           (map
                            (lambda (child)
                              (list
                               (cons
                                'work-request
                                (list-ref child 2))
                               (cons
                                'work-attempt
                                (list-ref child 3))
                               (cons
                                'workflow-cont
                                (list-ref child 4))
                               (cons
                                'provider-attempt
                                (list-ref child 5))))
                            children))]
                         [collision
                          (first-entity-collision
                           state child-keys)]
                         [child-routes
                          (map
                           (lambda (child)
                             (find-route-version
                              state
                              (cadr child)
                              (entity-field
                               (state-entity
                                state
                                'route
                                (entity-field parent 'route))
                               'version)))
                           children)]
                         [synthesis-route
                          (find-route-by-id
                           state
                           (entity-field parent 'route))]
                         [parent-exposure
                          (reservation-total
                           state 'attempt (entity-id parent))]
                         [remaining-allocation
                          (-
                           (entity-field parent 'allocation)
                           parent-exposure)]
                         [allocations
                          (weighted-allocations
                           remaining-allocation
                           (append
                            child-routes
                            (list synthesis-route)))]
                         [child-allocations
                          (list-head allocations (length children))]
                         [synthesis-allocation
                          (list-ref allocations (length children))]
                         [parent-next
                          (entity-set
                           parent
                           'allocation
                           (+ parent-exposure
                              synthesis-allocation))])
                    (if collision
                        (let ([join-next
                               (entity-change-state
                                join 'cancelled
                                'outcomes
                                `((start-failed ,collision)))])
                          (make-transition
                           `(children-start-failed
                             ,join-id
                             ,collision)
                           (list
                            (consumed obligation)
                            (changed join join-next))
                           (list
                            (make-obligation-spec
                             1
                             'finish-work
                             `(work
                               ,(entity-id parent)
                               failure
                               ()
                               (child-id-collision
                                ,collision))))))
                        (let* ([initial-events
                                (append
                                 (list (consumed obligation))
                                 (if (material-change?
                                      parent parent-next)
                                     (list
                                      (changed parent parent-next))
                                     '()))])
                          (let loop ([rest children]
                                     [routes child-routes]
                                     [shares child-allocations]
                                     [event-count (length initial-events)]
                                     [events-reversed (reverse initial-events)]
                                     [specs-reversed '()])
                            (if (null? rest)
                                (make-transition
                                 `(children-started ,join-id)
                                 (reverse events-reversed)
                                 (reverse specs-reversed))
                                (match-tagged-list
                                 (car rest)
                                 [(child kind request-id work-id continuation-id
                                         provider-id)
                                  (let* (
                                         [route (car routes)]
                                         [allocation (car shares)]
                                         [request
                                          (make-request
                                           request-id
                                           (entity-field join 'scope)
                                           join-id
                                           (entity-field
                                            parent-request 'goal-artifact)
                                           '(child-result)
                                           allocation
                                           `(,work-id))]
                                         [continuation
                                          (make-continuation
                                           continuation-id work-id
                                           `(report-join ,join-id ,work-id)
                                           `(report-join ,join-id ,work-id)
                                           `(report-join ,join-id ,work-id))]
                                         ;; The child's own frame. Derived from the
                                         ;; join and the kind, so it is stable under
                                         ;; replay like every other id here.
                                         [child-lineage
                                          (derived-id 'lineage join-id kind)]
                                         [work
                                          (make-work
                                           work-id request-id
                                           (entity-field join 'scope)
                                           continuation-id kind
                                           (entity-id route)
                                           allocation
                                           child-lineage
                                           ;; A child gets its caller's WORLD and
                                           ;; its own FRAME, which is the split
                                           ;; that makes delegation a call: it
                                           ;; works on the caller's tree -- that
                                           ;; is the work -- and keeps its own
                                           ;; history, so its reasoning does not
                                           ;; land in the caller's context.
                                           ;; Inheriting the frame would weld the
                                           ;; two histories together; NOT
                                           ;; inheriting the world would send a
                                           ;; child to edit a different tree than
                                           ;; the one it was asked about.
                                           (cell-environment parent)
                                           (cell-world parent))]
                                         ;; A fresh frame has no head, so the child
                                         ;; opens on an empty context and receives
                                         ;; the delegation prompt as its argument.
                                         ;; That is what a call passes: the
                                         ;; arguments, not the caller's stack.
                                         [provider
                                          (make-provider-plan
                                           provider-id
                                           (entity-field join 'scope)
                                           'work-turn work-id route
                                           #f)]
                                         [child-events
                                          (list
                                           (created request)
                                           (created continuation)
                                           (created work)
                                           (created provider))]
                                         [provider-index
                                          (+ event-count 3)]
                                         [spec
                                          (make-obligation-spec
                                           provider-index
                                           'compile-provider-request
                                           `(provider
                                             ,provider-id
                                             ,(entity-field join 'scope)
                                             ,(entity-id route)
                                             ,child-lineage
                                             #f
                                             ,(entity-field
                                               join
                                               'stimulus-artifact)
                                             ((cell-kind ,kind))))])
                                    (loop
                                     (cdr rest)
                                     (cdr routes)
                                     (cdr shares)
                                     (+ event-count 4)
                                     (append
                                      (reverse child-events)
                                      events-reversed)
                                     (cons spec specs-reversed)))]
                                 [else
                                  (error
                                   'start-children
                                   "invalid child specification"
                                   (car rest))])))))))])))))

  (define (evaluate-join state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'evaluate-join)]
                   [data (and obligation
                              (obligation-payload obligation))]
                   [join-id
                    (and (exact-list? data 'join 2) (cadr data))]
                   [join
                    (and join-id (state-entity state 'join join-id))])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery (cadr payload))]
               [(not join) (rejection 'unknown-join join-id)]
               [(not (eq? (entity-state join) 'waiting))
                (make-transition
                 `(join-evaluation-suppressed ,join-id)
                 (list (consumed obligation))
                 '())]
               [else
                (let* ([children (entity-field join 'children)]
                       [outcomes (entity-field join 'outcomes)])
                  (if (< (length outcomes) (length children))
                      (make-transition
                       `(join-still-waiting
                         ,join-id
                         ,(length outcomes)
                         ,(length children))
                       (list (consumed obligation))
                       '())
                      (let* ([parent
                              (state-entity
                               state 'work-attempt
                               (entity-field join 'parent-attempt))]
                             [success?
                              (for-all
                               (lambda (outcome)
                                 (eq? (list-ref outcome 2) 'success))
                               outcomes)]
                             [released
                              (entity-change-state
                               join 'released
                               'released-by
                               (cadr payload))]
                             [base
                              (list
                               (consumed obligation)
                               (changed join released))])
                        (if (not (and parent
                                      (eq? (entity-state parent)
                                           'running)))
                            (make-transition
                             `(join-released-suppressed ,join-id)
                             base
                             '())
                            (if (not success?)
                                (make-transition
                                 `(join-released-failure ,join-id)
                                 base
                                 (list
                                  (make-obligation-spec
                                   1
                                   'finish-work
                                   `(work
                                     ,(entity-id parent)
                                     failure
                                     ()
                                     child-failure))))
                                (let* ([action
                                        (entity-field join 'on-release)]
                                       [provider-id (cadr action)]
                                       [route
                                        (find-route-by-id
                                         state
                                         (entity-field parent 'route))]
                                       ;; The call's return value, written
                                       ;; into the caller's frame.
                                       ;;
                                       ;; It reached the caller only as
                                       ;; `((join-outcomes ...))` on the
                                       ;; synthesis turn's compile
                                       ;; obligation -- a transient payload.
                                       ;; So the synthesis saw the results
                                       ;; exactly once: a correction turn
                                       ;; compiled with `rejected-response`
                                       ;; instead, a following tool turn
                                       ;; with `resume-outcome`, and the log
                                       ;; recorded nothing about what came
                                       ;; back at all. For a record whose
                                       ;; claim is that it is replayable and
                                       ;; inspectable, the return value of
                                       ;; every call living only in a
                                       ;; message is the wrong trade. It is
                                       ;; one node per returning child.
                                       [return-nodes
                                        (join-return-nodes
                                         state parent join)]
                                       [provider
                                        (make-provider-plan
                                         provider-id
                                         (entity-field parent 'scope)
                                         'work-turn
                                         (entity-id parent)
                                         route
                                         (state-context-head
                                          state
                                          (cell-lineage parent)))]
                                       [collision
                                        (first-entity-collision
                                         state
                                         (list
                                          (cons
                                           'provider-attempt
                                           provider-id)))]
                                       [events
                                        (append
                                         base
                                         (append-context-chain
                                          state
                                          (cell-lineage parent)
                                          return-nodes)
                                         (list (created provider)))])
                                  (if collision
                                      (make-transition
                                       `(join-synthesis-failed
                                         ,join-id
                                         ,collision)
                                       base
                                       (list
                                        (make-obligation-spec
                                         1
                                         'finish-work
                                         `(work
                                           ,(entity-id parent)
                                           failure
                                           ()
                                           (synthesis-id-collision
                                            ,collision)))))
                                      (make-transition
                                       `(join-released ,join-id)
                                       events
                                       (list
                                        (make-obligation-spec
                                         (- (length events) 1)
                                         'compile-provider-request
                                         `(provider
                                           ,provider-id
                                           ,(entity-field
                                             parent 'scope)
                                           ,(entity-id route)
                                           ,(cell-lineage parent)
                                           ,(state-context-head
                                             state
                                             (cell-lineage parent))
                                           #f
                                           ((join-outcomes
                                             ,outcomes)))))))))))))])))))

  (define (create-fold-request-transition state fold-id scope-id source
                                          provider-id route-id route retry)
    (let* ([fold
            (make-entity
             'fold-request fold-id 0 'requested
             `((scope ,scope-id)
               (lineage ,(fold-source-lineage source))
               (anchor ,(fold-source-anchor source))
               (nodes ,(fold-source-nodes source))
               (source-head ,(fold-source-head source))
               (source-key
                ,(domain-hash
                  'nom.fold-source-key.v1
                  (fold-source-lineage source)
                  (fold-source-anchor source)
                  (fold-source-nodes source)
                  (fold-source-head source)))
               (source-digest ,(fold-source-digest source))
               (frontier ,(fold-source-frontier source))
               (covered-pin-digest
                ,(fold-source-covered-pin-digest source))
               (pin-policy ,pin-policy-version)
               (limits ,(fold-source-limits source))
               (provider ,provider-id)
               (candidate #f)
               (summary-node #f)
               (route ,route-id)
               (configuration-generation
                ,(fold-retry-spec-configuration-generation retry))
               (attempt ,(fold-retry-spec-attempt retry))
               (retry-class pending)
               (retry-after-ms #f)
               (manual-generation
                ,(fold-retry-spec-manual-generation retry))
               (reason #f)))]
           [provider
            (make-provider-plan
             provider-id scope-id 'fold-generation fold-id route
             (state-context-head
              state (fold-source-lineage source)))])
      (make-transition
       `(fold-requested ,fold-id)
       (list (created fold) (created provider))
       (list
        (make-obligation-spec
         1
         'compile-provider-request
         `(provider
           ,provider-id
           ,scope-id
           ,route-id
           ,(fold-source-lineage source)
           ,(fold-source-anchor source)
           #f
           ((fold-source ,source))))))))

  (define (request-fold state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (match-tagged-list
         payload
         [(request-fold fold-id scope-id source provider-id route-id
                        retry-datum)
          (let* ([retry (decode-fold-retry retry-datum)]
                 [route (find-route-by-id state route-id)])
            (cond
             [(not (fold-source? source))
              (rejection 'invalid-fold-source source)]
             [(not retry)
              (rejection 'invalid-fold-retry retry-datum)]
             [(not route) (rejection 'unknown-route route-id)]
             [(not (scope-accepts-work? state scope-id))
              (rejection 'scope-cancelled scope-id)]
             [(state-entity state 'fold-request fold-id)
              (rejection 'duplicate-fold fold-id)]
             [else
              (let ([validation (validate-fold-source state source)])
                (if (not (eq? (car validation) 'valid))
                    (rejection 'fold-source-stale validation)
                    (create-fold-request-transition
                     state fold-id scope-id source provider-id route-id
                     route retry)))]))]
         [else (rejection 'malformed-input)])))

  (define (retry-fold state identity payload)
    (cond
     [(not (principal? identity))
      (rejection 'principal-required)]
     [else
      (match-tagged-list
       payload
       [(retry-fold fold-id)
        (let ([fold
               (state-entity state 'fold-request fold-id)])
          (cond
           [(not fold) (rejection 'unknown-fold fold-id)]
           [(not
             (and
              (memq (entity-state fold) '(failed rejected))
              (memq
               (entity-field fold 'retry-class)
               '(deterministic exhausted))))
            (rejection
             'fold-not-manually-retryable
             (entity-id fold)
             (entity-state fold)
             (entity-field fold 'retry-class))]
           [else
            (let ([next
                   (entity-set
                    fold
                    'retry-class 'manual-requested
                    'retry-after-ms #f
                    'manual-generation
                    (+ 1
                       (entity-field
                        fold 'manual-generation)))])
              (make-transition
               `(fold-manual-retry-requested
                 ,(entity-id fold)
                 ,(entity-field next 'manual-generation))
               (list (changed fold next))
               '()))]))]
       [else (rejection 'malformed-input)])]))

  (define (close-fold-candidate obligation fold terminal reason)
    (let* ([retry-class
            (case terminal
              [(superseded) 'superseded]
              [(rejected) 'deterministic]
              [else 'exhausted])]
           [next
            (entity-change-state
             fold
             terminal
             'reason reason
             'retry-class retry-class
             'retry-after-ms #f)])
      (make-transition
       `(fold-closed ,(entity-id fold) ,terminal ,reason)
       (list
        (consumed obligation)
        (changed fold next))
       '())))

  (define (apply-fold-activation state obligation fold artifact tokens)
    (guard
        [condition
         (else
          (close-fold-candidate
           obligation
           fold
           'rejected
           `(candidate-invalid ,(condition-message condition))))]
      (let ([activation
             (activate-fold
              state
              (fold-request-source fold)
              artifact
              (entity-field fold 'provider)
              tokens)])
        (if (eq? (car activation) 'activated)
            (let* ([activated
                    (entity-change-state
                     fold 'activated
                     'summary-node (cadr activation)
                     'retry-class 'succeeded
                     'retry-after-ms #f)]
                   [events
                    (append
                     (list
                      (consumed obligation)
                      (changed fold activated))
                     (list-ref activation 3))])
              (make-transition
               `(fold-activated ,(entity-id fold) ,(cadr activation))
               events
               '()))
            (let* ([reason (cadr activation)]
                   [terminal
                    ;; `head-not-protocol-closed' is a condition of the moment,
                    ;; not of the source: appending puts the summary after
                    ;; whatever is current, and mid-exchange there is nowhere
                    ;; to put it. The head closes on its own when the turn
                    ;; ends, so the attempt is superseded and the next one
                    ;; lands. Calling it `rejected' would class the retry
                    ;; `deterministic' and the fold would never be tried
                    ;; again, leaving the lineage over its allowance forever.
                    (if (memq reason
                              '(source-stale
                                covered-pins-stale
                                head-not-protocol-closed))
                        'superseded
                        'rejected)])
              (close-fold-candidate
               obligation fold terminal reason))))))

  (define (validate-fold-candidate state identity payload)
    (cond
     [(not (runtime? identity))
      (rejection 'runtime-identity-required)]
     [(not (exact-list? payload 'deliver 2))
      (rejection 'malformed-input)]
     [else
      (let* ([obligation
              (lookup-ready-obligation
               state (cadr payload) 'validate-fold-candidate)]
             [data
              (and obligation (obligation-payload obligation))]
             [fold-id
              (and (exact-list? data 'fold 2) (cadr data))]
             [fold
              (and fold-id
                   (state-entity state 'fold-request fold-id))])
        (cond
         [(not obligation)
          (rejection
           'duplicate-or-invalid-delivery (cadr payload))]
         [(not (and fold (eq? (entity-state fold) 'candidate)))
          (rejection 'fold-not-candidate fold-id)]
         [else
          (let* ([candidate (entity-field fold 'candidate)]
                 [artifact
                  (and (exact-list? candidate 'fold-candidate 3)
                       (cadr candidate))]
                 [tokens (and artifact (caddr candidate))])
            (if (not (and (artifact-ref? artifact)
                          (integer? tokens)
                          (positive? tokens)))
                (close-fold-candidate
                 obligation fold 'rejected 'malformed-candidate)
                (apply-fold-activation
                 state obligation fold artifact tokens)))]))]))

  (define (open-user-wait state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'open-user-wait 7))
            (rejection 'malformed-input)
            (let* ([scope-id (list-ref payload 1)]
                   [await-id (list-ref payload 2)]
                   [question-id (list-ref payload 3)]
                   [artifact (list-ref payload 4)]
                   [on-response (list-ref payload 5)]
                   [on-cancel (list-ref payload 6)])
              (guard
                  [condition
                   (else
                    (rejection
                     'invalid-user-wait
                     (condition-message condition)))]
                (require-id 'open-user-wait scope-id)
                (require-id 'open-user-wait await-id)
                (require-id 'open-user-wait question-id)
                (require-artifact 'open-user-wait artifact)
                (ensure 'open-user-wait
                        (<=
                         (artifact-ref-length artifact)
                         (state-segment-limit state))
                        "question exceeds session segment bound")
                (ensure 'open-user-wait
                        (scope-accepts-work? state scope-id)
                        "scope is not active")
                (let* ([lineage (session-lineage state)]
                       [node
                        (make-context-node
                         lineage
                         (state-context-head state lineage)
                         'assistant-message
                         artifact
                         identity
                         'verified-runtime
                         '(assistant)
                         '()
                         (artifact-ref-length artifact)
                         `((protocol-closed #f)
                           (question ,question-id)))]
                       [message-id
                        (derived-id 'message question-id)]
                       [message
                        (make-message
                         message-id
                         scope-id
                         'assistant
                         'relationship
                         artifact
                         (entity-id node)
                         #f)]
                       [await
                        (make-workflow-await
                         await-id scope-id
                         `(user-response ,question-id)
                         `(continue-after-user
                           ,on-response
                           ,on-cancel)
                         question-id)]
                       [question
                        (make-entity
                         'question question-id 0 'open
                         `((scope ,scope-id)
                           (await ,await-id)
                           (event ,question-id)
                           (artifact ,artifact)
                           (response-event #f)
                           (response-artifact #f)
                           (reason #f)))]
                       [collision
                        (first-entity-collision
                         state
                         (list
                          (cons 'await await-id)
                          (cons 'question question-id)
                          (cons 'message message-id)
                          (cons
                           'context-node
                           (entity-id node))))])
                  (if collision
                      (rejection
                       'duplicate-domain-identifier
                       collision)
                      (make-transition
                       `(user-wait-opened ,await-id)
                       (append
                        (append-context-payloads
                         state lineage node)
                        (list
                         (created message)
                         (created await)
                         (created question)))
                       '()))))))))

  ;; The cell an await will resume, read out of its target. Both halves of the
  ;; answer path need it: `respond-user-wait` to put the answer in the frame
  ;; the cell will actually compile, and `continue-after-user` -- which takes
  ;; the same work id out of the same target one step later -- to plan the
  ;; resumed turn against that frame's head. Reading them out of two different
  ;; frames is how the answer went missing.
  (define (await-resumed-cell state await)
    (let ([target (entity-field await 'target)])
      (and (exact-list? target 'continue-after-user 3)
           (let ([on-response (cadr target)])
             (and (pair? on-response)
                  (eq? (car on-response) 'resume-work)
                  (state-entity
                   state 'work-attempt (cadr on-response)))))))

  (define (respond-user-wait state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'respond 5))
            (rejection 'malformed-input)
            (let* ([await-id (list-ref payload 1)]
                   [question-id (list-ref payload 2)]
                   [message-id (list-ref payload 3)]
                   [artifact (list-ref payload 4)]
                   [await (state-entity state 'await await-id)]
                   [question
                    (state-entity state 'question question-id)])
              (cond
               [(not (and await question))
                (rejection 'unknown-user-wait await-id question-id)]
               [(not (and
                      (eq? (entity-state await) 'waiting)
                      (eq? (entity-state question) 'open)))
                (rejection 'user-wait-closed await-id)]
               [(not (equal? (entity-field await 'awaited)
                             `(user-response ,question-id)))
                (rejection 'question-mismatch await-id question-id)]
               [(not (and
                      (artifact-ref? artifact)
                      (<=
                       (artifact-ref-length artifact)
                       (let ([provider
                              (state-entity
                               state
                               'provider-attempt
                               (entity-field question 'event))])
                         (if provider
                             (provider-route-segment-limit
                              state provider)
                             (state-segment-limit state))))))
                (rejection 'invalid-response-artifact)]
               [else
                ;; The answer goes in the frame of the cell that asked. This
                ;; read said `(session-lineage state)` while the QUESTION
                ;; node went to `(cell-lineage work)`, and
                ;; `continue-after-user` plans the resumed turn against the
                ;; cell's head -- so a cell in any non-root frame asked a
                ;; question, the answer landed somewhere else, and the cell
                ;; resumed without it. In the root frame the two lineages are
                ;; the same string, which is the only reason this ever
                ;; worked. A session-level question has no cell to resume and
                ;; keeps the session's frame.
                (let* ([cell (await-resumed-cell state await)]
                       [lineage
                        (if cell
                            (cell-lineage cell)
                            (session-lineage state))]
                       [node
                        (make-user-node
                         lineage
                         (state-context-head state lineage)
                         artifact
                         identity
                         `((protocol-closed #f)
                           (response ,question-id)))]
                       [message
                        (make-message
                         message-id
                         (entity-field await 'scope)
                         'user
                         'relationship
                         artifact
                         (entity-id node)
                         question-id)]
                       [await-next
                        (entity-change-state
                         await 'consumed
                         'outcome
                         `(user-responded
                           ,question-id
                           ,message-id
                           ,artifact)
                         'consumed-by message-id)]
                       [question-next
                        (entity-change-state
                         question 'answered
                         'response-event message-id
                         'response-artifact artifact)]
                       [events
                        (append
                         (append-context-payloads state lineage node)
                         (list
                          (created message)
                          (changed await await-next)
                          (changed question question-next)))])
                  (make-transition
                   `(user-responded ,await-id ,message-id)
                   events
                   (list
                    (make-obligation-spec
                     (- (length events) 2)
                     'continue-after-user
                     `(await
                       ,await-id
                       ,(entity-field await 'target)
                       ,artifact)))))])))))

  (define (continue-after-user state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'continue-after-user)]
                   [data (and obligation
                              (obligation-payload obligation))])
              (if (not obligation)
                  (rejection 'duplicate-or-invalid-delivery (cadr payload))
                  (if (not (exact-list? data 'await 4))
                      (rejection 'invalid-user-continuation data)
                      (let* ([target (list-ref data 2)]
                             [response-artifact (list-ref data 3)]
                             [on-response
                              (and (exact-list?
                                    target 'continue-after-user 3)
                                   (cadr target))])
                        (case (and (pair? on-response)
                                   (car on-response))
                          [(record-response)
                           (make-transition
                            `(user-continuation-finished ,(cadr data))
                            (list
                             (consumed obligation)
                             `(fact workflow-response
                                    (,(cadr data) ,response-artifact)))
                            '())]
                          [(resume-work)
                           (let* ([work-id (cadr on-response)]
                                  [prior-id (caddr on-response)]
                                  [route-id (list-ref on-response 3)]
                                  [provider-id (list-ref on-response 4)]
                                  [work
                                   (state-entity
                                    state 'work-attempt work-id)]
                                  [route
                                   (find-route-by-id state route-id)]
                                  [request
                                   (and work
                                        (state-entity
                                         state 'work-request
                                         (entity-field work 'request)))])
                             (if (not
                                  (and work route request
                                       (eq? (entity-state work)
                                            'running)
                                       (scope-accepts-work?
                                        state
                                        (entity-field work 'scope))))
                                 (make-transition
                                  `(user-continuation-suppressed
                                    ,(cadr data))
                                  (list (consumed obligation))
                                  '())
                                 (let ([provider
                                        (make-provider-plan
                                         provider-id
                                         (entity-field work 'scope)
                                         'work-turn work-id route
                                         (state-context-head
                                          state
                                          (cell-lineage work)))])
                                   (make-transition
                                    `(user-continuation-resumed
                                      ,(cadr data)
                                      ,provider-id)
                                    (list
                                     (consumed obligation)
                                     (created provider))
                                    (list
                                     (make-obligation-spec
                                      1
                                      'compile-provider-request
                                      `(provider
                                        ,provider-id
                                        ,(entity-field work 'scope)
                                        ,route-id
                                        ,(cell-lineage work)
                                        ,(state-context-head
                                          state
                                          (cell-lineage work))
                                        ,(entity-field
                                          request 'goal-artifact)
                                        ((user-response
                                          ,response-artifact)
                                         (prior-provider
                                          ,prior-id)))))))))]
                          [else
                           (rejection
                            'unknown-user-response-action
                            on-response)]))))))))

  (define (pin-context state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'pin 5))
            (rejection 'malformed-input)
            (let ([pin-id (cadr payload)]
                  [scope (caddr payload)]
                  [target (list-ref payload 3)]
                  [artifact (list-ref payload 4)])
              (guard
                  [condition
                   (else
                    (rejection 'invalid-pin (condition-message condition)))]
                (require-id 'pin pin-id)
                (require-id 'pin scope)
                (require-artifact 'pin artifact)
                (ensure 'pin
                        (scope-accepts-work? state scope)
                        "pin scope is not active"
                        scope)
                (ensure 'pin
                        (not (state-entity state 'pin pin-id))
                        "duplicate pin identifier"
                        pin-id)
                (ensure 'pin
                        (or (and (exact-list? target 'node 2)
                                 (valid-id? (cadr target))
                                 (state-entity
                                  state 'context-node (cadr target)))
                            (equal? target '(global)))
                        "invalid pin target")
                (let ([pin
                       (make-entity
                        'pin pin-id 0 'active
                        `((scope ,scope)
                          (target ,target)
                          (value-artifact ,artifact)
                          (policy-revision ,pin-policy-version)
                          (superseded-by #f)))])
                  (make-transition
                   `(pinned ,pin-id)
                   (list (created pin))
                   '())))))))

  ;; ASSUME records a premise a cell may reason from. Principal-only: other
  ;; cells will build on it, so it is an authority act, not a model's private
  ;; belief. The proposition is an artifact -- opaque canonical data, the way
  ;; a pin's value is -- and the assumption is durable and defeasible, which
  ;; is what no other kind is. research/ASSUMPTION-AUTHORITY.md.
  (define (assume state identity payload)
    (cond
     [(not (principal? identity)) (rejection 'principal-required)]
     [else
      (match-tagged-list
       payload
       [(assume assumption-id scope proposition)
        (guard
            [condition
             (else
              (rejection 'invalid-assumption
                         (condition-message condition)))]
          (require-id 'assume assumption-id)
          (require-id 'assume scope)
          (require-artifact 'assume proposition)
          (cond
           [(state-entity state 'assumption assumption-id)
            (rejection 'duplicate-assumption assumption-id)]
           [(not (scope-accepts-work? state scope))
            (rejection 'invalid-assumption
                       "assumption scope is not active"
                       scope)]
           [else
            (let* ([author
                    (match-tagged-list
                     identity
                     [(principal id) id]
                     [else #f])]
                   [assumption
                    (make-entity
                     'assumption assumption-id 0 'held
                     `((scope ,scope)
                       (proposition ,proposition)
                       (author ,author)
                       (reason #f)))])
              (make-transition
               `(assumed ,assumption-id)
               (list (created assumption))
               '()))]))]
       [else (rejection 'malformed-input)])]))

  ;; RETRACT withdraws a premise. It is a transition, not a deletion: the
  ;; entity stays in the log with the reason the principal recorded, and the
  ;; cascade (research/ASSUMPTION-AUTHORITY.md section 4) is what reaches
  ;; what was built on it.
  (define (retract state identity payload)
    (cond
     [(not (principal? identity)) (rejection 'principal-required)]
     [else
      (match-tagged-list
       payload
       [(retract assumption-id reason)
        (guard
            [condition
             (else
              (rejection 'invalid-retraction
                         (condition-message condition)))]
          (require-id 'retract assumption-id)
          (require-artifact 'retract reason)
          (let ([assumption
                 (state-entity state 'assumption assumption-id)])
            (cond
             [(not assumption)
              (rejection 'unknown-assumption assumption-id)]
             [(not (eq? (entity-state assumption) 'held))
              (rejection 'assumption-not-held
                         assumption-id
                         (entity-state assumption))]
             [else
              (make-transition
               `(assumption-retracted ,assumption-id)
               (list
                (changed
                 assumption
                 (entity-change-state
                  assumption 'retracted 'reason reason)))
               '())])))]
       [else (rejection 'malformed-input)])]))

  (define (ready-work-obligations
           state provider-ids effect-ids proposal-ids)
    (filter
     (lambda (obligation)
       (let ([data (obligation-payload obligation)])
         (case (obligation-kind obligation)
           [(compile-provider-request provider-dispatch)
            (and
             (list? data)
             (>= (length data) 2)
             (eq? (car data) 'provider)
             (member (cadr data) provider-ids)
             #t)]
           [(effect-dispatch)
            (and
             (list? data)
             (>= (length data) 2)
             (eq? (car data) 'effect)
             (member (cadr data) effect-ids)
             #t)]
           [(validate-proposal)
            (and
             (exact-list? data 'proposal 2)
             (member (cadr data) proposal-ids)
             #t)]
           [else #f])))
     (ready-obligations state)))

  (define (cancel-scope state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'cancel-scope 3))
            (rejection 'malformed-input)
            (let* ([scope-id (cadr payload)]
                   [reason (caddr payload)]
                   [scope (state-entity state 'scope scope-id)])
              (cond
               [(not scope) (rejection 'unknown-scope scope-id)]
               [(not (eq? (entity-state scope) 'active))
                (rejection 'scope-not-active
                           scope-id
                           (entity-state scope))]
               [else
                (let* ([scope-next
                        (entity-change-state
                         scope 'cancellation-requested
                         'reason reason)]
                       [works
                        (filter
                         (lambda (work)
                           (and
                            (eq? (entity-state work) 'running)
                            (string=?
                             (entity-field work 'scope)
                             scope-id)))
                         (state-entities state 'work-attempt))]
                       [awaits
                        (filter
                         (lambda (await)
                           (and
                            (eq? (entity-state await) 'waiting)
                            (eq? (entity-field await 'owner-kind)
                                 'workflow-scope)
                            (string=?
                             (entity-field await 'scope)
                             scope-id)))
                         (state-entities state 'await))]
                       [folds
                        (filter
                         (lambda (fold)
                           (and
                            (memq (entity-state fold)
                                  '(requested generating candidate))
                            (string=?
                             (entity-field fold 'scope)
                             scope-id)))
                         (state-entities state 'fold-request))]
                       [verifications
                        (filter
                         (lambda (verification)
                           (let ([request
                                  (state-entity
                                   state
                                   'work-request
                                   (entity-field
                                    verification 'request))])
                             (and
                              request
                              (memq
                               (entity-state verification)
                               '(pending running))
                              (string=?
                               (entity-field request 'scope)
                               scope-id))))
                         (state-entities state 'verification))]
                       [verification-obligations
                        (filter
                         (lambda (obligation)
                           (let ([data
                                  (obligation-payload obligation)])
                             (and
                              (eq?
                               (obligation-kind obligation)
                               'run-verification)
                              (exact-list?
                               data 'verification 2)
                              (exists
                               (lambda (verification)
                                 (string=?
                                  (cadr data)
                                  (entity-id verification)))
                               verifications))))
                         (ready-obligations state))]
                       [verification-events
                        (apply
                         append
                         (map
                          (lambda (verification)
                            (let* ([request
                                    (state-entity
                                     state
                                     'work-request
                                     (entity-field
                                      verification 'request))]
                                   [verification-next
                                    (entity-change-state
                                     verification 'cancelled
                                     'reason
                                     `(scope-cancelled ,reason))]
                                   [request-next
                                    (and
                                     (eq?
                                      (entity-state request)
                                      'verifying)
                                     (entity-change-state
                                      request 'cancelled
                                      'terminal-reason reason))])
                              (append
                               (list
                                (changed
                                 verification
                                 verification-next))
                               (if request-next
                                   (list
                                    (changed request request-next))
                                   '()))))
                          verifications))]
                       [specs
                        (append
                         (map
                          (lambda (work)
                            (make-obligation-spec
                             0 'cancel-work
                             `(work ,(entity-id work) ,reason)))
                          works)
                         (map
                          (lambda (await)
                            (make-obligation-spec
                             0 'cancel-await
                             `(await ,(entity-id await) ,reason)))
                          awaits)
                         (map
                          (lambda (fold)
                            (make-obligation-spec
                             0 'cancel-fold
                             `(fold ,(entity-id fold) ,reason)))
                          folds)
                         (list
                          (make-obligation-spec
                           0 'close-scope
                           `(scope ,scope-id ,reason))))])
                  (make-transition
                   `(scope-cancellation-requested
                     ,scope-id
                     ,(length works)
                     ,(length awaits)
                     ,(length folds)
                     ,(length verifications))
                   (append
                    (list (changed scope scope-next))
                    (map consumed verification-obligations)
                    verification-events)
                   specs))])))))

  (define (proposal-cancellation-events proposal)
    (case (entity-state proposal)
      [(raw)
       (let* ([invalid
               (entity-change-state
                proposal 'invalid
                'rejection 'scope-cancelled)]
              [rejected
               (entity-change-state
                invalid 'rejected
                'rejection 'scope-cancelled)])
         (list
          (changed proposal invalid)
          (changed invalid rejected)))]
      [(validated awaiting-approval)
       (let* ([denied
               (entity-change-state
                proposal 'denied
                'rejection 'scope-cancelled)]
              [rejected
               (entity-change-state
                denied 'rejected
                'rejection 'scope-cancelled)])
         (list
          (changed proposal denied)
          (changed denied rejected)))]
      [(authorized)
       (list
        (changed
         proposal
         (entity-change-state
          proposal 'rejected
          'rejection 'scope-cancelled)))]
      [else '()]))

  (define (cancel-provider-data state provider)
    (let* ([state-tag (entity-state provider)]
           [before-start?
            (memq state-tag '(planned prepared))]
           [next
            (entity-change-state
             provider
             (if before-start?
                 'cancelled-before-start
                 'cancelled-after-start)
             'outcome '(cancelled scope-cancelled)
             'next '(pending cancelled))]
           [reservation-id (entity-field provider 'reservation)]
           [reservation
            (and reservation-id
                 (state-entity state 'reservation reservation-id))]
           [budget (and reservation (session-budget state))]
           [reserved
            (and reservation
                 (entity-field reservation 'reserved-micros))]
           [reservation-next
            (and reservation
                 (if before-start?
                     (entity-change-state
                      reservation 'released
                      'reason 'cancelled-before-start)
                     (entity-change-state
                      reservation 'unsettled
                      'reason 'cancelled-after-start)))]
           [budget-next
            (and budget
                 (entity-set
                  budget
                  'reserved
                  (- (entity-field budget 'reserved) reserved)
                  (if before-start? 'reason 'unsettled)
                  (if before-start?
                      'cancelled-before-start
                      (+ (entity-field budget 'unsettled)
                         reserved))))])
      `(provider-cancellation
        ,next
        ,reservation
        ,reservation-next
        ,budget
        ,budget-next)))

  (define (cancel-work state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'cancel-work)]
                   [data (and obligation
                              (obligation-payload obligation))]
                   [work-id
                    (and (exact-list? data 'work 3) (cadr data))]
                   [reason (and work-id (caddr data))]
                   [work
                    (and work-id
                         (state-entity
                          state 'work-attempt work-id))])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery (cadr payload))]
               [(not work) (rejection 'unknown-work work-id)]
               [(not (eq? (entity-state work) 'running))
                (make-transition
                 `(cancel-work-suppressed ,work-id)
                 (list (consumed obligation))
                 '())]
               [else
                (let* ([continuation
                        (state-entity
                         state 'workflow-cont
                         (entity-field work 'continuation))]
                       [await-id (entity-field work 'waiting-await)]
                       [await
                        (and await-id
                             (state-entity state 'await await-id))]
                       [providers
                        (filter
                         (lambda (provider)
                           (and
                            (eq? (entity-field provider 'consumer-kind)
                                 'work-turn)
                            (string=?
                             (entity-field provider 'consumer-id)
                             work-id)
                            (memq (entity-state provider)
                                  '(planned prepared started))))
                         (state-entities state 'provider-attempt))]
                       [effects
                        (filter
                         (lambda (effect)
                           (and
                            (string=?
                             (entity-field effect 'work)
                             work-id)
                            (memq (entity-state effect)
                                  '(prepared started in-doubt))))
                         (state-entities state 'effect-attempt))]
                       [proposals
                        (filter
                         (lambda (proposal)
                           (and
                            (string=?
                             (entity-field proposal 'work)
                             work-id)
                            (not
                             (memq (entity-state proposal)
                                   '(resolved rejected)))))
                         (state-entities state 'proposal))]
                       [approvals
                        (filter
                         (lambda (approval)
                           (and
                            (eq? (entity-state approval) 'waiting)
                            (exists
                             (lambda (proposal)
                               (string=?
                                (entity-field approval 'proposal)
                                (entity-id proposal)))
                             proposals)))
                         (state-entities state 'approval))]
                       [authorizations
                        (filter
                         (lambda (authorization)
                           (and
                            (eq? (entity-state authorization)
                                 'available)
                            (exists
                             (lambda (proposal)
                               (string=?
                                (entity-field
                                 authorization 'proposal)
                                (entity-id proposal)))
                             proposals)))
                         (state-entities state 'authorization))]
                       [work-next
                        (entity-change-state
                         work 'cancelled
                         'waiting-await #f
                         'pending-tools '()
                         'terminal-reason reason)]
                       [continuation-next
                        (entity-change-state
                         continuation 'consumed
                         'consumed-branch 'cancellation
                         'consumed-by (cadr payload))]
                       [await-next
                        (and await
                             (eq? (entity-state await) 'waiting)
                             (entity-change-state
                              await 'cancelled
                              'outcome `(cancelled ,reason)
                              'consumed-by (cadr payload)))]
                       [related-obligations
                        (remp
                         (lambda (candidate)
                           (string=?
                            (obligation-id candidate)
                            (obligation-id obligation)))
                         (ready-work-obligations
                          state
                          (map entity-id providers)
                          (map entity-id effects)
                          (map entity-id proposals)))]
                       [base
                        (append
                         (list
                          (consumed obligation)
                          (changed work work-next)
                          (changed
                           continuation
                           continuation-next))
                         (if await-next
                             (list (changed await await-next))
                             '())
                         (map consumed related-obligations))]
                       [proposal-events
                        (apply append
                               (map proposal-cancellation-events
                                    proposals))]
                       [approval-events
                        (map
                         (lambda (approval)
                           (changed
                            approval
                            (entity-change-state
                             approval 'revoked
                             'decision 'revoked
                             'reason reason)))
                         approvals)]
                       [authorization-events
                        (map
                         (lambda (authorization)
                           (changed
                            authorization
                            (entity-change-state
                             authorization 'revoked
                             'reason reason)))
                         authorizations)]
                       [effect-events
                        (filter-map
                         (lambda (effect)
                           (and
                            (eq? (entity-state effect) 'prepared)
                            (changed
                             effect
                             (entity-change-state
                              effect 'aborted-before-start
                              'outcome
                              `(tool-rejected ,reason)))))
                         effects)])
                  ;; The one-wait invariant means at most one provider is live
                  ;; for an ordinary work turn. Reject malformed histories
                  ;; rather than trying to update the budget twice from one
                  ;; projection revision.
                  (if (> (length providers) 1)
                      (rejection
                       'multiple-live-providers-for-work
                       work-id)
                      (let* ([provider-data
                              (and (pair? providers)
                                   (cancel-provider-data
                                    state (car providers)))]
                             [provider
                              (and provider-data (car providers))]
                             [provider-next
                              (and provider-data
                                   (list-ref provider-data 1))]
                             [reservation
                              (and provider-data
                                   (list-ref provider-data 2))]
                             [reservation-next
                              (and provider-data
                                   (list-ref provider-data 3))]
                             [budget
                              (and provider-data
                                   (list-ref provider-data 4))]
                             [budget-next
                              (and provider-data
                                   (list-ref provider-data 5))]
                             [provider-events
                              (append
                               (if provider
                                   (list
                                    (changed
                                     provider
                                     provider-next))
                                   '())
                               (if reservation
                                   (append
                                    (list
                                     (changed
                                      reservation
                                      reservation-next))
                                    (if
                                     (material-change?
                                      budget budget-next)
                                     (list
                                      (changed budget budget-next))
                                     '()))
                                   '()))]
                             [action
                              (entity-field continuation 'on-cancel)]
                             [join-action
                              (and
                               (pair? action)
                               (eq? (car action) 'report-join)
                               (state-entity
                                state 'join (cadr action)))]
                             [request
                              (and join-action
                                   (state-entity
                                    state
                                    'work-request
                                    (entity-field work 'request)))]
                             [request-next
                              (and
                               request
                               (not
                                (memq
                                 (entity-state request)
                                 '(completed failed cancelled)))
                               (entity-change-state
                                request
                                'cancelled
                                'terminal-reason reason))]
                             [join-next
                              (and
                               join-action
                               (eq? (entity-state join-action) 'waiting)
                               (entity-set
                                join-action
                                'outcomes
                                (append
                                 (entity-field join-action 'outcomes)
                                 `((child-outcome
                                    ,work-id
                                    cancellation
                                    ()
                                    ,reason)))))]
                             [action-events
                              (append
                               (if request-next
                                   (list (changed request request-next))
                                   '())
                               (if join-next
                                   (list
                                    (changed join-action join-next))
                                   '()))]
                             [events
                              (append
                               base
                               proposal-events
                               approval-events
                               authorization-events
                               effect-events
                               provider-events
                               action-events)]
                             [provider-specs
                              (if provider
                                  (list
                                   (make-obligation-spec
                                    (let find-index
                                        ([rest events] [index 0])
                                      (if (equal?
                                           (car rest)
                                           (changed
                                            provider
                                            provider-next))
                                          index
                                          (find-index
                                           (cdr rest)
                                           (+ index 1))))
                                    'apply-provider-next
                                    `(provider ,(entity-id provider))))
                                  '())]
                             [action-specs
                              (case (and (pair? action) (car action))
                                [(close-request)
                                 (list
                                  (make-obligation-spec
                                   2 'close-request action))]
                                [(report-join)
                                 (if join-next
                                     (list
                                      (make-obligation-spec
                                       (- (length events) 1)
                                       'evaluate-join
                                       `(join ,(cadr action))))
                                     '())]
                                [else '()])])
                        (make-transition
                         `(work-cancelled ,work-id)
                         events
                         (append provider-specs action-specs)))))])))))

  (define (cancel-await state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'cancel-await)]
                   [data (and obligation
                              (obligation-payload obligation))]
                   [await-id
                    (and (exact-list? data 'await 3) (cadr data))]
                   [reason (and await-id (caddr data))]
                   [await
                    (and await-id
                         (state-entity state 'await await-id))])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery (cadr payload))]
               [(not await) (rejection 'unknown-await await-id)]
               [(not (eq? (entity-state await) 'waiting))
                (make-transition
                 `(cancel-await-suppressed ,await-id)
                 (list (consumed obligation))
                 '())]
               [else
                (let* ([next
                        (entity-change-state
                         await 'cancelled
                         'outcome `(cancelled ,reason)
                         'consumed-by (cadr payload))]
                       [question
                        (find
                         (lambda (candidate)
                           (and
                            (eq? (entity-state candidate) 'open)
                            (string=?
                             (entity-field candidate 'await)
                             await-id)))
                         (state-entities state 'question))]
                       [question-next
                        (and question
                             (entity-change-state
                              question 'cancelled
                              'reason reason))]
                       [events
                        (append
                         (list
                          (consumed obligation)
                          (changed await next))
                         (if question-next
                             (list
                              (changed question question-next))
                             '()))])
                  (make-transition
                   `(await-cancelled ,await-id)
                   events
                   '()))])))))

  (define (cancel-fold state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'cancel-fold)]
                   [data (and obligation
                              (obligation-payload obligation))]
                   [fold-id
                    (and (exact-list? data 'fold 3) (cadr data))]
                   [reason (and fold-id (caddr data))]
                   [fold
                    (and fold-id
                         (state-entity
                          state 'fold-request fold-id))])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery (cadr payload))]
               [(not fold) (rejection 'unknown-fold fold-id)]
               [(memq (entity-state fold)
                      '(activated rejected failed superseded))
                (make-transition
                 `(cancel-fold-suppressed ,fold-id)
                 (list (consumed obligation))
                 '())]
               [else
                (let ([next
                       (entity-change-state
                        fold 'failed
                        'reason `(cancelled ,reason)
                        'retry-class 'cancelled
                        'retry-after-ms #f)])
                  (make-transition
                   `(fold-cancelled ,fold-id)
                   (list
                    (consumed obligation)
                    (changed fold next))
                   '()))])))))

  (define (close-scope state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'close-scope)]
                   [data (and obligation
                              (obligation-payload obligation))]
                   [scope-id
                    (and (exact-list? data 'scope 3) (cadr data))]
                   [scope
                    (and scope-id
                         (state-entity state 'scope scope-id))])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery (cadr payload))]
               [(not scope) (rejection 'unknown-scope scope-id)]
               [(not
                 (eq? (entity-state scope)
                      'cancellation-requested))
                (rejection 'scope-not-cancelling scope-id)]
               [else
                (let ([live?
                       (or
                        (exists
                         (lambda (work)
                           (and
                            (eq? (entity-state work) 'running)
                            (string=?
                             (entity-field work 'scope)
                             scope-id)))
                         (state-entities state 'work-attempt))
                        (exists
                         (lambda (await)
                           (and
                            (eq? (entity-state await) 'waiting)
                            (string=?
                             (entity-field await 'scope)
                             scope-id)))
                         (state-entities state 'await))
                        (exists
                         (lambda (fold)
                           (and
                            (memq (entity-state fold)
                                  '(requested generating candidate))
                            (string=?
                             (entity-field fold 'scope)
                             scope-id)))
                         (state-entities state 'fold-request)))])
                  (if live?
                      ;; Fair ordering normally delivers this after the cancel
                      ;; obligations. If an embedding chooses otherwise, keep
                      ;; a fresh close continuation rather than stranding it.
                      (make-transition
                       `(scope-close-deferred ,scope-id)
                       (list (consumed obligation)
                             `(fact scope-still-live (,scope-id)))
                       (list
                        (make-obligation-spec
                         1 'close-scope data)))
                      (let ([next
                             (entity-change-state
                              scope 'stopped)])
                        (make-transition
                         `(scope-stopped ,scope-id)
                         (list
                          (consumed obligation)
                          (changed scope next))
                         '()))))])))))

  (define (recover state identity payload)
    (if (not (recovery-identity? identity))
        (rejection 'recovery-identity-required)
        (if (not (exact-list? payload 'recover 1))
            (rejection 'malformed-input)
            (let ([provider
                   (find
                    (lambda (candidate)
                      (eq? (entity-state candidate) 'started))
                    (state-entities state 'provider-attempt))])
              (if provider
                  (provider-terminal
                   state
                   identity
                   `(provider-terminal
                     ,(entity-id provider)
                     (lost recovery)
                     unknown))
                  (let ([effect
                         (find
                          (lambda (candidate)
                            (eq? (entity-state candidate) 'started))
                          (state-entities state 'effect-attempt))])
                    (if effect
                        (let ([next
                               (entity-change-state
                                effect 'in-doubt
                                'outcome '(indeterminate recovery))])
                          (make-transition
                           `(effect-in-doubt ,(entity-id effect))
                           (list (changed effect next))
                           '()))
                        (let ([verification
                               (find
                                (lambda (candidate)
                                  (eq? (entity-state candidate) 'running))
                                (state-entities
                                 state 'verification))])
                          (if verification
                              (let* ([request
                                      (state-entity
                                       state
                                       'work-request
                                       (entity-field
                                        verification 'request))]
                                     [verification-next
                                      (entity-change-state
                                       verification 'failed
                                       'reason
                                       '(verifier-lost recovery))]
                                     [request-next
                                      (and
                                       request
                                       (eq?
                                        (entity-state request)
                                        'verifying)
                                       (entity-change-state
                                        request 'failed
                                        'terminal-reason
                                        '(verifier-lost recovery)))])
                                (make-transition
                                 `(verification-lost
                                   ,(entity-id verification))
                                 (append
                                  (list
                                   (changed
                                    verification
                                    verification-next))
                                  (if request-next
                                      (list
                                       (changed
                                        request
                                        request-next))
                                      '()))
                                 '()))
                              (make-transition
                               '(recovery-stable)
                               '((fact recovery stable))
                               '()))))))))))

  (define (continue-after-approval state identity payload)
    (if (not (runtime? identity))
        (rejection 'runtime-identity-required)
        (if (not (exact-list? payload 'deliver 2))
            (rejection 'malformed-input)
            (let* ([obligation
                    (lookup-ready-obligation
                     state (cadr payload) 'continue-after-approval)]
                   [data (and obligation
                              (obligation-payload obligation))]
                   [approval-id
                    (and (exact-list? data 'approval 3)
                         (cadr data))]
                   [decision (and approval-id (caddr data))]
                   [approval
                    (and approval-id
                         (state-entity
                          state 'approval approval-id))])
              (cond
               [(not obligation)
                (rejection 'duplicate-or-invalid-delivery (cadr payload))]
               [(not approval)
                (rejection 'unknown-approval approval-id)]
               [(not (memq decision '(expired denied revoked)))
                (rejection 'invalid-approval-continuation data)]
               [else
                (let* ([proposal
                        (state-entity
                         state 'proposal
                         (entity-field approval 'proposal))]
                       [work
                        (and proposal
                             (state-entity
                              state 'work-attempt
                              (entity-field proposal 'work)))]
                       [await
                        (and proposal work
                             (tool-await-for
                              state
                              (entity-id proposal)
                              (entity-id work)))]
                       [denied
                        (and proposal
                             (eq? (entity-state proposal)
                                  'awaiting-approval)
                             (entity-change-state
                              proposal 'denied
                              'rejection
                              `(approval ,decision)))]
                       [rejected
                        (and denied
                             (entity-change-state
                              denied 'rejected
                              'rejection
                              `(approval ,decision)))]
                       [base
                        (append
                         (list (consumed obligation))
                         (if denied
                             (list
                              (changed proposal denied)
                              (changed denied rejected))
                             '()))])
                  (if (and await work
                           (eq? (entity-state work) 'running))
                      (let* ([await-next
                              (entity-change-state
                               await 'consumed
                               'outcome
                               `(tool-rejected
                                 ,(entity-id proposal)
                                 (approval ,decision))
                               'consumed-by approval-id)]
                             [work-next
                              (entity-set work
                                          'waiting-await #f
                                          'pending-tools '())]
                             [events
                              (append
                               base
                               (list
                                (changed await await-next)
                                (changed work work-next)))])
                        (make-transition
                         `(approval-applied ,approval-id ,decision)
                         events
                         (list
                          (make-obligation-spec
                           (if denied 2 0)
                           'resume-provider
                           `(await
                             ,(entity-id await)
                             ,(entity-field proposal 'provider)
                             ,(entity-id work)
                             ,(entity-field
                               (state-entity
                                state 'provider-attempt
                                (entity-field proposal 'provider))
                               'route)
                             (tool-rejected
                              ,(entity-id proposal)
                              (approval ,decision)))))))
                      (make-transition
                       `(approval-applied-suppressed
                         ,approval-id
                         ,decision)
                       base
                       '())))])))))

  (define (reconcile-charge state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'reconcile-charge 4))
            (rejection 'malformed-input)
            (let* ([reservation-id (cadr payload)]
                   [actual (caddr payload)]
                   [evidence (cadddr payload)]
                   [reservation
                    (state-entity
                     state 'reservation reservation-id)])
              (cond
               [(not reservation)
                (rejection 'unknown-reservation reservation-id)]
               [(not (eq? (entity-state reservation) 'unsettled))
                (rejection 'reservation-not-unsettled reservation-id)]
               [(not (and (integer? actual) (>= actual 0)))
                (rejection 'invalid-charge actual)]
               [else
                (let* ([budget (session-budget state)]
                       [held
                        (entity-field reservation 'reserved-micros)]
                       [reservation-next
                        (entity-change-state
                         reservation 'reconciled
                         'settled-micros actual
                         'evidence evidence
                         'reason
                         `(reconciled-by ,(cadr identity)))]
                       [budget-next
                        (reaccount-budget
                         budget
                         (entity-field budget 'reserved)
                         (+ (entity-field budget 'settled) actual)
                         (- (entity-field budget 'unsettled) held)
                         `(reconciled-charge-overrun ,reservation-id))])
                  (make-transition
                   `(charge-reconciled ,reservation-id ,actual)
                   (append
                    (list (changed reservation reservation-next))
                    (if (material-change? budget budget-next)
                        (list (changed budget budget-next))
                        '()))
                   '()))])))))

  (define (release-exposure state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'release-exposure 3))
            (rejection 'malformed-input)
            (let* ([reservation-id (cadr payload)]
                   [reason (caddr payload)]
                   [reservation
                    (state-entity
                     state 'reservation reservation-id)])
              (cond
               [(not reservation)
                (rejection 'unknown-reservation reservation-id)]
               [(not (eq? (entity-state reservation) 'unsettled))
                (rejection 'reservation-not-unsettled reservation-id)]
               [else
                (let* ([budget (session-budget state)]
                       [held
                        (entity-field reservation 'reserved-micros)]
                       [reservation-next
                        (entity-change-state
                         reservation 'released
                         'evidence
                         `(principal ,(cadr identity))
                         'reason reason)]
                       [budget-next
                        (reaccount-budget
                         budget
                         (entity-field budget 'reserved)
                         (entity-field budget 'settled)
                         (- (entity-field budget 'unsettled) held)
                         `(release-after-overrun ,reservation-id))])
                  (make-transition
                   `(exposure-released ,reservation-id)
                   (append
                    (list (changed reservation reservation-next))
                    (if (material-change? budget budget-next)
                        (list (changed budget budget-next))
                        '()))
                   '()))])))))

  (define (unpin-context state identity payload)
    (if (not (principal? identity))
        (rejection 'principal-required)
        (if (not (exact-list? payload 'unpin 3))
            (rejection 'malformed-input)
            (let* ([pin-id (cadr payload)]
                   [replacement (caddr payload)]
                   [pin (state-entity state 'pin pin-id)])
              (cond
               [(not (valid-id? pin-id))
                (rejection 'invalid-pin-id pin-id)]
               [(not (or (not replacement)
                         (valid-id? replacement)))
                (rejection 'invalid-replacement-pin replacement)]
               [(not pin) (rejection 'unknown-pin pin-id)]
               [(not (eq? (entity-state pin) 'active))
                (rejection 'pin-not-active pin-id)]
               [else
                (let ([next
                       (entity-change-state
                        pin 'superseded
                        'superseded-by replacement)])
                  (make-transition
                   `(pin-superseded ,pin-id ,replacement)
                   (list (changed pin next))
                   '()))])))))

  (define (deliver state identity payload)
    (if (not (and (list? payload)
                  (>= (length payload) 2)
                  (eq? (car payload) 'deliver)
                  (valid-id? (cadr payload))))
        (rejection 'malformed-input)
        (let ([obligation (state-obligation state (cadr payload))])
          (cond
           [(not obligation)
            (rejection 'unknown-obligation (cadr payload))]
           [(eq? (obligation-state obligation) 'consumed)
            (rejection 'duplicate-delivery (cadr payload))]
           [else
            (case (obligation-kind obligation)
              [(apply-provider-next)
               (apply-provider-next state identity payload)]
              [(validate-proposal)
               (validate-proposal-delivery state identity payload)]
              [(apply-grant)
               (apply-grant state identity payload)]
              [(resume-provider)
               (resume-provider state identity payload)]
              [(finish-work)
               (finish-work state identity payload)]
              [(close-request)
               (close-request state identity payload)]
              [(start-children)
               (start-children state identity payload)]
              [(evaluate-join)
               (evaluate-join state identity payload)]
              [(validate-fold-candidate)
               (validate-fold-candidate state identity payload)]
              [(run-promotion)
               (apply-promotion state identity payload)]
              [(continue-after-user)
               (continue-after-user state identity payload)]
              [(continue-after-approval)
               (continue-after-approval state identity payload)]
              [(cancel-work)
               (cancel-work state identity payload)]
              [(cancel-await)
               (cancel-await state identity payload)]
              [(cancel-fold)
               (cancel-fold state identity payload)]
              [(close-scope)
               (close-scope state identity payload)]
              [(compile-provider-request provider-dispatch effect-dispatch
                                         run-verification)
               (rejection
                'adapter-start-required
                (obligation-kind obligation))]
              [else
               (rejection
                'unimplemented-obligation
                (obligation-kind obligation))])]))))

  (define (command-entity->datum value)
    (if (entity? value) (entity->datum value) value))

  (define (command->datum payload)
    (match-tagged-list
     payload
     [(initialize workspace init policy routes budget lineage scope)
      `(initialize
        ,workspace
        ,init
        ,(command-entity->datum policy)
        ,(map command-entity->datum routes)
        ,(command-entity->datum budget)
        ,lineage
        ,scope)]
     [(revise-configuration expected policy routes)
      `(revise-configuration
        ,expected
        ,(command-entity->datum policy)
        ,(map command-entity->datum routes))]
     [else payload]))

  (define (reduce state identity input)
    (let ([payload (command->datum input)])
      (if (not (and (state? state)
                    (canonical-datum? identity)
                    (canonical-datum? payload)
                    (pair? payload)
                    (symbol? (car payload))))
          (rejection 'invalid-input-boundary)
          (guard
              [condition
               (else
                ;; The irritants are filtered because they are about to be written
                ;; into a durable rejection. An unfiltered irritant that is not
                ;; canonical data trips the canonical check in `store-submit!`,
                ;; which raises out of the submission with *nothing* recorded --
                ;; so an internal error became a total loss of the input rather
                ;; than a durable rejection. `runtime.sls` already filtered its
                ;; equivalent; this one did not.
                ;;
                ;; The code stays `invalid-input`, which is a known
                ;; imprecision: a broken internal invariant is reported the same
                ;; way as a malformed user command, so an operator sees a rejected
                ;; input where the truth is a defect in the reducer. Separating
                ;; them means classifying every condition every handler can raise,
                ;; and the classification has to be right or it is worse than the
                ;; blanket. Recorded rather than guessed at.
                (rejection
                 'invalid-input
                 (condition-message condition)
                 (if (irritants-condition? condition)
                     (filter canonical-datum? (condition-irritants condition))
                     '())))]
            (case (car payload)
              [(initialize) (initialize state identity payload)]
              [(revise-configuration)
               (revise-configuration state identity payload)]
              [(send-message) (send-message state identity payload)]
              [(fork-context) (fork-context state identity payload)]
              [(steer) (steer state identity payload)]
              [(promote) (promote state identity payload)]
              [(react) (add-reaction state identity payload)]
              [(remove-reaction)
               (remove-reaction state identity payload)]
              [(record-assessment)
               (record-assessment state identity payload)]
              [(provider-prepared)
               (provider-prepared state identity payload)]
              [(provider-compile-failed)
               (provider-compile-failed state identity payload)]
              [(start-provider) (start-provider state identity payload)]
              [(provider-terminal)
               (provider-terminal state identity payload)]
              [(start-effect) (start-effect state identity payload)]
              [(effect-terminal) (effect-terminal state identity payload)]
              [(reconcile-effect)
               (reconcile-effect state identity payload)]
              [(grant) (grant-approval state identity payload)]
              [(deny) (deny-approval state identity payload)]
              [(expire-approval)
               (expire-approval state identity payload)]
              [(request-fold) (request-fold state identity payload)]
              [(retry-fold) (retry-fold state identity payload)]
              [(open-user-wait) (open-user-wait state identity payload)]
              [(respond) (respond-user-wait state identity payload)]
              [(pin) (pin-context state identity payload)]
              [(unpin) (unpin-context state identity payload)]
              [(assume) (assume state identity payload)]
              [(retract) (retract state identity payload)]
              [(cancel-scope) (cancel-scope state identity payload)]
              [(start-verification)
               (start-verification state identity payload)]
              [(verification-terminal)
               (verification-terminal state identity payload)]
              [(reconcile-charge)
               (reconcile-charge state identity payload)]
              [(release-exposure)
               (release-exposure state identity payload)]
              [(recover) (recover state identity payload)]
              [(deliver) (deliver state identity payload)]
              [else (rejection 'unknown-input (car payload))])))))
  )
