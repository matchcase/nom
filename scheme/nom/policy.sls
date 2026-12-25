(library (nom policy)
  (export policy-version
          tool-schema-version
          make-default-policy
          make-autonomous-policy
          make-policy
          make-route
          make-budget
          find-active-policy
          find-policy-version
          find-route
          find-route-version
          route-work
          route-split-child-kinds
          route-selection
          route-funding-minimum
          route-segment-limit
          route-turn-call-limit
          route-turn-limit
          route-context-allowance
          route-reservation
          route-usage-cost
          budget-available
          budget-can-reserve?
          canonical-tool-schemas
          tool-vocabulary-horizon
          tool-vocabulary
          workspace-path?
          normalize-tool-args
          validate-tool-arguments
          validate-tool-proposal
          validate-args
          validated-proposal?
          validated-tool
          validated-schema
          validated-args
          validated-effects
          validated-footprint
          validated-containment
          validated-preconditions
          validated-adapter
          validated-decision
          validated-execution-binding
          validated-execution-digest
          recompute-execution-digest
          known-containment-classes
          containment-class-horizon
          known-oracle-kinds
          oracle-kind-horizon
          oracle-for
          oracle-entry?
          tool-adapter-entry?)
  (import (chezscheme)
          (nom base)
          (nom artifact)
          (nom context)
          (nom domain)
          ;; `refine' owns the frozen path/program predicates that used to
          ;; live here; re-exporting keeps every existing importer working.
          (nom refine))

  (define policy-version 1)
  (define tool-schema-version 1)

  (define default-adapters
    '((adapter
       read-file
       1
       "builtin:read-file:v1"
       "deployment:local"
       path-checked
       (read-fs))
      (adapter
       list-files
       1
       "builtin:list-files:v1"
       "deployment:local"
       path-checked
       (read-fs))
      (adapter
       search-files
       1
       "builtin:search-files:v1"
       "deployment:local"
       path-checked
       (read-fs))
      (adapter
       write-file
       1
       "builtin:write-file:v1"
       "deployment:local"
       path-checked
       (read-fs write-fs))
      (adapter
       apply-patch
       1
       "builtin:apply-patch:v1"
       "deployment:local"
       opaque
       (read-fs write-fs))
      (adapter
       run-process
       1
       "builtin:run-process:v1"
       "deployment:local"
       opaque
       (read-fs write-fs exec opaque))
      (adapter
       git-status
       1
       "builtin:git-status:v1"
       "deployment:local"
       opaque
       (read-fs git exec))))

  (define default-rules
    '((rule read-file auto)
      (rule list-files auto)
      (rule search-files auto)
      (rule git-status auto)
      (rule write-file approval)
      (rule apply-patch approval)
      (rule run-process approval)))

  ;; Unattended operation. Every tool decides `auto`, so a `nom drive` started
  ;; under this policy never parks waiting for a human to grant an ordinary
  ;; workspace edit or a process run. It is chosen once, at `init`, and lands
  ;; in the log with the session -- which posture a session ran under is then a
  ;; durable fact about that session rather than a flag someone remembers
  ;; passing. Sessions created with `make-default-policy` are unaffected.
  ;;
  ;; The dotfile escalation in `decision-for/footprint` still applies here,
  ;; because it keys on the operation's footprint rather than on the rule. An
  ;; operation that reaches a `.env` or an `.ssh` key withdraws its automatic
  ;; decision and asks even under this policy. That is deliberate: running
  ;; unattended means not supervising ordinary edits, not handing a
  ;; third-party model whatever credentials happen to sit in the workspace.
  (define autonomous-rules
    '((rule read-file auto)
      (rule list-files auto)
      (rule search-files auto)
      (rule git-status auto)
      (rule write-file auto)
      (rule apply-patch auto)
      (rule run-process auto)))

  (define-record-type cell-division-policy
    (fields threshold child-kinds max-cost-numerator max-cost-denominator))

  (define (distinct-values? values)
    (let loop ([rest values] [seen '()])
      (cond
       [(null? rest) #t]
       [(member (car rest) seen) #f]
       [else
        (loop (cdr rest) (cons (car rest) seen))])))

  (define (decode-cell-division-policy value)
    (match-tagged-list
     value
     [(cellular version threshold child-kinds numerator denominator)
      (and
       (= version 1)
       (integer? threshold)
       (positive? threshold)
       (pair? child-kinds)
       (for-all symbol? child-kinds)
       (not (memq 'synthesis child-kinds))
       (distinct-values? child-kinds)
       (integer? numerator)
       (positive? numerator)
       (integer? denominator)
       (positive? denominator)
       (>= numerator denominator)
       (make-cell-division-policy
        threshold child-kinds numerator denominator))]
     [else #f]))

  (define (valid-split-policy? value)
    (or
     (equal? value '(never))
     (and (decode-cell-division-policy value) #t)))

  ;; The registry carries two entry kinds beside each other: effect
  ;; adapters (`adapter', keyed by tool symbol) and oracle declarations
  ;; (`oracle', keyed by the provider id a route names). An oracle entry is
  ;; the policy's witness that this session permits that cognition source;
  ;; validate-configuration! refuses routes whose provider is undeclared
  ;; when any declaration exists. Kind census lives in `known-oracle-kinds'
  ;; beside the horizon.
  (define (tool-adapter-entry? entry)
    (and (list? entry)
         (= (length entry) 7)
         (eq? (car entry) 'adapter)
         (symbol? (cadr entry))
         (integer? (caddr entry))
         (string? (list-ref entry 3))
         (string? (list-ref entry 4))
         (memq (list-ref entry 5) known-containment-classes)
         (list? (list-ref entry 6))))

  (define (oracle-entry? entry)
    ;; Pure predicate: an invalid provider id refuses the entry rather than
    ;; raising, so make-policy's ensure reports bad registries under its
    ;; own who with the whole registry as irritant.
    (match-tagged-list entry
                       [(oracle provider-id kind implementation deployment)
                        (and (valid-id? provider-id)
                             (memq kind known-oracle-kinds)
                             (string? implementation)
                             (string? deployment))]
                       [else #f]))

  ;; The oracle declaration naming PROVIDER-ID, or #f when the policy does
  ;; not declare it (or declares no oracles at all).
  (define (oracle-for policy provider-id)
    (find
     (lambda (entry)
       (and (eq? (car entry) 'oracle)
            (string=? (cadr entry) provider-id)))
     (entity-field policy 'adapters)))

  (define (make-policy id version rules adapters approval-defaults)
    (require-id 'make-policy id)
    (ensure 'make-policy
            (and (integer? version) (positive? version))
            "invalid policy version"
            version)
    (ensure 'make-policy
            (and (list? rules)
                 (for-all
                  (lambda (rule)
                    (and (list? rule)
                         (= (length rule) 3)
                         (eq? (car rule) 'rule)
                         (symbol? (cadr rule))
                         (memq (caddr rule) '(auto approval deny))))
                  rules))
            "invalid policy rules"
            rules)
    (ensure 'make-policy
            (distinct-values? (map cadr rules))
            "policy contains duplicate tool rules"
            rules)
    (ensure 'make-policy
            (and (list? adapters)
                 (for-all
                  (lambda (entry)
                    (or (tool-adapter-entry? entry)
                        (oracle-entry? entry)))
                  adapters))
            "invalid adapter registry"
            adapters)
    (ensure 'make-policy
            (distinct-values? (map cadr adapters))
            "policy contains duplicate adapter registrations"
            adapters)
    (ensure 'make-policy
            (canonical-datum? approval-defaults)
            "invalid approval defaults"
            approval-defaults)
    (make-entity
     'policy id 0 'active
     `((version ,version)
       (rules ,rules)
       (adapters ,adapters)
       (approval-defaults ,approval-defaults)
       (superseded-by #f))))

  (define default-approvals
    '(approval-defaults
      (expires-after-ms 300000)
      (allowed-principals ("principal:local"))))

  (define (make-default-policy)
    (make-policy
     "policy:default"
     policy-version
     default-rules
     default-adapters
     default-approvals))

  (define (make-autonomous-policy)
    (make-policy
     "policy:autonomous"
     policy-version
     autonomous-rules
     default-adapters
     default-approvals))

  (define (make-route id work-kind provider adapter endpoint-scope model
                      api-format context-policy tools output-limit pricing
                      split-policy version . maybe-selection)
    (require-id 'make-route id)
    (ensure 'make-route
            (and (symbol? work-kind)
                 (not (eq? work-kind 'synthesis)))
            "invalid work kind"
            work-kind)
    (for-each
     (lambda (value) (require-id 'make-route value))
     (list provider endpoint-scope model))
    (ensure 'make-route
            (and (list? adapter)
                 (= (length adapter) 5)
                 (eq? (car adapter) 'provider-adapter)
                 (for-all valid-id? (cdr adapter))
                 (string=? (cadr adapter) provider))
            "route adapter identity must exactly bind its provider"
            adapter
            provider)
    (ensure 'make-route
            (context-policy? context-policy)
            "invalid durable context policy"
            context-policy)
    (ensure 'make-route
            (and (string? api-format)
                 (positive? (string-length api-format)))
            "invalid provider API format"
            api-format)
    (ensure 'make-route
            (and (list? tools)
                 (for-all symbol? tools)
                 (distinct-values? tools))
            "invalid route tool list"
            tools)
    ;; Validate every name now; request compilation must never discover an
    ;; unknown built-in after a provider continuation has been scheduled.
    (canonical-tool-schemas tools)
    (ensure 'make-route
            (and (integer? output-limit) (positive? output-limit))
            "invalid route output limit"
            output-limit)
    (let* ([usable
            (context-policy-usable-input context-policy output-limit)]
           [limits (context-policy-fold-limits context-policy)]
           [source-bytes (fold-limits-source-bytes limits)]
           [candidate-bytes (fold-limits-candidate-bytes limits)]
           [tail-reserve-bytes (fold-limits-tail-reserve-bytes limits)])
      (ensure 'make-route
              (< candidate-bytes source-bytes)
              "fold candidate bound must be strictly reductive"
              candidate-bytes
              source-bytes)
      (ensure 'make-route
              (< (+ candidate-bytes tail-reserve-bytes) usable)
              "summary plus tail reserve exceed usable context"
              candidate-bytes
              tail-reserve-bytes
              usable))
    (ensure 'make-route
            (and (list? pricing)
                 (= (length pricing) 6)
                 (eq? (car pricing) 'pricing)
                 (for-all
                  (lambda (value)
                    (and (integer? value) (>= value 0)))
                  (cdr pricing)))
            "invalid route pricing"
            pricing)
    (ensure 'make-route
            (valid-split-policy? split-policy)
            "invalid split policy"
            split-policy)
    (let ([division (decode-cell-division-policy split-policy)])
      (ensure 'make-route
              (or
               (not division)
               (not
                (memq
                 work-kind
                 (cell-division-policy-child-kinds division))))
              "a cellular route cannot divide into its own work kind"
              work-kind
              split-policy))
    (ensure 'make-route
            (and (integer? version) (positive? version))
            "invalid route version"
            version)
    (let ([selection
           (if (null? maybe-selection)
               'selection-summarized
               (car maybe-selection))])
      (ensure 'make-route
              (memq selection known-selections)
              "unknown context selection"
              selection)
      (make-entity
       'route id 0 'active
       `((work-kind ,work-kind)
         (provider ,provider)
         (adapter ,adapter)
         (endpoint-scope ,endpoint-scope)
         (model ,model)
         (api-format ,api-format)
         (context-policy ,context-policy)
         (tools ,tools)
         (output-limit ,output-limit)
         (pricing ,pricing)
         (split-policy ,split-policy)
         (selection ,selection)
         (version ,version)
         (superseded-by #f)))))

  (define (make-budget id ceiling currency)
    (require-id 'make-budget id)
    (ensure 'make-budget
            (and (integer? ceiling) (positive? ceiling))
            "budget ceiling must be positive"
            ceiling)
    (ensure 'make-budget (symbol? currency) "invalid budget currency" currency)
    (make-entity
     'budget id 0 'active
     `((session-ceiling ,ceiling)
       (reserved 0)
       (settled 0)
       (unsettled 0)
       (currency ,currency)
       (reason #f))))

  (define (find-active-policy state)
    (let ([policies
           (filter
            (lambda (policy)
              (eq? (entity-state policy) 'active))
            (state-entities state 'policy))])
      (ensure 'find-active-policy
              (= (length policies) 1)
              "expected exactly one active policy"
              (map entity-id policies))
      (car policies)))

  (define (find-policy-version state version)
    (let ([policies
           (filter
            (lambda (policy)
              (= (entity-field policy 'version) version))
            (state-entities state 'policy))])
      (ensure 'find-policy-version
              (= (length policies) 1)
              "expected exactly one policy at configuration version"
              version
              (map entity-id policies))
      (car policies)))

  (define (find-route state work-kind)
    (let ([routes
           (filter
            (lambda (route)
              (and (eq? (entity-state route) 'active)
                   (eq? (entity-field route 'work-kind) work-kind)))
            (state-entities state 'route))])
      (ensure 'find-route
              (= (length routes) 1)
              "expected exactly one route for work kind"
              work-kind
              (map entity-id routes))
      (car routes)))

  (define (find-route-version state work-kind version)
    (let ([routes
           (filter
            (lambda (route)
              (and
               (eq? (entity-field route 'work-kind) work-kind)
               (= (entity-field route 'version) version)))
            (state-entities state 'route))])
      (ensure 'find-route-version
              (= (length routes) 1)
              "expected exactly one route for work kind and version"
              work-kind
              version
              (map entity-id routes))
      (car routes)))

  (define (route-split-child-kinds route)
    (let ([policy (entity-field route 'split-policy)])
      (cond
       [(equal? policy '(never)) '()]
       [(decode-cell-division-policy policy)
        => cell-division-policy-child-kinds]
       [else
        (error
         'route-split-child-kinds
         "invalid cellular split policy"
         policy)])))

  (define (route-selection route)
    (entity-field route 'selection))

  (define (route-worst-case-reservation route)
    (route-reservation
     route
     (context-policy-usable-input
      (entity-field route 'context-policy)
      (entity-field route 'output-limit))))

  (define (route-funding-minimum route)
    ;; Even a free route owns a live continuation and therefore receives one
    ;; allocation unit. Paid routes receive at least their pessimistic bound.
    (max 1 (route-worst-case-reservation route)))

  (define (single-route-decision work-kind route reason)
    `(single
      ,work-kind
      ,(entity-id route)
      (configuration ,(entity-field route 'version))
      (reason ,reason)))

  (define (route-work state work-kind complexity allocation)
    (ensure 'route-work
            (and (integer? complexity) (>= complexity 0))
            "invalid work complexity"
            complexity)
    (ensure 'route-work
            (and (integer? allocation) (positive? allocation))
            "invalid work allocation"
            allocation)
    (let* ([route (find-route state work-kind)]
           [policy (entity-field route 'split-policy)])
      (cond
       [(equal? policy '(never))
        (single-route-decision work-kind route 'division-disabled)]
       [(decode-cell-division-policy policy)
        =>
        (lambda (division)
          (if (< complexity
                 (cell-division-policy-threshold division))
              (single-route-decision
               work-kind route 'below-complexity-threshold)
              (let* ([version (entity-field route 'version)]
                     [child-kinds
                      (cell-division-policy-child-kinds division)]
                     [child-routes
                      (map
                       (lambda (kind)
                         (find-route-version state kind version))
                       child-kinds)]
                     [routes
                      (append child-routes (list route))]
                     [single-cost
                      (route-worst-case-reservation route)]
                     [split-cost
                      (apply
                       + 0
                       (map route-worst-case-reservation routes))]
                     [funding
                      (apply
                       + 0
                       (map route-funding-minimum routes))]
                     [cost-acceptable?
                      (if (zero? single-cost)
                          (zero? split-cost)
                          (<=
                           (* split-cost
                              (cell-division-policy-max-cost-denominator
                               division))
                           (* single-cost
                              (cell-division-policy-max-cost-numerator
                               division))))])
                (cond
                 [(not cost-acceptable?)
                  (single-route-decision
                   work-kind route
                   `(division-cost
                     ,split-cost
                     exceeds-ratio
                     ,single-cost
                     ,(cell-division-policy-max-cost-numerator
                       division)
                     ,(cell-division-policy-max-cost-denominator
                       division)))]
                 [(< allocation funding)
                  (single-route-decision
                   work-kind route
                   `(division-unfunded ,allocation ,funding))]
                 [else
                  `(split
                    all
                    ,child-kinds
                    (configuration ,version)
                    (estimated-single-micros ,single-cost)
                    (estimated-split-micros ,split-cost)
                    (funding-minimum ,funding))]))))]
       [else
        (error 'route-work "unknown split policy" policy)])))

  (define (ceil-div numerator denominator)
    (quotient (+ numerator denominator -1) denominator))


  ;; Route rates are quoted in micros per MILLION tokens -- the unit every
  ;; provider publishes -- so turning a token count into micros divides by
  ;; this. It appeared as a bare 1000000 in six places, beside other large
  ;; round numbers that are budgets and ceilings and mean nothing like it.
  (define tokens-per-rate-unit 1000000)

  (define (route-reservation route maximum-input-tokens)
    (ensure 'route-reservation
            (and (entity? route)
                 (eq? (entity-kind route) 'route)
                 (memq (entity-state route) '(active superseded)))
            "invalid route"
            route)
    (ensure 'route-reservation
            (and (integer? maximum-input-tokens)
                 (>= maximum-input-tokens 0))
            "invalid maximum input tokens"
            maximum-input-tokens)
    (let* ([pricing (entity-field route 'pricing)]
           [input-rates
            (list
             (list-ref pricing 1)
             (list-ref pricing 2)
             (list-ref pricing 3))]
           [input-rate
            (max
             (car input-rates)
             (cadr input-rates)
             (caddr input-rates))]
           ;; Settlement rounds each input class separately. The ceiling of a
           ;; sum of at most k nonzero terms is bounded by the ceiling of their
           ;; max-rate aggregate plus k-1. Without this correction a 1/1/1
           ;; partition at tiny rates can settle above its reservation.
           [input-rounding-slack
            (if (zero? maximum-input-tokens)
                0
                (max
                 0
                 (-
                  (length
                   (filter positive? input-rates))
                  1)))]
           [output-rate (list-ref pricing 4)]
           [fixed (list-ref pricing 5)]
           [output-limit (entity-field route 'output-limit)])
      (+ fixed
         (ceil-div (* maximum-input-tokens input-rate) tokens-per-rate-unit)
         input-rounding-slack
         (ceil-div (* output-limit output-rate) tokens-per-rate-unit))))

  (define (route-usage-cost route input cache-read cache-write output)
    (ensure 'route-usage-cost
            (and (entity? route)
                 (eq? (entity-kind route) 'route))
            "invalid route"
            route)
    (and
     (for-all
      (lambda (value)
        (and (integer? value) (>= value 0)))
      (list input cache-read cache-write output))
     (<= (+ cache-read cache-write) input)
     (let* ([pricing (entity-field route 'pricing)]
            [input-rate (list-ref pricing 1)]
            [cache-read-rate (list-ref pricing 2)]
            [cache-write-rate (list-ref pricing 3)]
            [output-rate (list-ref pricing 4)]
            [fixed (list-ref pricing 5)]
            [uncached (- input cache-read cache-write)])
       (+ fixed
          (ceil-div (* uncached input-rate) tokens-per-rate-unit)
          (ceil-div (* cache-read cache-read-rate) tokens-per-rate-unit)
          (ceil-div (* cache-write cache-write-rate) tokens-per-rate-unit)
          (ceil-div (* output output-rate) tokens-per-rate-unit)))))

  (define (budget-available budget)
    (ensure 'budget-available
            (and (entity? budget)
                 (eq? (entity-kind budget) 'budget))
            "invalid budget"
            budget)
    (- (entity-field budget 'session-ceiling)
       (entity-field budget 'reserved)
       (entity-field budget 'settled)
       (entity-field budget 'unsettled)))

  (define (budget-can-reserve? budget amount)
    (and (eq? (entity-state budget) 'active)
         (integer? amount)
         (>= amount 0)
         (<= amount (budget-available budget))))

  ;; How many tool calls one turn may make.
  ;;
  ;; Fixed rather than derived, and everything else is sized around it. The
  ;; reason it is a constant is that the quantity it feeds -- how far apart two
  ;; fold split points can be -- has to be solvable for the segment limit, and
  ;; two unknowns are not.
  ;;
  ;; Two, because it divides the segment budget by `2n - 1` and the cost of
  ;; raising it is paid in how much of a file one call may return. Two keeps
  ;; parallel tool calls working at a segment limit still worth having; four
  ;; would cut that limit to a third of it, and at the window the tests run at
  ;; there is no configuration where four calls of useful size can be folded at
  ;; all.
  (define turn-call-limit 2)

  (define (route-turn-call-limit route)
    (ensure 'route-turn-call-limit
            (and
             (entity? route)
             (eq? (entity-kind route) 'route))
            "expected route"
            route)
    turn-call-limit)

  ;; The largest history one turn can put between two protocol-closed nodes.
  ;;
  ;; Only a turn ending closes a boundary -- a turn with further calls queued
  ;; leaves every result it produces open, because a summary cannot come
  ;; between an assistant turn and the results that belong to it. So this is
  ;; the distance between consecutive fold split points, and it is the quantity
  ;; the segment limit below exists to keep finite.
  (define (route-turn-limit route)
    (+ (* (route-turn-call-limit route)
          (route-segment-limit route))
       (entity-field route 'output-limit)))

  ;; The largest single tool result or answer a route will carry.
  ;;
  ;; This used to be the fold trigger, capped at 64 KB -- which let one tool
  ;; result be half the usable context. That is the root of BONE-18. A fold
  ;; splits at a closed node, `max-source-bytes` bounds what is left of the
  ;; split and `max-rebase-bytes` what is right of it, so a legal split exists
  ;; only when some closed node lands in `[path - rebase, source]`. Closed
  ;; nodes are one turn apart, so that window has to be at least a whole turn
  ;; wide:
  ;;
  ;;   source + rebase >= ceiling + 2 * turn
  ;;
  ;; where `ceiling` is where a request is refused and `turn` is
  ;; `calls * segment + output`. With the segment limit set from the trigger,
  ;; one turn could be wider than both bounds put together, and a history that
  ;; closed in the wrong two places could not be folded anywhere -- silently,
  ;; because a refused fold is skipped. A live audit spent every correction it
  ;; had on `context-exhausted` that way, with a fold it could never take.
  ;;
  ;; So the segment limit is solved for instead of guessed. Substituting
  ;; `ceiling = usable - trigger - output - segment` (the allowance, which is
  ;; itself a function of this quantity) into the inequality and solving for
  ;; equality gives the expression below. Sized this way the guarantee holds by
  ;; construction, and `validate-provider-capacity!` checks it rather than
  ;; trusting it -- a route whose fold bounds are too small for its window is
  ;; refused at startup instead of folding for a while and then stopping.
  ;;
  ;; The 64 KB cap stays: past it the number stops being a context bound and
  ;; starts being a promise about how much of a file one call can return.
  (define (route-segment-limit route)
    (ensure 'route-segment-limit
            (and
             (entity? route)
             (eq? (entity-kind route) 'route))
            "expected route"
            route)
    (let* ([policy (entity-field route 'context-policy)]
           [output-limit (entity-field route 'output-limit)]
           [usable (context-policy-usable-input policy output-limit)]
           [trigger (context-policy-fold-trigger policy output-limit)]
           [limits (context-policy-fold-limits policy)]
           [window
            (- (+ (fold-limits-source-bytes limits)
                  (fold-limits-tail-reserve-bytes limits))
               (- usable trigger)
               output-limit)]
           ;; Keep the allowance positive: at or above this the ceiling stops
           ;; being the allowance and the solution above no longer describes
           ;; it. Routes that reach the clamp are caught by the capacity check.
           [headroom (max 1 (- usable trigger output-limit 1))])
      (max
       1
       (min
        65536
        headroom
        (quotient window (- (* 2 turn-call-limit) 1))))))

  ;; How much accumulated context a request may carry before the next segment
  ;; has nowhere to go. The fold is what normally reduces a long history, but
  ;; it cannot run inside a request -- `protocol-boundary-closed?` needs a
  ;; terminal work-request and nothing is terminal mid-request -- so within one
  ;; request this is a ceiling rather than a mark to compress at.
  ;;
  ;; Three things share the compiled request with the path and are not counted
  ;; in it: the static half, which `validate-provider-capacity!` already pins
  ;; at or below the fold trigger; the assistant turn the model is about to
  ;; write, bounded by the output limit; and the one segment that may still
  ;; arrive after the last check passed, bounded by the segment limit. All
  ;; three are subtracted, so a path that was inside the allowance is still
  ;; inside `usable` after the segment it did not know about lands.
  ;;
  ;; Zero means the route is too small to hold a request of its own maximum
  ;; shape and the ceiling is not enforceable -- a segment limit of half the
  ;; usable window leaves nothing once the static half is reserved. Test routes
  ;; are built this way; real ones are not, because the 65536 cap on the
  ;; segment limit binds long before it. Callers read zero as "no ceiling" and
  ;; fall back to the window check at compile, which is where this started.
  ;;
  ;; The residual this does not model -- JSON escaping, the provider's chat
  ;; template -- is what THEORY-10 already covers by detection rather than
  ;; arithmetic.
  (define (route-context-allowance route)
    (ensure 'route-context-allowance
            (and
             (entity? route)
             (eq? (entity-kind route) 'route))
            "expected route"
            route)
    (let* ([policy (entity-field route 'context-policy)]
           [output-limit (entity-field route 'output-limit)]
           [usable (context-policy-usable-input policy output-limit)]
           [trigger (context-policy-fold-trigger policy output-limit)])
      (max
       0
       (- usable trigger output-limit (route-segment-limit route)))))

  (define tool-schema-table
    '((read-file
       (description "Read one bounded workspace-relative file.")
       (required (path string) (max-bytes positive-integer))
       (refinements
        (path (matches workspace-path))
        (max-bytes (int 1 segment-limit))))
      (list-files
       (description "List bounded workspace-relative repository paths.")
       (required (root string) (max-entries positive-integer))
       (refinements
        (root (matches list-root))
        (max-entries (int 1 list-bound))))
      (search-files
       (description
        "Find a literal string in workspace files. Not a regular expression.")
       (required
        (pattern string)
        (root string)
        (max-matches positive-integer))
       (refinements
        (pattern (matches search-pattern))
        (root (matches list-root))
        (max-matches (int 1 list-bound))))
      (write-file
       (description
        "Atomically replace one workspace file after a hash precondition is rechecked under nom's workspace lease.")
       (required
        (path string)
        (content artifact-ref)
        (expected before-condition)
        (max-bytes positive-integer))
       (refinements
        (path (matches workspace-path))
        (max-bytes (int 1 segment-limit))))
      (apply-patch
       (description
        "Apply a bounded patch artifact under an exact Git-tree precondition.")
       (required
        (patch artifact-ref)
        (base-tree string)
        (max-bytes positive-integer))
       (refinements
        (max-bytes (int 1 segment-limit))))
      (run-process
       (description
        "Run bounded argv in an opaque host process. The network flag records intent; it does not claim isolation.")
       (required
        (program string)
        (argv string-list)
        (cwd string)
        (timeout-ms positive-integer)
        (output-max positive-integer)
        (network boolean))
       (refinements
        (program (matches program-name))
        (argv (matches argv-list))
        (cwd (matches list-root))
        (timeout-ms (int 1 600000))
        (output-max (int 1 segment-limit))
        (network (is boolean))))
      (git-status
       (description "Inspect bounded Git status without mutation.")
       (required (max-bytes positive-integer))
       (refinements
        (max-bytes (int 1 segment-limit))))))

  ;; A closed vocabulary (ARCHITECTURE.md 2a). See `known-selections-horizon'
  ;; for why a closed set of symbols must say what it deleted.
  (define tool-vocabulary-horizon
    (string-append
     "tool-schema-table fixes what nom can propose to do. Every act outside "
     "it is not merely unavailable but unsayable, and four classes matter. "
     "(1) Acts on anything that is not the workspace filesystem or git: a "
     "database, an HTTP endpoint, a message queue, a second nom. run-process "
     "can reach them only as opaque argv, which means the authority model "
     "sees a process and not the effect, and the footprint it receipts is "
     "`paths-unenforced'. (2) Acts addressed to a human: ask, escalate, "
     "hand off, request a judgement. A question is a provider outcome rather "
     "than a tool, so a human is something the model may talk to and never "
     "something it may call. (3) Acts that undo: every schema here describes "
     "a forward change, and compensation is the authority model's business "
     "afterward rather than a thing the model can propose. (4) Acts over "
     "durations -- watch, wait until, retry on change -- because a proposal "
     "resolves within one turn and there is no vocabulary for an effect that "
     "outlives it. Types are the other half of this: a typed tool-call IR "
     "carries refinements (Enum, Range, Pattern, Brand, Taint) that make a "
     "tainted value reaching a sink a type error before anything runs. These "
     "schemas carry shapes only, so that class of error is expressible here "
     "as a runtime refusal and not as a static one."))

  ;; A closed vocabulary that cannot be enumerated cannot be audited. Without
  ;; this, the only available tripwire counted the length of the list the test
  ;; itself passed in -- which trips when a tool is removed and never when one
  ;; is added, the direction a silent-growth guard exists for. Same census as
  ;; `entity-kinds`, for the same reason.
  ;; The containment class set: how nom classifies what an effect adapter can
  ;; actually contain. The enforced set is `known-containment-classes' beside
  ;; the adapter validation; adding a class means a new containment mechanism
  ;; exists in the platform layer, which changes what the authority model can
  ;; promise.
  (define known-containment-classes
    '(path-checked capability sandbox opaque))

  (define containment-class-horizon
    (string-append
     "containment classes are exactly four, and each names a different"
     " promise about what an effect adapter can reach. (1) path-checked: the"
     " adapter resolves every path through the workspace lease, so the"
     " footprint declaration is verified against real resolution. (2)"
     " capability: access flows through scoped handles the reducer mints,"
     " so possession of the capability is the authority. (3) sandbox:"
     " operating-system enforcement surrounds the effect, so the footprint"
     " is checked by something outside nom. (4) opaque: nothing is enforced"
     " and the footprint declaration is trust, not guarantee -- recorded as"
     " such so downstream authority decisions can price it. A fifth class"
     " would mean a new containment mechanism in platform.sls with its own"
     " verification evidence; deleting one changes what every existing"
     " adapter registry entry means."))

  (define known-oracle-kinds '(model human cache composite))

  (define oracle-kind-horizon
    (string-append
     "oracle kinds are exactly four, and each names a different source a"
     " route may bind as its cognition. (1) model: an external language"
     " model over a wire, billed per token, nondeterministic between"
     " identical requests unless cached. (2) human: a blocking person,"
     " reading the compiled prompt and answering through the same five"
     " outcomes; authority flows from their judgement alone. (3) cache:"
     " the session's own record replayed for identical compiled requests,"
     " at zero marginal cost. (4) composite: several sources behind one"
     " selection rule, which inherits every hazard of its parts. A fifth"
     " kind would mean a new source of protocol-level decisions with its"
     " own failure modes, pricing, and audit obligations; deleting one"
     " strands every policy that declares it."))

  (define (tool-vocabulary) (map car tool-schema-table))

  (define (canonical-tool-schemas tools)
    (ensure 'canonical-tool-schemas
            (and (list? tools) (for-all symbol? tools))
            "invalid tool list"
            tools)
    ;; Membership is checked before anything dereferences a schema, so an
    ;; unknown tool reports itself instead of crashing on `(cdr #f)'. The
    ;; audit then runs once per schema: a malformed declaration must stop the
    ;; session here, loudly, rather than surface at some later proposal as a
    ;; crash -- or worse, as a refusal blaming the model.
    (for-each
     (lambda (tool)
       (let ([schema (assq tool tool-schema-table)])
         (ensure 'canonical-tool-schemas
                 schema
                 "unknown built-in tool"
                 tool)
         (let ([entry (assq 'refinements (cdr schema))])
           (when entry
             (validate-declarations
              (cdr entry) '(segment-limit list-bound))))))
     tools)
    `(tool-schemas
      ,tool-schema-version
      ,(map
        (lambda (tool)
          (assq tool tool-schema-table))
        (list-sort
         (lambda (left right)
           (string<? (symbol->string left)
                     (symbol->string right)))
         tools))))

  ;; `contains-character?', `split-path', and `workspace-path?' live in
  ;; `(nom refine)' now, as the bodies of the frozen patterns the declared
  ;; refinements name; `split-path' is imported for `hidden-path?' below.

  (define (argument-entry? value)
    (and (list? value)
         (= (length value) 2)
         (symbol? (car value))
         (canonical-datum? (cadr value))))

  (define (normalize-tool-args args)
    (ensure 'normalize-tool-args
            (and (list? args) (for-all argument-entry? args))
            "tool arguments must be field/value pairs"
            args)
    (let ([sorted
           (list-sort
            (lambda (left right)
              (string<? (symbol->string (car left))
                        (symbol->string (car right))))
            args)])
      (ensure 'normalize-tool-args
              (let loop ([rest sorted] [prior #f])
                (cond
                 [(null? rest) #t]
                 [(and prior (eq? prior (caar rest))) #f]
                 [else (loop (cdr rest) (caar rest))]))
              "duplicate tool argument"
              args)
      sorted))

  (define (args-exact? args names)
    (equal? (map car args)
            (list-sort
             (lambda (left right)
               (string<? (symbol->string left)
                         (symbol->string right)))
             names)))

  (define (arg args name)
    (cadr (assq name args)))

  (define (bounded-positive? value maximum)
    (and (integer? value) (positive? value) (<= value maximum)))

  (define (sha-condition? value)
    (or (equal? value '(absent))
        (and (list? value)
             (= (length value) 2)
             (eq? (car value) 'sha256)
             (string? (cadr value))
             (= (string-length (cadr value)) 64)
             (guard
                 [condition (else #f)]
               (= (bytevector-length (hex->bytevector (cadr value))) 32)))))

  ;; A well-formed program *name*, and nothing more. It rejects a `/`, so the
  ;; argument names something on the process search path rather than an
  ;; arbitrary absolute file — but `sh`, `env`, `python3`, and `perl` are all
  ;; well-formed names, and `env` alone restores absolute paths and an
  ;; arbitrary environment. This is a shape check on an argument, not a
  ;; restriction on what `run-process` can do; the boundary that matters is the
  ;; `approval` rule in `default-rules`, which is why it is not `auto`.
  ;; The check itself lives in `(nom refine)' as the frozen `program-name`
  ;; pattern; the declaration above is its single statement.

  ;; Bound symbols appearing in declared refinements resolve per validation,
  ;; because one of them scales with the route's segment limit. There is one
  ;; list bound, not two: entry and match caps were the same quotient before
  ;; the grammar existed, and two names would assert a distinction that does
  ;; not exist.
  (define (refinement-bounds segment-limit)
    `((segment-limit . ,segment-limit)
      (list-bound . ,(max 1 (quotient segment-limit 64)))))

  (define (declared-refusal tool args segment-limit)
    ;; An unknown tool has no schema entry and therefore no declarations;
    ;; the case below owns that verdict. Destructuring a missing entry here
    ;; would crash into the guard and answer prose where the typed reason
    ;; belongs.
    (let* ([schema-entry (assq tool tool-schema-table)]
           [entry (and schema-entry
                       (assq 'refinements (cdr schema-entry)))])
      (and entry
           (let ([failures
                  (check-refinements
                   (cdr entry) args (refinement-bounds segment-limit))])
             (and (pair? failures)
                  `(invalid invalid-arguments (refusals ,@failures)))))))

  (define (validate-args tool args segment-limit)
    (guard
        [condition
         (else `(invalid invalid-arguments ,(condition-message condition)))]
      (let ([args (normalize-tool-args args)])
        ;; The declarations in `tool-schema-table' are the single source for
        ;; argument shape: the model sees them as part of its tool bundle and
        ;; this check enforces exactly what they say. A failure names every
        ;; offending field with kind, expectation, and actual shape -- the
        ;; verbatim type error a correcting turn can act on -- all at once
        ;; rather than one per round trip. The datum is returned, never
        ;; raised: routing it through an exception would stringify it at the
        ;; guard and launder the structure back into prose.
        (or (declared-refusal tool args segment-limit)
            (case tool
              [(read-file)
               (ensure 'validate-tool-proposal
                       (args-exact? args '(path max-bytes))
                       "read-file argument set mismatch")
               `(valid
                 ,args
                 (read-fs)
                 (footprint
                  (reads (,(arg args 'path)))
                  (writes ())
                  (hosts ())
                  (repositories ()))
                 path-checked
                 (preconditions))]
              [(list-files)
               (ensure 'validate-tool-proposal
                       (args-exact? args '(root max-entries))
                       "list-files argument set mismatch")
               `(valid
                 ,args
                 (read-fs)
                 (footprint
                  (reads (,(arg args 'root)))
                  (writes ())
                  (hosts ())
                  (repositories ()))
                 path-checked
                 (preconditions))]
              [(search-files)
               (ensure 'validate-tool-proposal
                       (args-exact? args '(pattern root max-matches))
                       "search-files argument set mismatch")
               ;; The empty-pattern guard lives in the declared refinement: an
               ;; empty needle matches every line of every file, which is the
               ;; listing tool wearing a disguise and the most expensive way to
               ;; ask for nothing. The upper bound keeps the scan's inner loop
               ;; short.
               `(valid
                 ,args
                 (read-fs)
                 (footprint
                  (reads (,(arg args 'root)))
                  (writes ())
                  (hosts ())
                  (repositories ()))
                 path-checked
                 (preconditions))]
              [(write-file)
               (ensure 'validate-tool-proposal
                       (args-exact?
                        args
                        '(path content expected max-bytes))
                       "write-file argument set mismatch")
               (ensure 'validate-tool-proposal
                       (artifact-ref? (arg args 'content))
                       "content is not a durable artifact")
               (ensure 'validate-tool-proposal
                       (sha-condition? (arg args 'expected))
                       "invalid write precondition")
               ;; The content<=max-bytes coupling is cross-field and therefore
               ;; outside the refinement grammar's reach; the horizon records
               ;; that gap rather than pretending a per-field kind covers it.
               (ensure 'validate-tool-proposal
                       (and
                        (bounded-positive? (arg args 'max-bytes)
                                           segment-limit)
                        (<= (artifact-ref-length (arg args 'content))
                            (arg args 'max-bytes)))
                       "invalid write bound")
               `(valid
                 ,args
                 (read-fs write-fs)
                 (footprint
                  (reads (,(arg args 'path)))
                  (writes (,(arg args 'path)))
                  (hosts ())
                  (repositories ()))
                 path-checked
                 (preconditions
                  (before ,(arg args 'path) ,(arg args 'expected))))]
              [(apply-patch)
               (ensure 'validate-tool-proposal
                       (args-exact? args '(patch base-tree max-bytes))
                       "apply-patch argument set mismatch")
               (ensure 'validate-tool-proposal
                       (artifact-ref? (arg args 'patch))
                       "patch is not a durable artifact")
               ;; base-tree stays hand-checked, outside the grammar: it must
               ;; accept any positive length and every len carries both bounds.
               ;; The horizon records the gap rather than a cap narrowing what
               ;; the field always admitted. The patch<=max-bytes coupling is
               ;; cross-field and stays beside it for the same reason.
               (ensure 'validate-tool-proposal
                       (and (string? (arg args 'base-tree))
                            (positive? (string-length (arg args 'base-tree))))
                       "invalid Git tree precondition")
               (ensure 'validate-tool-proposal
                       (and
                        (bounded-positive? (arg args 'max-bytes)
                                           segment-limit)
                        (<= (artifact-ref-length (arg args 'patch))
                            (arg args 'max-bytes)))
                       "invalid patch bound")
               `(valid
                 ,args
                 (read-fs write-fs git)
                 (footprint
                  (reads ("." paths-unenforced))
                  (writes ("." paths-unenforced))
                  (hosts ())
                  (repositories (workspace)))
                 opaque
                 (preconditions
                  (git-tree ,(arg args 'base-tree))))]
              [(run-process)
               (ensure 'validate-tool-proposal
                       (args-exact?
                        args
                        '(program argv cwd timeout-ms output-max network))
                       "run-process argument set mismatch")
               `(valid
                 ,args
                 (read-fs write-fs exec opaque)
                 (footprint
                  (reads (,(arg args 'cwd) paths-unenforced))
                  (writes (,(arg args 'cwd) paths-unenforced))
                  (hosts
                   (,(if (arg args 'network)
                         'network-declared
                         'network-unenforced)))
                  (repositories ()))
                 opaque
                 (preconditions))]
              [(git-status)
               (ensure 'validate-tool-proposal
                       (args-exact? args '(max-bytes))
                       "git-status argument set mismatch")
               `(valid
                 ,args
                 (read-fs git exec)
                 (footprint
                  (reads ("." paths-unenforced))
                  (writes ())
                  (hosts ())
                  (repositories (workspace)))
                 opaque
                 (preconditions))]
              [else `(invalid unknown-tool ,tool)])))))

  ;; Provider adapters use this before publishing artifact-bearing arguments.
  ;; Sharing the reducer's canonical syntactic validator keeps the wire
  ;; boundary and durable transition from developing different notions of a
  ;; well-formed tool call.
  (define (validate-tool-arguments tool args segment-limit)
    (ensure 'validate-tool-arguments
            (symbol? tool)
            "tool must be a symbol"
            tool)
    (ensure 'validate-tool-arguments
            (and (integer? segment-limit) (positive? segment-limit))
            "segment limit must be a positive integer"
            segment-limit)
    (let ([validated (validate-args tool args segment-limit)])
      (ensure 'validate-tool-arguments
              (and (pair? validated) (eq? (car validated) 'valid))
              "provider returned invalid tool arguments"
              validated)
      (cadr validated)))

  (define (adapter-for policy tool schema)
    (find
     (lambda (adapter)
       (and (eq? (cadr adapter) tool)
            (= (caddr adapter) schema)))
     (entity-field policy 'adapters)))

  (define (decision-for policy tool)
    (let ([rule
           (find
            (lambda (rule) (eq? (cadr rule) tool))
            (entity-field policy 'rules))])
      (if rule (caddr rule) 'deny)))

  ;; A path component that begins with a dot is not an ordinary source file.
  ;; The credentials a coding agent must never quietly read are all of this
  ;; shape -- .env, .npmrc, .aws/credentials, .ssh/id_ed25519, .netrc -- and so
  ;; are plenty of harmless files, which is exactly why this does not deny
  ;; them. It withdraws the automatic decision and asks. A curated list of
  ;; secret filenames fails open on the next name nobody thought of; requiring
  ;; one approval fails closed, and the operator sees the path before deciding.
  (define (hidden-path? value)
    (and (string? value)
         (exists
          (lambda (part)
            (and (positive? (string-length part))
                 (char=? (string-ref part 0) #\.)
                 ;; `.` is the whole workspace, which list-files already
                 ;; treats as ordinary and which reveals nothing by itself.
                 (not (string=? part "."))))
          (split-path value))))

  ;; The footprint is the validated, tool-independent statement of which paths
  ;; an operation touches, so escalating from it covers tools this function has
  ;; never heard of rather than only the argument schemas known today.
  (define (footprint-paths footprint)
    (if (and (pair? footprint) (eq? (car footprint) 'footprint))
        (apply
         append
         (map
          (lambda (name)
            (let ([entry (assq name (cdr footprint))])
              (if (and (pair? entry) (pair? (cdr entry)) (list? (cadr entry)))
                  (cadr entry)
                  '())))
          '(reads writes)))
        '()))

  ;; Escalation is one-way. An `approval` or `deny` rule is never softened, and
  ;; a policy that already demands approval is unaffected.
  (define (decision-for/footprint policy tool footprint)
    (let ([decision (decision-for policy tool)])
      (if (and (eq? decision 'auto)
               (exists hidden-path? (footprint-paths footprint)))
          'approval
          decision)))

  (define (execution-binding session scope proposal tool schema args adapter
                             effects footprint containment preconditions
                             policy)
    `(execution-binding
      1
      (session ,session)
      (scope ,scope)
      (proposal ,proposal)
      (tool ,tool)
      (tool-schema ,schema)
      (canonical-args-digest
       ,(domain-hash 'nom.tool-args.v1 tool schema args))
      (adapter-implementation ,(list-ref adapter 3))
      (adapter-deployment ,(list-ref adapter 4))
      (effects ,effects)
      (footprint-digest
       ,(domain-hash 'nom.footprint.v1 footprint))
      (containment ,containment)
      (precondition-digest
       ,(domain-hash 'nom.preconditions.v1 preconditions))
      (policy ,(entity-field policy 'version))))

  (define-record-type
      (validated-proposal make-validated-proposal validated-proposal?)
    (fields
     (immutable tool validated-tool)
     (immutable schema validated-schema)
     (immutable args validated-args)
     (immutable effects validated-effects)
     (immutable footprint validated-footprint)
     (immutable containment validated-containment)
     (immutable preconditions validated-preconditions)
     (immutable adapter validated-adapter)
     (immutable decision validated-decision)
     (immutable execution-binding validated-execution-binding)
     (immutable execution-digest validated-execution-digest)))

  (define (validate-tool-proposal state session scope proposal tool schema args)
    (guard
        [condition
         (else
          `(invalid validator-error ,(condition-message condition)))]
      (require-id 'validate-tool-proposal session)
      (require-id 'validate-tool-proposal scope)
      (require-id 'validate-tool-proposal proposal)
      (ensure 'validate-tool-proposal
              (and (symbol? tool)
                   (integer? schema)
                   (positive? schema))
              "invalid tool identity")
      (let* ([proposal-entity
              (state-entity state 'proposal proposal)]
             [work
              (and
               proposal-entity
               (state-entity
                state
                'work-attempt
                (entity-field proposal-entity 'work)))]
             [route
              (and
               work
               (state-entity
                state 'route (entity-field work 'route)))]
             [policy
              (if route
                  (find-policy-version
                   state (entity-field route 'version))
                  (find-active-policy state))]
             [active-routes
              (filter
               (lambda (candidate)
                 (eq? (entity-state candidate) 'active))
               (state-entities state 'route))]
             [segment-limit
              (if route
                  (route-segment-limit route)
                  (if (null? active-routes)
                      65536
                      (apply
                       min
                       (map route-segment-limit active-routes))))]
             [validated (validate-args tool args segment-limit)])
        (if (eq? (car validated) 'invalid)
            validated
            (let* ([normalized (cadr validated)]
                   [effects (list-ref validated 2)]
                   [footprint (list-ref validated 3)]
                   [containment (list-ref validated 4)]
                   [preconditions (list-ref validated 5)]
                   [adapter (adapter-for policy tool schema)])
              (if (or
                   (not adapter)
                   (and
                    route
                    (not (memq tool (entity-field route 'tools)))))
                  `(invalid missing-adapter ,tool ,schema)
                  (let* ([decision
                          (decision-for/footprint policy tool footprint)]
                         [binding
                          (execution-binding
                           session scope proposal tool schema normalized
                           adapter effects footprint containment preconditions
                           policy)]
                         [digest
                          (domain-hash 'nom.execution.v1 binding)])
                    (make-validated-proposal
                     tool
                     schema
                     normalized
                     effects
                     footprint
                     containment
                     preconditions
                     adapter
                     decision
                     binding
                     digest))))))))

  (define (recompute-execution-digest state session scope proposal tool schema
                                      args)
    (let ([validated
           (validate-tool-proposal
            state session scope proposal tool schema args)])
      (and (validated-proposal? validated)
           (validated-execution-digest validated)))))
