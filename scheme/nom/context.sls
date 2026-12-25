(library (nom context)
  (export context-compiler-version
          pin-policy-version
          make-context-policy
          context-policy?
          context-policy-id
          context-policy-window
          context-policy-usable-input
          context-policy-fold-trigger
          context-policy-fold-limits
          make-context-node
          context-node-id
          context-path
          resolve-context-head
          context-descendants-after
          steering-after-context-head?
          protocol-closed-node?
          protocol-boundary-closed?
          append-context-payloads
          append-context-chain
          relevant-protocol-view
          compile-context-spec
          compile-static-context-spec
          context-spec?
          context-spec-lineage
          context-spec-prefix-head
          context-spec-nodes
          context-spec-pins
          context-spec-protocol
          context-spec-tools
          context-spec-stimulus
          context-spec-tail
          context-spec-token-estimate
          context-spec-logical-digest
          context-spec-prefix
          make-physical-prefix-key
          make-prefix-attribution
          make-fold-limits
          fold-limits?
          fold-limits-source-bytes
          fold-limits-candidate-bytes
          fold-limits-tail-reserve-bytes
          make-fold-retry-spec
          fold-retry-spec?
          fold-retry-spec-attempt
          fold-retry-spec-configuration-generation
          fold-retry-spec-manual-generation
          decode-fold-retry
          fold-retry-spec->datum
          select-fold-source
          fold-source?
          fold-source-lineage
          fold-source-anchor
          fold-source-nodes
          fold-source-frontier
          fold-source-head
          fold-source-digest
          fold-source-covered-pin-digest
          fold-source-limits
          fold-request-source
          fold-source-file-lists
          fold-covered-pin-view
          validate-fold-source
          activate-fold
          selection-full-history
          selection-recent
          selection-retrieval
          selection-summarized
          provenance-stale?
          cell-inconsistency
          drop-stale
          drop-error-chains
          known-selections
          route-selection-selector
          known-selections-horizon
          known-selection-requirements
          selection-requirements
          selection-requires?
          selection-requirements-horizon)
  (import (chezscheme)
          (nom base)
          (nom artifact)
          (nom domain)
          (nom store)
          (nom retrieve))

  (define context-compiler-version 1)
  (define pin-policy-version 1)

  (define-record-type context-policy-value
    (fields id window fold-numerator fold-denominator limits))

  ;; Only bytes. There were node counts here too -- `source-nodes` and
  ;; `rebase-nodes` -- and they partitioned a path's node count exactly as the
  ;; byte bounds partition its bytes, with the same requirement that the two
  ;; halves sum past the whole. Nothing enforced that, and nothing could have:
  ;; a node count is not derivable from a byte budget, because a turn may emit
  ;; arbitrarily many arbitrarily small nodes. Shipped defaults were 32 and 16,
  ;; and a live audit produced a 71-node path they cannot cover, so every fold
  ;; in that session was refused `rebase-bound-exceeded` while both byte bounds
  ;; sat at less than half their limit. Bytes are what a context window holds;
  ;; node counts were a proxy for bytes that duplicated the real bound badly.
  ;;
  ;; `covered-pins` went the same way and for the same reason, one bound later.
  ;; It capped how many pins a fold could carry across, at 128, and refused the
  ;; fold outright above that. Two things made it the node bound again. A pin
  ;; targeting `(global)` is covered by every source, so narrowing the selection
  ;; cannot reduce the count -- past the cap no source is foldable, and the
  ;; refusal is permanent rather than a bound the fold can work within. And what
  ;; it was standing in for, the bytes those pins add to a prompt, is already
  ;; bounded where it can actually be acted on: `runtime-submit!` applies a pin
  ;; to a candidate state and runs `validate-provider-capacity!` on it before it
  ;; becomes durable, so an unaffordable pin is refused at the moment someone
  ;; pins it. Covered pins are a subset of the pins that check measures, so
  ;; deleting the count leaves the bytes bounded by a strictly tighter argument.
  ;; The third bound was `rebase-bytes': the cap on the tail a rebase would
  ;; re-create on top of a landed summary. Nothing is rebased since step 5(c),
  ;; but the number was always doing a second job and keeps it: it is the tail
  ;; *reserve* -- the room the admission arithmetic makes a route keep free
  ;; beside a summary, so that a summary plus the uncovered material that
  ;; accumulates behind it still fits the usable window (`policy.sls').
  (define-record-type fold-limits-value
    (fields source-bytes candidate-bytes tail-reserve-bytes))

  (define-record-type fold-source-value
    (fields lineage anchor nodes frontier head digest covered-pin-digest
            limits))

  (define-record-type
      (fold-retry-spec raw-make-fold-retry-spec fold-retry-spec?)
    (fields attempt configuration-generation manual-generation))

  (define (make-fold-retry-spec attempt configuration manual-generation)
    (ensure 'make-fold-retry-spec
            (and (integer? attempt) (>= attempt 0))
            "fold attempt must be a nonnegative integer"
            attempt)
    (ensure 'make-fold-retry-spec
            (and (string? configuration)
                 (positive? (string-length configuration)))
            "fold configuration generation must be nonempty"
            configuration)
    (ensure 'make-fold-retry-spec
            (and (integer? manual-generation)
                 (>= manual-generation 0))
            "manual retry generation must be nonnegative"
            manual-generation)
    (raw-make-fold-retry-spec
     attempt configuration manual-generation))

  (define (parse-context-policy value)
    (guard
        [condition (else #f)]
      (match-tagged-list
       value
       [(context-policy version id window numerator denominator limits)
        (and
         (= version 1)
         (valid-id? id)
         (integer? window)
         (positive? window)
         (integer? numerator)
         (positive? numerator)
         (integer? denominator)
         (positive? denominator)
         (< numerator denominator)
         (fold-limits? limits)
         (make-context-policy-value
          id window numerator denominator limits))]
       [else #f])))

  (define (parse-fold-limits value)
    (guard
        [condition (else #f)]
      (match-tagged-list
       value
       [(fold-limits source-bytes candidate-bytes tail-reserve-bytes)
        (and
         (for-all
          (lambda (bound)
            (and (integer? bound) (positive? bound)))
          (list source-bytes candidate-bytes tail-reserve-bytes))
         (make-fold-limits-value
          source-bytes candidate-bytes tail-reserve-bytes))]
       [else #f])))

  (define (parse-fold-source value)
    (guard
        [condition (else #f)]
      (match-tagged-list
       value
       [(fold-source version lineage anchor nodes frontier head digest
                     covered-pin-digest pin-policy limits)
        (and
         (= version 1)
         (valid-id? lineage)
         (or (not anchor) (valid-id? anchor))
         (pair? nodes)
         (for-all valid-id? nodes)
         (canonical-datum? frontier)
         (valid-id? head)
         (string? digest)
         (string? covered-pin-digest)
         (= pin-policy pin-policy-version)
         (fold-limits? limits)
         (canonical-datum? value)
         (make-fold-source-value
          lineage anchor nodes frontier head digest covered-pin-digest
          limits))]
       [else #f])))

  (define (require-context-policy who value)
    (let ([parsed (parse-context-policy value)])
      (ensure who parsed "invalid context policy" value)
      parsed))

  (define (require-fold-source who value)
    (let ([parsed (parse-fold-source value)])
      (ensure who parsed "invalid fold source" value)
      parsed))

  ;; Version 2 is version 1 minus `requested-at`. The slot carried the clock
  ;; reading at request time from the runtime through the wire into an entity
  ;; field that nothing ever read -- retry pacing runs on `retry-after-ms`,
  ;; which is set where a failure is classified, from the clock at *that*
  ;; moment. A version-1 datum is refused rather than translated: the field
  ;; was never consulted, so nothing that mattered is lost in refusing it.
  (define (decode-fold-retry value)
    (guard
        [condition (else #f)]
      (match-tagged-list
       value
       [(fold-retry version attempt configuration manual-generation)
        (and
         (= version 2)
         (integer? attempt)
         (>= attempt 0)
         (string? configuration)
         (positive? (string-length configuration))
         (integer? manual-generation)
         (>= manual-generation 0)
         (make-fold-retry-spec
          attempt configuration manual-generation))]
       [else #f])))

  (define (fold-retry-spec->datum value)
    (ensure 'fold-retry-spec->datum
            (fold-retry-spec? value)
            "expected fold retry record"
            value)
    `(fold-retry
      2
      ,(fold-retry-spec-attempt value)
      ,(fold-retry-spec-configuration-generation value)
      ,(fold-retry-spec-manual-generation value)))

  (define (make-context-policy id window-tokens fold-numerator
                               fold-denominator limits)
    (require-id 'make-context-policy id)
    (ensure 'make-context-policy
            (and (integer? window-tokens) (positive? window-tokens))
            "context window must be positive"
            window-tokens)
    (ensure 'make-context-policy
            (and (integer? fold-numerator)
                 (positive? fold-numerator)
                 (integer? fold-denominator)
                 (positive? fold-denominator)
                 (< fold-numerator fold-denominator))
            "fold boundary must be a proper positive fraction"
            fold-numerator
            fold-denominator)
    (ensure 'make-context-policy
            (fold-limits? limits)
            "context policy needs valid fold limits"
            limits)
    `(context-policy
      1
      ,id
      ,window-tokens
      ,fold-numerator
      ,fold-denominator
      ,limits))

  (define (context-policy? value)
    (and (parse-context-policy value) #t))

  (define (context-policy-id value)
    (context-policy-value-id
     (require-context-policy 'context-policy-id value)))

  (define (context-policy-window value)
    (context-policy-value-window
     (require-context-policy 'context-policy-window value)))

  (define (context-policy-usable-input value output-limit)
    (let ([policy
           (require-context-policy
            'context-policy-usable-input value)])
      (ensure 'context-policy-usable-input
              (and (integer? output-limit)
                   (positive? output-limit)
                   (< output-limit
                      (context-policy-value-window policy)))
              "output limit leaves no usable input context"
              value
              output-limit)
      (- (context-policy-value-window policy) output-limit)))

  (define (context-policy-fold-trigger value output-limit)
    (let* ([policy
            (require-context-policy
             'context-policy-fold-trigger value)]
           [usable (context-policy-usable-input value output-limit)])
      (quotient
       (* usable (context-policy-value-fold-numerator policy))
       (context-policy-value-fold-denominator policy))))

  (define (context-policy-fold-limits value)
    (context-policy-value-limits
     (require-context-policy 'context-policy-fold-limits value)))

  (define allowed-segment-kinds
    '(user-message assistant-message tool-result summary verification
                   decision repository-evidence))
  (define allowed-trust
    '(user model model-summary tool verified-runtime))
  (define allowed-roles '(user assistant tool))

  (define (valid-symbol-list? values allowed)
    (and (list? values)
         (for-all (lambda (value) (memq value allowed)) values)
         (= (length values)
            (let loop ([rest values] [seen '()])
              (cond
               [(null? rest) (length seen)]
               [(memq (car rest) seen) (length seen)]
               [else (loop (cdr rest) (cons (car rest) seen))])))))

  (define (context-node-id lineage parent segment-kind artifact author trust
                           roles provenance token-estimate source)
    (string-append
     "node:"
     (domain-hash
      'nom.context-node.v1
      lineage
      parent
      segment-kind
      artifact
      author
      trust
      roles
      provenance
      token-estimate
      source)))

  (define (make-context-node lineage parent segment-kind artifact author trust
                             roles provenance token-estimate source)
    (require-id 'make-context-node lineage)
    (when parent (require-id 'make-context-node parent))
    (ensure 'make-context-node
            (memq segment-kind allowed-segment-kinds)
            "invalid context segment kind"
            segment-kind)
    (ensure 'make-context-node
            (artifact-ref? artifact)
            "context node needs a durable artifact"
            artifact)
    (ensure 'make-context-node
            (canonical-datum? author)
            "invalid context author"
            author)
    (ensure 'make-context-node
            (memq trust allowed-trust)
            "invalid context trust class"
            trust)
    (ensure 'make-context-node
            (valid-symbol-list? roles allowed-roles)
            "invalid provider roles"
            roles)
    (ensure 'make-context-node
            (and (list? provenance)
                 (for-all canonical-datum? provenance))
            "invalid context provenance"
            provenance)
    (ensure 'make-context-node
            (and (integer? token-estimate) (>= token-estimate 0))
            "invalid token estimate"
            token-estimate)
    (ensure 'make-context-node
            (canonical-datum? source)
            "invalid context source"
            source)
    (let ([id
           (context-node-id
            lineage parent segment-kind artifact author trust roles
            provenance token-estimate source)])
      (make-entity
       'context-node id 0 'committed
       `((lineage ,lineage)
         (parent ,parent)
         (segment-kind ,segment-kind)
         (artifact ,artifact)
         (author ,author)
         (trust ,trust)
         (roles ,roles)
         (provenance ,provenance)
         (token-estimate ,token-estimate)
         (source ,source)))))

  ;; Walks the parent chain from HEAD. It does NOT require every node on
  ;; that chain to carry LINEAGE.
  ;;
  ;; A lineage is a named POSITION in the node DAG, not a membership claim
  ;; over nodes. A node's `lineage' field records which frame it was written
  ;; into -- a creation stamp -- and the parent pointer is the actual
  ;; structure. Reading the stamp as membership made a frame a closed set,
  ;; which forbids the one thing first-class continuations are for: starting
  ;; a new frame at an existing point and continuing differently.
  ;;
  ;; Nothing about frames depends on the stricter reading. A delegated cell's
  ;; first node has `parent #f', so its chain terminates at its own root and
  ;; no walk reaches its caller. That was already true; it is what makes this
  ;; safe.
  (define (context-path state lineage head)
    (require-id 'context-path lineage)
    (when head (require-id 'context-path head))
    (let loop ([node-id head] [seen '()] [result '()])
      (cond
       [(not node-id) result]
       [(member node-id seen)
        (error 'context-path "cycle in context lineage" node-id)]
       [else
        (let ([node (state-entity state 'context-node node-id)])
          (ensure 'context-path node "missing context node" node-id)
          (loop
           (entity-field node 'parent)
           (cons node-id seen)
           (cons node result)))])))

  (define (resolve-context-head state lineage requested-head)
    (if (not requested-head)
        #f
        (let ([active-head
               (state-context-head state lineage)])
          (let loop ([candidate requested-head] [seen '()])
            (ensure 'resolve-context-head
                    (not (member candidate seen))
                    "context-head replacement cycle"
                    candidate)
            (let ([active-ids
                   (map
                    entity-id
                    (context-path state lineage active-head))])
              (cond
               [(member candidate active-ids) candidate]
               [(find
                 (lambda (fold)
                   (and
                    (eq? (entity-state fold) 'activated)
                    (member
                     candidate
                     (entity-field fold 'nodes))))
                 (state-entities state 'fold-request))
                =>
                (lambda (fold)
                  (loop
                   (entity-field fold 'summary-node)
                   (cons candidate seen)))]
               [else
                (error
                 'resolve-context-head
                 "context head is stale and has no active replacement"
                 candidate
                 active-head)]))))))

  (define (context-descendants-after state lineage ancestor head)
    (let ([path (context-path state lineage head)])
      (if (not ancestor)
          path
          (let loop ([rest path])
            (cond
             [(null? rest)
              (error 'context-descendants-after
                     "ancestor is not on active path"
                     ancestor
                     head)]
             [(string=? (entity-id (car rest)) ancestor) (cdr rest)]
             [else (loop (cdr rest))])))))

  (define (steering-after-context-head? state lineage head scope)
    (require-id 'steering-after-context-head? lineage)
    (when head (require-id 'steering-after-context-head? head))
    (require-id 'steering-after-context-head? scope)
    ;; A concurrent fold can replace the exact node captured by an in-flight
    ;; provider.  Steering is causal relative to the equivalent active node,
    ;; not to the stale physical ID.
    (let ([effective-head
           (and head (resolve-context-head state lineage head))])
      (exists
       (lambda (node)
         (exists
          (lambda (source-entry)
            (and
             (list? source-entry)
             (= (length source-entry) 2)
             (eq? (car source-entry) 'steering)
             (valid-id? (cadr source-entry))
             (let ([message
                    (state-entity
                     state 'message (cadr source-entry))])
               (and
                message
                (string=?
                 (entity-field message 'scope)
                 scope)))))
          (entity-field node 'source)))
       (context-descendants-after
        state
        lineage
        effective-head
        (state-context-head state lineage)))))

  (define (source-field source name)
    (and (list? source)
         (let ([entry
                (find
                 (lambda (value)
                   (and (list? value)
                        (= (length value) 2)
                        (eq? (car value) name)))
                 source)])
           (and entry (cadr entry)))))

  (define (protocol-closed-node? node)
    (and (entity? node)
         (eq? (entity-kind node) 'context-node)
         (eq? (source-field (entity-field node 'source) 'protocol-closed)
              #t)))

  ;; Closure is an ownership-scoped CPS certificate embedded in the immutable
  ;; node. Terminality is monotonic for both kinds named below, so validating
  ;; the captured revision is constant-time and remains sound even when an
  ;; unrelated cell is still waiting. `(root)` exists only for protocol-free
  ;; imported/history nodes.
  (define (protocol-boundary-closed? state node)
    (and
     (protocol-closed-node? node)
     (let ([certificate
            (source-field
             (entity-field node 'source)
             'closure-certificate)])
       (cond
        [(equal? certificate '(root))
         (not
          (exists
           (lambda (entity)
             (and
              (active-protocol-entity? entity)
              (not (eq? (entity-kind entity) 'scope))))
           (state-entities state)))]
        [(and
          (list? certificate)
          (= (length certificate) 6)
          (eq? (car certificate) 'request)
          (valid-id? (cadr certificate))
          (valid-id? (caddr certificate))
          (symbol? (list-ref certificate 3))
          (integer? (list-ref certificate 4))
          (string? (list-ref certificate 5)))
         (let ([request
                (state-entity
                 state 'work-request (cadr certificate))])
           (and
            request
            (string=?
             (entity-field request 'scope)
             (caddr certificate))
            (eq? (entity-state request)
                 (list-ref certificate 3))
            (= (entity-revision request)
               (list-ref certificate 4))
            (string=?
             (domain-hash
              'nom.request-terminal.v1
              (entity-field request 'terminal-reason))
             (list-ref certificate 5))
            (memq
             (entity-state request)
             '(completed failed cancelled))))]
        ;; A turn's last tool result. THEORY.md 10.5 defines closure as not
        ;; splitting an atomic accepted transition -- a proposal from its
        ;; resolution, an effect preparation from its terminal record -- and
        ;; says in as many words that active attempts, awaits and in-doubt
        ;; effects "do not sit inside a foldable segment waiting for a future
        ;; node", because they are carried by the ActiveProtocolProjection
        ;; instead. Requiring the whole work-request to be terminal is the
        ;; stronger reading that section calls misleading, and it is what the
        ;; code did: the only node ever created closed was the verification
        ;; node at the end of a request, so every checkpoint inside a live
        ;; request was blocked by that request -- the exact outcome 10.5
        ;; forbids when it says one unresolved protocol must not permanently
        ;; block every later checkpoint.
        ;;
        ;; The effect certificate is the narrower condition, and it keeps
        ;; what made the request one cheap: effect terminality is monotonic
        ;; too, so validating the captured revision is still constant-time.
        ;; The node is only minted closed when its turn has no further
        ;; pending calls, so a multi-call turn is never split from the
        ;; results that belong to it.
        [(and
          (list? certificate)
          (= (length certificate) 5)
          (eq? (car certificate) 'effect)
          (valid-id? (cadr certificate))
          (valid-id? (caddr certificate))
          (symbol? (list-ref certificate 3))
          (integer? (list-ref certificate 4)))
         (let ([effect
                (state-entity
                 state 'effect-attempt (cadr certificate))])
           (and
            effect
            (string=?
             (entity-field effect 'scope)
             (caddr certificate))
            (eq? (entity-state effect)
                 (list-ref certificate 3))
            (= (entity-revision effect)
               (list-ref certificate 4))
            (not (active-protocol-entity? effect))))]
        [else #f]))))

  ;; A node's parent and its frame's head are the same thing in every frame
  ;; but one: the frame a fork opens does not exist yet, so its head is #f
  ;; while its first node hangs off the fork point. PARENT names that parent.
  ;; The compare-and-swap always expects the head the state holds -- #f for
  ;; the fork's fresh frame -- because that is what `apply-event' compares
  ;; against.
  ;;
  ;; `case-lambda` rather than a rest argument: the expander then refuses a
  ;; fifth argument, where `. maybe-parent` would have taken one and ignored
  ;; it.
  ;;
  ;; The check below was `(equal? (entity-field node 'parent) parent)`, which
  ;; the only caller that can get it wrong satisfies by construction -- it
  ;; builds the node from the same `parent` it then passes here, so the
  ;; assertion read `parent == parent`. What the layer actually owes is the
  ;; invariant the 3-arg branch used to carry and the 4-arg branch dropped: a
  ;; frame that HAS a head may only be appended to at that head, and a frame
  ;; that does not may begin at any node that exists. A fork is the second
  ;; case; everything else is the first.
  (define append-context-payloads
    (case-lambda
     [(state lineage node)
      (append-context-payloads
       state lineage node (state-context-head state lineage))]
     [(state lineage node parent)
      (ensure 'append-context-payloads
              (and (entity? node)
                   (eq? (entity-kind node) 'context-node)
                   (string=? (entity-field node 'lineage) lineage))
              "invalid context node"
              node)
      (ensure 'append-context-payloads
              (equal? (entity-field node 'parent) parent)
              "context node parent is not the parent it is appended at"
              (entity-field node 'parent)
              parent)
      (let ([head (state-context-head state lineage)])
        (if head
            (ensure 'append-context-payloads
                    (equal? parent head)
                    "a frame may only be appended to at its head"
                    parent
                    head)
            (ensure 'append-context-payloads
                    (or (not parent)
                        (and (state-entity state 'context-node parent) #t))
                    "a frame may only begin at a node that exists"
                    parent))
        `((entity-created ,node)
          (context-head-changed ,lineage ,head ,(entity-id node))))]))

  ;; Several nodes appended in one transition, each parented on the last.
  ;;
  ;; `append-context-payloads' takes the head from the state, which is the
  ;; head before the transition -- correct for one node and wrong for the
  ;; second, whose parent is the first. The caller supplies nodes already
  ;; chained (node 2's parent is node 1's id) and this emits the
  ;; compare-and-swap sequence that walks the head along them, which is
  ;; exactly what `apply-event' validates one step at a time.
  (define (append-context-chain state lineage nodes)
    (let loop ([rest nodes]
               [head (state-context-head state lineage)]
               [events '()])
      (if (null? rest)
          (reverse events)
          (let ([node (car rest)])
            (ensure 'append-context-chain
                    (and (entity? node)
                         (eq? (entity-kind node) 'context-node)
                         (string=? (entity-field node 'lineage) lineage))
                    "invalid context node"
                    node)
            (ensure 'append-context-chain
                    (equal? (entity-field node 'parent) head)
                    "context node parent is not the running head"
                    (entity-field node 'parent)
                    head)
            (loop
             (cdr rest)
             (entity-id node)
             (cons
              `(context-head-changed
                ,lineage ,head ,(entity-id node))
              (cons `(entity-created ,node) events)))))))

  (define (request-scope state request-id)
    (let ([request (state-entity state 'work-request request-id)])
      (and request (entity-field request 'scope))))

  (define (attempt-scope state attempt-id)
    (let ([attempt (state-entity state 'work-attempt attempt-id)])
      (and attempt (entity-field attempt 'scope))))

  (define (entity-scope state entity)
    (case (entity-kind entity)
      [(scope) (entity-id entity)]
      [(verification)
       (request-scope state (entity-field entity 'request))]
      [(workflow-cont)
       (attempt-scope state (entity-field entity 'attempt))]
      [else
       (let ([entry (assq 'scope (entity-fields entity))])
         (and entry (cadr entry)))]))

  (define (relevant-protocol-view state scope)
    (require-id 'relevant-protocol-view scope)
    `(relevant-protocol-view
      ,context-compiler-version
      ,scope
      ,(map
        (lambda (entity)
          `(,(entity-kind entity)
            ,(entity-id entity)
            ,(entity-revision entity)
            ,(entity-state entity)
            ,(entity-fields entity)))
        (filter
         (lambda (entity)
           (and (active-protocol-entity? entity)
                (let ([owner-scope (entity-scope state entity)])
                  (and owner-scope (string=? owner-scope scope)))))
         (state-entities state)))))

  (define (active-pins state scope)
    (filter
     (lambda (pin)
       (and (eq? (entity-state pin) 'active)
            (let ([target (entity-field pin 'target)])
              (or
               (and (pair? target)
                    (eq? (car target) 'global))
               (and (pair? target)
                    (>= (length target) 2)
                    (string? (cadr target)))))
            ;; Pins are currently session-wide. Scope-specific pin policy can
            ;; be added as a new explicit target variant without changing the
            ;; fold operation.
            #t))
     (state-entities state 'pin)))

  (define (pin-view state scope)
    `(pin-view
      ,pin-policy-version
      ,(map
        (lambda (pin)
          `(,(entity-id pin)
            ,(entity-field pin 'target)
            ,(entity-field pin 'value-artifact)
            ,(entity-field pin 'policy-revision)))
        (active-pins state scope))))

  ;; A context-spec is read positionally in three files, and every one of
  ;; those readers is a hand-counted index into a list whose length is about
  ;; to change. Naming the positions here, and giving every field a reader,
  ;; is what makes adding a field a local edit instead of an audit: nothing
  ;; outside this block counts, so nothing outside this block can miscount.
  ;; The `fields' constant is the arity `context-spec?' enforces, so the two
  ;; cannot drift apart.
  (define context-spec-index-version 1)
  (define context-spec-index-lineage 2)
  (define context-spec-index-prefix-head 3)
  (define context-spec-index-nodes 4)
  (define context-spec-index-pins 5)
  (define context-spec-index-protocol 6)
  (define context-spec-index-tools 7)
  (define context-spec-index-stimulus 8)
  (define context-spec-index-tail 9)
  (define context-spec-index-token-estimate 10)
  (define context-spec-index-digest 11)
  (define context-spec-fields 12)

  (define (context-spec? value)
    (and (list? value)
         (= (length value) context-spec-fields)
         (eq? (car value) 'context-spec)
         (= (list-ref value context-spec-index-version)
            context-compiler-version)
         (valid-id? (list-ref value context-spec-index-lineage))
         (or (not (list-ref value context-spec-index-prefix-head))
             (valid-id? (list-ref value context-spec-index-prefix-head)))
         (list? (list-ref value context-spec-index-nodes))
         (canonical-datum? value)))

  ;; Every field gets a reader, so no caller indexes. Each validates the
  ;; whole spec first: a malformed spec must be refused at the read rather
  ;; than yield a neighbouring field.
  (define (context-spec-reader who index)
    (lambda (value)
      (ensure who
              (context-spec? value)
              "invalid context specification"
              value)
      (list-ref value index)))

  (define context-spec-lineage
    (context-spec-reader 'context-spec-lineage context-spec-index-lineage))
  (define context-spec-prefix-head
    (context-spec-reader 'context-spec-prefix-head
                         context-spec-index-prefix-head))
  (define context-spec-nodes
    (context-spec-reader 'context-spec-nodes context-spec-index-nodes))
  (define context-spec-pins
    (context-spec-reader 'context-spec-pins context-spec-index-pins))
  (define context-spec-protocol
    (context-spec-reader 'context-spec-protocol context-spec-index-protocol))
  (define context-spec-tools
    (context-spec-reader 'context-spec-tools context-spec-index-tools))
  (define context-spec-stimulus
    (context-spec-reader 'context-spec-stimulus context-spec-index-stimulus))
  (define context-spec-tail
    (context-spec-reader 'context-spec-tail context-spec-index-tail))
  (define context-spec-token-estimate
    (context-spec-reader 'context-spec-token-estimate
                         context-spec-index-token-estimate))
  (define context-spec-logical-digest
    (context-spec-reader 'context-spec-logical-digest
                         context-spec-index-digest))

  (define (context-spec-prefix value)
    (ensure 'context-spec-prefix
            (context-spec? value)
            "invalid context specification"
            value)
    `(stable-prefix
      ,context-compiler-version
      ,(list-ref value context-spec-index-lineage)
      ,(list-ref value context-spec-index-prefix-head)
      ,(list-ref value context-spec-index-nodes)))

  (define (artifact-token-estimate reference)
    (if (artifact-ref? reference)
        ;; Without an adapter-supplied exact tokenizer, one UTF-8 byte per
        ;; token is a safe upper bound. Bytes/4 is only an average and cannot
        ;; enforce a hard context or budget limit.
        (artifact-ref-length reference)
        0))

  ;; Selection functions: a selection chooses the stable node path. The default
  ;; is the full uncompacted lineage; recent and retrieval are the first
  ;; alternatives. Signature: (store state lineage head stimulus-artifact).
  ;; The lineage as the store holds it, uncompacted -- and after step 5(c) that
  ;; is genuinely every node, because an append leaves the nodes a summary
  ;; covers exactly where they are. Before (c) the rebase took them off the
  ;; path, so this rendered the compacted history and was byte-identical to
  ;; `selection-summarized'. It is not any more, and that is the intended
  ;; divergence: this selection is the unbounded baseline `capacity-tests'
  ;; measures against, and a summary does not relieve it.
  ;;
  ;; What keeps that honest rather than silent is that the room check reads the
  ;; route's own selection (`context-path-bytes' in `reducer.sls'), so a route
  ;; naming this one is refused `context-exhausted' on the bytes it actually
  ;; renders rather than on a compacted figure no prompt of its ever carries.
  (define (selection-full-history store state lineage head stimulus-artifact)
    (context-path state lineage head))

  ;; Named constants, not yet derived from a route window (that is step 3, the
  ;; route configuration field). Unused in production until then.
  (define selection-recent-window 16)
  (define selection-retrieval-k 8)

  (define (selection-recent store state lineage head stimulus-artifact)
    (let* ([path (context-path state lineage head)]
           [len (length path)])
      (if (<= len selection-recent-window)
          path
          (list-tail path (- len selection-recent-window)))))

  ;; `selection-summarized' renders every summary node in the lineage together
  ;; with every node no summary has already absorbed.
  ;;
  ;; The rule is: **drop a node when some summary node in the path names it in
  ;; its `provenance'; keep everything else.** A summary node records what it
  ;; was made from -- `activate-fold' passes `fold-source-nodes' as the
  ;; provenance -- so coverage is a fact the node carries, not a fact about
  ;; where it sits.
  ;;
  ;; This was position-based until A3 step 5(b): "drop every non-summary node
  ;; that precedes the newest summary node". That rule is correct only while
  ;; the fold pre-pass exists, and it is correct there for a reason that does
  ;; not survive the pre-pass being deleted. `activate-fold' *rebases*: it
  ;; parents the summary at the source anchor and re-parents the post-source
  ;; tail onto the summary, so a covered node is off the path entirely and
  ;; every summary leads. Position is a proxy for coverage, and the rebase is
  ;; what keeps the proxy true.
  ;;
  ;; Step 5 replaces the pre-pass with a one-shot summary effect, which
  ;; appends its summary node at the head like any other node and rebases
  ;; nothing. Then a summary generated over nodes 1-5 lands after nodes 6-8
  ;; that arrived while it was generating, and the position rule drops 1-8 --
  ;; discarding three nodes the summary never read. That is silent context
  ;; loss of exactly the kind step 5(a) was corrected to avoid, and it would
  ;; have arrived with the deletion rather than with this definition.
  ;;
  ;; Reading the recorded coverage is byte-identical today for the same reason
  ;; the position rule was: the rebase already removed every covered node from
  ;; the path, so nothing matches and nothing is dropped. `context-tests`
  ;; asserts the equality on both fold-produced shapes, and asserts the
  ;; divergence on the append-at-head shape the effect will produce.
  (define (summary-covered-ids path)
    (let ([covered (make-hashtable string-hash string=?)])
      (for-each
       (lambda (node)
         (when (eq? (entity-field node 'segment-kind) 'summary)
           (for-each
            (lambda (datum)
              ;; A provenance list is canonical datums, not necessarily ids.
              ;; Only a string can name a node; anything else cannot match an
              ;; entity id and is not coverage this selection can read.
              (when (string? datum)
                (hashtable-set! covered datum #t)))
            (entity-field node 'provenance))))
       path)
      covered))

  (define (drop-covered path)
    (let ([covered (summary-covered-ids path)])
      (if (zero? (hashtable-size covered))
          path
          (filter
           (lambda (node)
             (not (hashtable-ref covered (entity-id node) #f)))
           path))))

  (define (selection-summarized store state lineage head stimulus-artifact)
    (drop-covered (context-path state lineage head)))

  (define (node-text store node)
    (let ([artifact (entity-field node 'artifact)])
      (if (artifact-ref? artifact)
          (guard [condition (else "")]
            (utf8->text (read-artifact store artifact)))
          "")))

  (define (retrieve-top-nodes store stimulus-artifact nodes k)
    (let* ([stimulus-text
            (guard [condition (else "")]
              (utf8->text (read-artifact store stimulus-artifact)))]
           [stimulus-vector (embed-text stimulus-text)]
           [scored
            (map
             (lambda (node)
               (cons
                (cosine-similarity
                 stimulus-vector
                 (embed-text (node-text store node)))
                node))
             nodes)]
           [sorted
            (list-sort
             (lambda (a b)
               (let ([sa (car a)] [sb (car b)])
                 (if (= sa sb)
                     (string<?
                      (entity-id (cdr a))
                      (entity-id (cdr b)))
                     (> sa sb))))
             scored)])
      (map cdr (list-head sorted (min k (length sorted))))))

  (define (selection-retrieval store state lineage head stimulus-artifact)
    (let ([path (context-path state lineage head)])
      (if (and stimulus-artifact (pair? path))
          ;; Rank the top-K by similarity, then re-sort into lineage order so
          ;; the node-view stays chronological. compile-context-spec treats the
          ;; last element of the view as the newest node for the stimulus
          ;; split; a similarity-ordered view would scramble provenance and
          ;; double-render the stimulus.
          (let ([ids
                 (map entity-id
                      (retrieve-top-nodes
                       store stimulus-artifact path selection-retrieval-k))])
            (filter (lambda (node) (member (entity-id node) ids)) path))
          (selection-recent store state lineage head stimulus-artifact))))

  ;; The selection symbols a route may name. `selection-summarized` is the
  ;; default. It is its own function now rather than an alias of
  ;; `selection-full-history`, and while the fold pre-pass exists the two still
  ;; render byte-identically -- because the reducer has already compacted the
  ;; lineage before selection runs, so every summary node leads the path and
  ;; the rule has nothing to drop. `context-tests` asserts that equality on the
  ;; stacked-summary shape rather than asserting the aliasing, which is what
  ;; makes deleting the pre-pass a change to one definition.
  ;; See backbone/PROMPT_PROJECTION.md.
  (define known-selections
    '(selection-full-history selection-recent selection-retrieval
                             selection-summarized))

  ;; A closed vocabulary, and therefore one that must publish its own horizon
  ;; (ARCHITECTURE.md 2a). Bennett's remark on the Apperception Engine has a
  ;; second half that is easy to miss: a tailored vocabulary generalises well
  ;; "but only for the subset of possible tasks that the vocabulary is able to
  ;; describe in this way (anything else will not be able to be represented as a
  ;; universally quantified rule, and so will not be represented at all)."
  ;;
  ;; A route whose right prompt is not one of these four is not served badly. It
  ;; is unrepresentable, and nothing in nom will say so. Writing the deletion
  ;; down is what turns it from a blind spot into a decision on the record.
  (define known-selections-horizon
    (string-append
     "known-selections fixes the prompt to a function of one lineage, one "
     "stimulus and one store, chosen from four shapes. Four classes of "
     "selection are therefore inexpressible. (1) Selections over more than one "
     "lineage -- an ensemble, a second opinion, a comparison against a "
     "sibling branch -- because the signature takes a single lineage and "
     "ASSUMPTIONS.md A5 keeps history linear. (2) Selections that depend on "
     "anything outside the store: the wall clock, the workspace as it stands "
     "now, a remote index. The signature is deliberately pure so that replay "
     "reproduces the prompt, and that purity is exactly what forbids them. "
     "(3) Selections that are learned or adaptive -- a policy that reweights "
     "on what worked -- because a selection is a symbol resolved to a fixed "
     "procedure, with no place to carry state between compilations. "
     "(4) Selections that revise rather than supersede: none of the four can "
     "render a node as retracted, because the store can append a correction "
     "but cannot withdraw the original. Meta-Harness searches precisely this "
     "space and finds its wins in (3); nom cannot express its answers."))

  ;; --- selection requirements (coeffects) ----------------------------------
  ;;
  ;; Cordis, the plugin kernel under DeepSeek Harness, formalises a component
  ;; as a pair: a coeffect specification and an effect function, ACTIVE only
  ;; when `sigma |= d' -- every key the component declares is present in the
  ;; environment. nom already had the effect half of that (a selection is a
  ;; procedure) and not the coeffect half, so a selection's needs lived in the
  ;; head of whoever configured the route.
  ;;
  ;; Two of them were load-bearing and undeclared:
  ;;
  ;;   - `selection-retrieval' reads artifact bodies to rank nodes. Given no
  ;;     store, `node-text' guards the read and yields "", so every node embeds
  ;;     identically, every similarity ties, and the tie-break by entity id
  ;;     decides the prompt. The result is K nodes in *hash order* -- not the
  ;;     most similar, not the most recent, and quietly missing the newest node
  ;;     that `compile-context-spec' needs for its stimulus split. The
  ;;     fall-through to `selection-recent' does not cover this: it triggers on
  ;;     an absent stimulus or an empty path, never on an absent store.
  ;;
  ;;   - `selection-summarized' needs its route's context policy to satisfy the
  ;;     summary/split arithmetic. `validate-provider-capacity!' checked that
  ;;     for *every* route, including routes that will never summarise -- which
  ;;     is BONE-18's refusal applied to configurations that cannot suffer it,
  ;;     and a harness more specific than necessary.
  ;;
  ;; Declaring the needs turns both into one discipline: a selection is
  ;; admissible where its requirements are satisfied, and nowhere else.
  (define known-selection-requirements '(stimulus-store summary-capacity))
  ;; The horizon below numbers three classes over a two-symbol vocabulary:
  ;; the classes enumerate INEXPRESSIBLE NEEDS, not admitted symbols, so
  ;; that count is honest rather than padded.

  ;; `summary-capacity` is **this selection is bounded by the summaries it
  ;; renders**, and it is dischargeable from both ends: at admission the route
  ;; must afford the arithmetic (a summary plus the tail it leaves room for
  ;; fits the usable window -- `validate-provider-capacity!`), and at runtime
  ;; the scheduler owes the selection a fold when it crosses the trigger
  ;; (`pending-fold-pressure` folds only for routes that declare this).
  ;;
  ;; The declaration has changed sides twice, and each move tracked what a
  ;; summary actually did to the render. Under the rebase a covered node left
  ;; the stored path, so *every* unbounded selection rendered the compacted
  ;; history and the fold bounded all of them; `selection-full-history` not
  ;; declaring the requirement was then a real defect -- a route byte-identical
  ;; to a refused `selection-summarized` route was admitted with fold bounds
  ;; under which no legal split exists, crossed the trigger, and wedged on
  ;; `no-protocol-closed-source` permanently.
  ;;
  ;; Step 5(c) appends instead, and the sides part company for real:
  ;; `selection-summarized` drops what a summary covers, so a fold shrinks its
  ;; view and the requirement is dischargeable; `selection-full-history`
  ;; renders the covered nodes *and* the summary, so a fold makes its render
  ;; strictly larger and no summary can discharge what the old declaration
  ;; promised. Keeping the declaration would spend provider round trips on
  ;; summaries that relieve nothing (observed: `architecture-tests`' unbounded
  ;; scenario before this change) while admission refuses the route for
  ;; arithmetic that buys it nothing. A route naming an undeclared selection
  ;; runs unbounded on purpose and is stopped where that is true: the room
  ;; check refuses it `context-exhausted` against the bytes its own selection
  ;; renders. The wedge cannot recur, because the scheduler no longer folds
  ;; for it at all.
  (define selection-requirement-table
    '((selection-full-history)
      (selection-recent)
      (selection-retrieval stimulus-store)
      (selection-summarized summary-capacity)))

  (define (selection-requirements symbol)
    (ensure 'selection-requirements
            (memq symbol known-selections)
            "unknown context selection"
            symbol)
    (let ([entry (assq symbol selection-requirement-table)])
      (ensure 'selection-requirements
              entry
              "selection is known but declares no requirements"
              symbol)
      (cdr entry)))

  (define (selection-requires? symbol requirement)
    (ensure 'selection-requires?
            (memq requirement known-selection-requirements)
            "unknown selection requirement"
            requirement)
    (and (memq requirement (selection-requirements symbol)) #t))

  ;; Where each requirement is discharged. They are not discharged in the same
  ;; place because they are not the same kind of fact: whether a store is at
  ;; hand is known only when a prompt is actually being compiled, and whether a
  ;; context policy can afford a summary is known as soon as the route exists
  ;; and is worth refusing long before a prompt is wanted. Cordis would notify
  ;; a component on either transition; nom checks each where it can be known,
  ;; and `selection-requirements-horizon' records that the gap between the two
  ;; checks is where a withdrawal goes unseen.
  (define selection-requirements-horizon
    (string-append
     "known-selection-requirements fixes what a selection may declare a need "
     "for, and therefore what a misconfiguration can be caught as. Three "
     "classes of need are inexpressible. (1) Needs that are quantities rather "
     "than presence: `stimulus-store' asks whether a store is there, not "
     "whether it holds the artifacts this lineage refers to, and "
     "`summary-capacity' is a fixed arithmetic rather than a bound a "
     "selection states for itself. A selection that needs a window of at "
     "least N nodes cannot say so. (2) Needs on anything outside the route "
     "and the store -- a running index, a warm cache, a reachable peer -- "
     "because satisfaction is evaluated where the prompt is compiled and "
     "nothing there consults the world. (3) Needs that change over a "
     "session's life. Cordis classifies a transition as activating or "
     "deactivating and notifies the component; here satisfaction is checked "
     "when a route is validated and again when a prompt is compiled, and "
     "between those two points a withdrawal is invisible. nom keeps its own "
     "durable inverse instead of Cordis's in-process one, so what is missing "
     "is the notification, not the ability to undo."))

  (define (route-selection-selector symbol)
    (ensure 'route-selection-selector
            (memq symbol known-selections)
            "unknown context selection"
            symbol)
    (cond
     [(eq? symbol 'selection-recent) selection-recent]
     [(eq? symbol 'selection-retrieval) selection-retrieval]
     [(eq? symbol 'selection-summarized) selection-summarized]
     [(eq? symbol 'selection-full-history) selection-full-history]
     [else
      (error 'route-selection-selector
             "selection is known but has no selector"
             symbol)]))

  ;; `selection` is the seam ASSUMPTIONS.md A3 widens: how the stable node
  ;; path is chosen. The route's `selection` field names the default;
  ;; a later step passes selection-recent, selection-retrieval, or
  ;; selection-summarized. See backbone/PROMPT_PROJECTION.md.

  ;; Cascade invalidation: a node whose authoring attempt has reached a
  ;; terminal-negative state carries evidence from a decision that went wrong.
  ;; The compiler filters such nodes so the model never sees them as current.
  ;;
  ;; The link read here is `author`, the tagged reference every node already
  ;; carries (`(provider-attempt id)` / `(effect-attempt id)`); provenance is
  ;; a free-form citation list and cannot be trusted for kind dispatch --
  ;; attempt ids are bare digests in live sessions, so prefix-sniffing them
  ;; matches nothing. The negative sets follow domain.sls's legal transitions:
  ;; provider-attempt terminates negatively as lost/failed/cancelled;
  ;; effect-attract as aborted-before-start (in-doubt is unresolved, not
  ;; terminal, so its nodes stay until reconciliation decides).
  ;;
  ;; The second link is the author's environment. A node authored by a cell
  ;; whose premise set holds a retracted assumption was reasoned from
  ;; something the session no longer believes, so it is stale for the same
  ;; reason a node from a failed attempt is: the model must not read it as
  ;; current. The link is a tagged field -- the cell's `environment' -- for
  ;; the reason the first link gives. research/ASSUMPTION-AUTHORITY.md section 4.
  (define provider-attempt-negative-states
    '(lost failed cancelled-before-start cancelled-after-start))

  ;; The assumptions an environment holds, walking the parent chain: an
  ;; environment stores only what it adds to its parent, and the root adds
  ;; nothing. research/ASSUMPTION-AUTHORITY.md section 3.
  (define (environment-assumptions state environment-id)
    (let loop ([id environment-id] [seen '()] [acc '()])
      (if (or (not id) (memq id seen))
          acc
          (let ([environment (state-entity state 'environment id)])
            (if (not environment)
                acc
                (loop (entity-field environment 'parent)
                      (cons id seen)
                      (append (entity-field environment 'assumptions) acc)))))))

  ;; The retracted assumption that leaves a cell with no consistent basis for
  ;; new work, with the environment that holds it, or #f when every premise
  ;; the cell rests on still stands.
  (define (cell-inconsistency state work-id)
    (let* ([cell (state-entity state 'work-attempt work-id)]
           [environment-id (and cell (entity-field cell 'environment))])
      (and
       environment-id
       (let ([retracted
              (find
               (lambda (id)
                 (let ([assumption (state-entity state 'assumption id)])
                   (and assumption
                        (eq? (entity-state assumption) 'retracted)
                        id)))
               (environment-assumptions state environment-id))])
         (and retracted (list retracted environment-id))))))

  ;; The work-attempt that authored a node, or #f. A provider-attempt from a
  ;; work turn belongs to the cell named by its consumer-id; a join-return node
  ;; belongs to the caller that opened the join; a fold generation is not a
  ;; cell and authors nothing a premise can taint (section 8 defers walking a
  ;; summary's provenance).
  (define (node-authoring-cell state node)
    (match-tagged-list
     (entity-field node 'author)
     [(provider-attempt id)
      (let ([attempt (state-entity state 'provider-attempt id)])
        (and attempt
             (eq? (entity-field attempt 'consumer-kind) 'work-turn)
             (entity-field attempt 'consumer-id)))]
     [(effect-attempt id)
      (let ([effect (state-entity state 'effect-attempt id)])
        (and effect (entity-field effect 'work)))]
     [(join id)
      (let ([join (state-entity state 'join id)])
        (and join (entity-field join 'parent-attempt)))]
     [else #f]))

  (define (provenance-stale? state node)
    (or
     (match-tagged-list
      (entity-field node 'author)
      [(provider-attempt id)
       (let ([attempt (state-entity state 'provider-attempt id)])
         (and attempt
              (memq (entity-state attempt)
                    provider-attempt-negative-states)
              #t))]
      [(effect-attempt id)
       (let ([effect (state-entity state 'effect-attempt id)])
         (and effect
              (eq? (entity-state effect) 'aborted-before-start)
              #t))]
      [else #f])
     (let ([cell-id (node-authoring-cell state node)])
       (and cell-id
            (cell-inconsistency state cell-id)
            #t))))

  ;; Filter stale nodes from a path, preserving lineage order.
  (define (drop-stale nodes state)
    (filter (lambda (node) (not (provenance-stale? state node))) nodes))

  ;; --- error mending -------------------------------------------------------

  ;; A receipt whose outcome did not land on succeeded poisons everything that
  ;; reasoning over it would produce, including the model's own reply to it.
  ;; Classification reads the outcome rather than the entity state, because a
  ;; reconciled effect settles as `reconciled' with a perfectly healthy
  ;; `(succeeded ...)' outcome -- dropping that receipt would delete real work.
  (define (tool-result-errored? state node)
    (match-tagged-list
     (entity-field node 'author)
     [(effect-attempt id)
      (let ([effect (state-entity state 'effect-attempt id)])
        (and effect
             (let ([o (entity-field effect 'outcome)])
               (not (and (pair? o) (eq? (car o) 'succeeded))))))]
     [else #f]))

  (define (drop-error-chains nodes state)
    (let loop ((rest nodes) (prev-err #f) (acc '()))
      (cond
       ((null? rest) (reverse acc))
       (else
        (let* ((node (car rest))
               (kind (entity-field node 'segment-kind)))
          (cond
           ((and (eq? kind 'tool-result)
                 (tool-result-errored? state node))
            (loop (cdr rest) #t acc))
           ((and prev-err (eq? kind 'assistant-message))
            (loop (cdr rest) #t acc))
           (else
            (loop (cdr rest) #f (cons node acc)))))))))

  (define (compile-context-spec store state lineage head scope route
                                stimulus-artifact local-tail
                                . maybe-selection)
    (ensure 'compile-context-spec
            (and (entity? route)
                 (eq? (entity-kind route) 'route)
                 (memq (entity-state route) '(active superseded)))
            "invalid owned route revision"
            route)
    (ensure 'compile-context-spec
            (or
             (not stimulus-artifact)
             (artifact-ref? stimulus-artifact))
            "stimulus must be a durable artifact or absent"
            stimulus-artifact)
    (ensure 'compile-context-spec
            (and (list? local-tail)
                 (for-all canonical-datum? local-tail))
            "local tail must contain canonical context segments"
            local-tail)
    (let* ([selection-symbol
            (and (not (pair? maybe-selection))
                 (entity-field route 'selection))]
           ;; `sigma |= d' at the one point where the store's presence is a
           ;; fact. A selection that ranks nodes by reading them cannot rank
           ;; anything without a store, and the failure is silent rather than
           ;; loud: reads are guarded, every node embeds to the empty string,
           ;; every similarity ties, and the tie-break by entity id picks K
           ;; nodes in hash order. That view is neither similar nor recent, and
           ;; it can omit the newest node that the stimulus split below needs.
           ;; Refusing is the whole value of declaring the requirement.
           ;;
           ;; An explicitly passed selection is exempt, because a procedure
           ;; carries no symbol and so declares nothing. That is the seam's
           ;; own horizon: requirements bind to configuration, not to callers.
           [_ (when (and selection-symbol
                         (selection-requires? selection-symbol 'stimulus-store))
                (ensure 'compile-context-spec
                        (store? store)
                        "selection requires a store to rank nodes"
                        selection-symbol
                        (entity-id route)))]
           [selection
            (if (pair? maybe-selection)
                (car maybe-selection)
                (route-selection-selector (entity-field route 'selection)))]
           [_ (ensure 'compile-context-spec
                      (procedure? selection)
                      "selection must be a procedure (store state lineage head stimulus-artifact -> node path)"
                      selection)]
           [full-path
            (drop-stale
             (drop-error-chains
              (selection store state lineage head stimulus-artifact)
              state)
             state)]
           ;; A continuation commonly commits its newest context node before
           ;; scheduling compilation. When that node is the invocation
           ;; stimulus, keep it in the dynamic suffix and end the cacheable
           ;; prefix at its parent. This preserves provenance without rendering
           ;; the same bytes twice.
           [reversed-path (reverse full-path)]
           [stimulus-node
            (and
             stimulus-artifact
             (pair? reversed-path)
             (let ([candidate (car reversed-path)])
               (and
                (equal?
                 (entity-field candidate 'artifact)
                 stimulus-artifact)
                candidate)))]
           [path
            (if stimulus-node
                (reverse (cdr reversed-path))
                full-path)]
           [prefix-head
            (if stimulus-node
                (entity-field stimulus-node 'parent)
                head)]
           [stimulus-view
            (and
             stimulus-artifact
             (if stimulus-node
                 `(context-segment
                   ,(entity-id stimulus-node)
                   ,(entity-field stimulus-node 'segment-kind)
                   ,(entity-field stimulus-node 'artifact)
                   ,(entity-field stimulus-node 'author)
                   ,(entity-field stimulus-node 'trust)
                   ,(entity-field stimulus-node 'roles)
                   ,(entity-field stimulus-node 'provenance))
                 stimulus-artifact))]
           [node-view
            (map
             (lambda (node)
               `(context-segment
                 ,(entity-id node)
                 ,(entity-field node 'segment-kind)
                 ,(entity-field node 'artifact)
                 ,(entity-field node 'author)
                 ,(entity-field node 'trust)
                 ,(entity-field node 'roles)
                 ,(entity-field node 'provenance)))
             path)]
           [pins (pin-view state scope)]
           [protocol (relevant-protocol-view state scope)]
           [tools (entity-field route 'tools)]
           [token-estimate
            (+ (apply + 0
                      (map
                       (lambda (node)
                         (entity-field node 'token-estimate))
                       path))
               (artifact-token-estimate stimulus-artifact)
               (apply + 0
                      (map
                       (lambda (value)
                         (if (artifact-ref? value)
                             (artifact-token-estimate value)
                             (bytevector-length
                              (canonical-bytes value))))
                       local-tail))
               (bytevector-length
                (canonical-bytes `(,pins ,protocol ,tools))))]
           [preimage
            `(context-spec
              ,context-compiler-version
              ,lineage
              ,prefix-head
              ,node-view
              ,pins
              ,protocol
              ,tools
              ,stimulus-view
              ,local-tail
              ,token-estimate)]
           [digest (domain-hash 'nom.logical-context.v1 preimage)])
      `(,@preimage ,digest)))

  ;; Exact nonfoldable probe used before initialization and pin mutation. It
  ;; deliberately excludes history and transient protocol state while keeping
  ;; INIT (added by the provider compiler), active pins, route tools, and every
  ;; serialization wrapper. If this probe cannot fit below the fold boundary,
  ;; no amount of onion folding can make the route usable.
  (define (compile-static-context-spec state lineage scope route)
    (require-id 'compile-static-context-spec lineage)
    (require-id 'compile-static-context-spec scope)
    (ensure 'compile-static-context-spec
            (and (entity? route)
                 (eq? (entity-kind route) 'route)
                 (eq? (entity-state route) 'active))
            "invalid active route"
            route)
    (let* ([pins (pin-view state scope)]
           [protocol
            `(relevant-protocol-view
              ,context-compiler-version
              ,scope
              ())]
           [tools (entity-field route 'tools)]
           [estimate
            (bytevector-length
             (canonical-bytes `(,pins ,protocol ,tools)))]
           [preimage
            `(context-spec
              ,context-compiler-version
              ,lineage
              #f
              ()
              ,pins
              ,protocol
              ,tools
              #f
              ()
              ,estimate)]
           [digest (domain-hash 'nom.logical-context.v1 preimage)])
      `(,@preimage ,digest)))

  (define (make-physical-prefix-key provider configuration endpoint-scope
                                    tenant-scope region model api-format
                                    serialized-prefix-bytes)
    (require-id 'make-physical-prefix-key provider)
    (require-id 'make-physical-prefix-key configuration)
    (require-id 'make-physical-prefix-key endpoint-scope)
    (when tenant-scope
      (require-id 'make-physical-prefix-key tenant-scope))
    (when region (require-id 'make-physical-prefix-key region))
    (require-id 'make-physical-prefix-key model)
    (ensure 'make-physical-prefix-key
            (string? api-format)
            "invalid API format"
            api-format)
    (ensure 'make-physical-prefix-key
            (bytevector? serialized-prefix-bytes)
            "serialized prefix must be bytes")
    `(physical-prefix-key
      1
      ,provider
      ,configuration
      ,endpoint-scope
      ,tenant-scope
      ,region
      ,model
      ,api-format
      ,(sha256-hex serialized-prefix-bytes)))

  (define (make-prefix-attribution provider-attempt prefix-key context-spec)
    (require-id 'make-prefix-attribution provider-attempt)
    (ensure 'make-prefix-attribution
            (and (list? prefix-key)
                 (eq? (car prefix-key) 'physical-prefix-key))
            "invalid physical prefix key"
            prefix-key)
    (ensure 'make-prefix-attribution
            (context-spec? context-spec)
            "invalid context specification"
            context-spec)
    `(request-prefix-attribution
      1
      ,provider-attempt
      ,prefix-key
      ,(context-spec-prefix-head context-spec)
      ,context-compiler-version
      ,(domain-hash
        'nom.relevant-protocol.v1
        (context-spec-protocol context-spec))))

  (define (make-fold-limits max-source-bytes max-candidate-bytes
                            max-tail-reserve-bytes)
    (for-each
     (lambda (value)
       (ensure 'make-fold-limits
               (and (integer? value) (positive? value))
               "fold limits must be positive integers"
               value))
     (list max-source-bytes max-candidate-bytes max-tail-reserve-bytes))
    `(fold-limits
      ,max-source-bytes
      ,max-candidate-bytes
      ,max-tail-reserve-bytes))

  (define (fold-limits? value)
    (and (parse-fold-limits value) #t))

  ;; The three bounds, read by name. Positional access to this datum is
  ;; forbidden, and not as a style point: the live schema-bound bug was
  ;; `(list-ref limits 3)' where index 2 was meant -- two adjacent
  ;; positions in an untagged read, spread across four files that never
  ;; said which bound was which, and every fold candidate a model wrote
  ;; under the advertised bound was rejected for weeks. `match-tagged-list'
  ;; pins the tag and the exact arity, so a fourth bound cannot silently
  ;; shift what an existing caller reads.
  (define (fold-limits-source-bytes limits)
    (match-tagged-list
     limits
     [(fold-limits source-bytes candidate-bytes tail-reserve-bytes)
      source-bytes]
     [else (error 'fold-limits-source-bytes
                  "malformed fold limits" limits)]))

  (define (fold-limits-candidate-bytes limits)
    (match-tagged-list
     limits
     [(fold-limits source-bytes candidate-bytes tail-reserve-bytes)
      candidate-bytes]
     [else (error 'fold-limits-candidate-bytes
                  "malformed fold limits" limits)]))

  (define (fold-limits-tail-reserve-bytes limits)
    (match-tagged-list
     limits
     [(fold-limits source-bytes candidate-bytes tail-reserve-bytes)
      tail-reserve-bytes]
     [else (error 'fold-limits-tail-reserve-bytes
                  "malformed fold limits" limits)]))

  ;; How big a context node is, for every question the fold asks about size.
  ;; There is one such function on purpose: this quantity was spelled three
  ;; different ways, and two of them read the cited artifact's length. A
  ;; tool-result node cites a receipt envelope of a few hundred bytes and the
  ;; renderer splices the receipt's linked output into the segment beside it,
  ;; so the artifact measure is short by the whole file. It made a source
  ;; measured at 48000 bytes render as several hundred thousand -- the bound
  ;; `validate-provider-capacity!` reserves the fold's room from -- and, in
  ;; `activate-fold`, it made a summary that genuinely compacted a hundred
  ;; kilobytes into three look like an expansion, so the fold was rejected as
  ;; `candidate-not-reductive`. Observed live: two folds fired, both refused
  ;; for growing a history they had in fact shrunk by thirty times.
  (define (node-byte-estimate node)
    (entity-field node 'token-estimate))

  (define (leading-summary-nodes path)
    (let loop ([rest path] [result '()])
      (if (and (pair? rest)
               (eq? (entity-field (car rest) 'segment-kind) 'summary))
          (loop (cdr rest) (cons (car rest) result))
          (reverse result))))

  (define (bounded-prefix nodes max-bytes)
    (let loop ([rest nodes] [bytes 0] [result '()])
      (if (null? rest)
          (reverse result)
          (let ([next-bytes (+ bytes (node-byte-estimate (car rest)))])
            (if (> next-bytes max-bytes)
                (reverse result)
                (loop
                 (cdr rest)
                 next-bytes
                 (cons (car rest) result)))))))

  (define (covered-pins state node-ids)
    (filter
     (lambda (pin)
       (let ([target (entity-field pin 'target)])
         (or
          (and (pair? target)
               (eq? (car target) 'node)
               (= (length target) 2)
               (member (cadr target) node-ids))
          (and (pair? target) (eq? (car target) 'global)))))
     (filter
      (lambda (pin) (eq? (entity-state pin) 'active))
      (state-entities state 'pin))))

  (define (covered-pin-digest pins)
    (domain-hash
     'nom.covered-pins.v1
     pin-policy-version
     (map
      (lambda (pin)
        `(,(entity-id pin)
          ,(entity-field pin 'target)
          ,(entity-field pin 'value-artifact)
          ,(entity-field pin 'policy-revision)))
      pins)))

  (define (fold-source? value)
    (and (parse-fold-source value) #t))

  (define (fold-source-lineage value)
    (fold-source-value-lineage
     (require-fold-source 'fold-source-lineage value)))
  (define (fold-source-anchor value)
    (fold-source-value-anchor
     (require-fold-source 'fold-source-anchor value)))
  (define (fold-source-nodes value)
    (fold-source-value-nodes
     (require-fold-source 'fold-source-nodes value)))
  (define (fold-source-frontier value)
    (fold-source-value-frontier
     (require-fold-source 'fold-source-frontier value)))
  (define (fold-source-head value)
    (fold-source-value-head
     (require-fold-source 'fold-source-head value)))
  (define (fold-source-digest value)
    (fold-source-value-digest
     (require-fold-source 'fold-source-digest value)))
  (define (fold-source-covered-pin-digest value)
    (fold-source-value-covered-pin-digest
     (require-fold-source 'fold-source-covered-pin-digest value)))
  (define (fold-source-limits value)
    (fold-source-value-limits
     (require-fold-source 'fold-source-limits value)))

  (define (fold-request-source fold)
    (ensure 'fold-request-source
            (and (entity? fold)
                 (eq? (entity-kind fold) 'fold-request))
            "expected fold request"
            fold)
    `(fold-source
      1
      ,(entity-field fold 'lineage)
      ,(entity-field fold 'anchor)
      ,(entity-field fold 'nodes)
      ,(entity-field fold 'frontier)
      ,(entity-field fold 'source-head)
      ,(entity-field fold 'source-digest)
      ,(entity-field fold 'covered-pin-digest)
      ,(entity-field fold 'pin-policy)
      ,(entity-field fold 'limits)))

  (define (fold-covered-pin-view state source)
    (ensure 'fold-covered-pin-view
            (fold-source? source)
            "invalid fold source"
            source)
    `(pin-view
      ,pin-policy-version
      ,(map
        (lambda (pin)
          `(,(entity-id pin)
            ,(entity-field pin 'target)
            ,(entity-field pin 'value-artifact)
            ,(entity-field pin 'policy-revision)))
        (covered-pins state (fold-source-nodes source)))))

  ;; The paths a fold source's work read and changed, cumulative across folds:
  ;; an effect-attempt-authored node contributes its validated footprint's
  ;; `reads' and `writes'; a summary node contributes the sets of the nodes it
  ;; covered, recovered by walking its `provenance', which the append-only log
  ;; keeps addressable. The footprint's field names are `policy.sls''s, read
  ;; here because context cannot import policy (policy imports context) and the
  ;; shape is frozen. research/FOLD-FILE-OPERATIONS.md.
  (define (fold-source-file-lists state source)
    (define (footprint-entries effect name)
      (let ([footprint (entity-field effect 'footprint)])
        (if (and (pair? footprint) (eq? (car footprint) 'footprint))
            (let ([entry (assq name (cdr footprint))])
              (if (and (pair? entry)
                       (pair? (cdr entry))
                       (list? (list-ref entry 1))
                       (for-all string? (list-ref entry 1)))
                  (list-ref entry 1)
                  '()))
            '())))
    (define (collect id visited)
      (if (or (not id) (member id visited))
          (values '() '() visited)
          (let ([node (state-entity state 'context-node id)])
            (if (not node)
                (values '() '() visited)
                (let ([visited (cons id visited)])
                  (if (eq? (entity-field node 'segment-kind) 'summary)
                      (let ([provenance (entity-field node 'provenance)])
                        (if (not (list? provenance))
                            (values '() '() visited)
                            (let loop ([rest provenance]
                                       [reads '()]
                                       [writes '()]
                                       [visited visited])
                              (if (null? rest)
                                  (values reads writes visited)
                                  (let-values
                                      ([(r w v) (collect (car rest) visited)])
                                    (loop
                                     (cdr rest)
                                     (append r reads)
                                     (append w writes)
                                     v))))))
                      (match-tagged-list
                       (entity-field node 'author)
                       [(effect-attempt effect-id)
                        (let ([effect
                               (state-entity
                                state 'effect-attempt effect-id)])
                          (if effect
                              (values
                               (footprint-entries effect 'reads)
                               (footprint-entries effect 'writes)
                               visited)
                              (values '() '() visited)))]
                       [else (values '() '() visited)])))))))
    (define (distinct values)
      (let loop ([rest values] [seen '()] [out '()])
        (cond
         [(null? rest) (reverse out)]
         [(member (car rest) seen) (loop (cdr rest) seen out)]
         [else
          (loop (cdr rest) (cons (car rest) seen) (cons (car rest) out))])))
    (ensure 'fold-source-file-lists
            (fold-source? source)
            "invalid fold source"
            source)
    (let-values ([(reads writes _)
                  (let loop ([rest (fold-source-nodes source)]
                             [reads '()]
                             [writes '()]
                             [visited '()])
                    (if (null? rest)
                        (values reads writes visited)
                        (let-values ([(r w v) (collect (car rest) visited)])
                          (loop
                           (cdr rest)
                           (append r reads)
                           (append w writes)
                           v))))])
      (let* ([writes (list-sort string<? (distinct writes))]
             [reads
              (list-sort
               string<?
               (distinct
                (filter
                 (lambda (path) (not (member path writes)))
                 reads)))])
        (values reads writes))))

  (define (select-fold-source state lineage head trigger-tokens limits)
    (ensure 'select-fold-source
            (and (integer? trigger-tokens) (positive? trigger-tokens))
            "invalid fold trigger"
            trigger-tokens)
    (ensure 'select-fold-source
            (fold-limits? limits)
            "invalid fold limits"
            limits)
    ;; Selection reads what the prompt reads, not what the store holds. Under
    ;; the rebase those were the same list: a covered node left the path, so
    ;; the raw walk was already the rendered view. Appending leaves covered
    ;; nodes in place, and a raw walk would then measure pressure against
    ;; history the prompt no longer carries and select a source out of nodes a
    ;; summary already stands for -- folding the same bytes forever while the
    ;; view that actually needs folding grows behind it.
    (let* ([limit-values (parse-fold-limits limits)]
           [path (selection-summarized #f state lineage head #f)]
           [total-tokens
            (apply + 0 (map node-byte-estimate path))])
      (if (< total-tokens trigger-tokens)
          #f
          (let* ([summaries (leading-summary-nodes path)]
                 [summary-tokens
                  (apply + 0 (map node-byte-estimate summaries))]
                 [gigafold?
                  (and (>= (length summaries) 2)
                       (>= summary-tokens trigger-tokens))]
                 [anchor
                  (if gigafold?
                      #f
                      (and (pair? summaries)
                           (entity-id (car (reverse summaries)))))]
                 ;; The uncovered view, from its oldest node forward. This was
                 ;; `context-descendants-after ... anchor head', a second walk
                 ;; of the raw path; the anchor is by construction the last of
                 ;; the leading summaries of this very list, so dropping them
                 ;; from it is the same set without the walk -- and it is the
                 ;; uncovered set rather than the raw one.
                 [candidates
                  (if gigafold?
                      summaries
                      (list-tail path (length summaries)))]
                 [bounded
                  (bounded-prefix
                   candidates
                   (fold-limits-value-source-bytes limit-values))]
                 [closed
                  (let loop ([rest bounded]
                             [result-reverse '()]
                             [last-closed-reverse '()])
                    (if (null? rest)
                        (reverse last-closed-reverse)
                        (let ([next-reverse
                               (cons (car rest) result-reverse)])
                          (loop
                           (cdr rest)
                           next-reverse
                           (if (protocol-boundary-closed?
                                state (car rest))
                               next-reverse
                               last-closed-reverse)))))]
                 [node-ids (map entity-id closed)])
            (cond
             [(null? closed)
              '(fold-unavailable no-protocol-closed-source)]
             ;; Where the summary will land, not just what it will cover.
             ;; A rebase spliced the summary in behind a boundary the source
             ;; had already been checked to end on, so the head did not
             ;; matter. An append puts it after whatever is current, and a
             ;; summary between an assistant message and the tool results it
             ;; is waiting for breaks the exchange -- `activate-fold' refuses
             ;; it `head-not-protocol-closed'. Refusing here instead means
             ;; the refusal costs nothing: the alternative is to generate a
             ;; summary, pay a provider round trip for it, and discover at
             ;; activation that there is nowhere to put it.
             ;;
             ;; It is second because it is the weaker complaint. A lineage
             ;; with no foldable source has nothing to say about where a
             ;; summary would go.
             [(let ([head-node
                     (and head
                          (state-entity state 'context-node head))])
                (not (and head-node
                          (protocol-boundary-closed? state head-node))))
              '(fold-unavailable head-not-protocol-closed)]
             [else
              ;; Covered pins are digested, not counted. There was a bound on
              ;; how many a source could carry, and a source over it was
              ;; refused `covered-pin-bound` -- but a `(global)` pin is
              ;; covered by every source, so no narrowing of the selection
              ;; could ever bring the count back under. Past the bound the
              ;; session simply stopped folding. Their bytes are the real
              ;; cost and `runtime-submit!` already refuses a pin that cannot
              ;; be afforded, at the moment it is pinned.
              (let* ([pins (covered-pins state node-ids)]
                     [frontier
                      `(causal-frontier
                        ,(state-head-sequence state))]
                     [source-head
                      (entity-id (car (reverse closed)))]
                     [source-digest
                      (domain-hash
                       'nom.fold-source.v1
                       lineage anchor node-ids frontier source-head)]
                     [pin-digest (covered-pin-digest pins)])
                `(fold-source
                  1
                  ,lineage
                  ,anchor
                  ,node-ids
                  ,frontier
                  ,source-head
                  ,source-digest
                  ,pin-digest
                  ,pin-policy-version
                  ,limits))])))))

  ;; The source nodes are still a contiguous run of the *rendered view* ending
  ;; at `source-head'.
  ;;
  ;; Two things about that sentence changed at step 5(c). It used to be stated
  ;; relative to the source's anchor -- "everything after the anchor, through
  ;; the head, is exactly the source" -- which held only because the rebase
  ;; took every covered node off the path and left the anchor adjacent to its
  ;; source. And it used to be checked against the stored path, which was the
  ;; same list as the view for the same reason.
  ;;
  ;; Neither survives appending. A source is selected out of the view, and the
  ;; view interleaves summaries with the nodes appended between them, so a run
  ;; that is contiguous in the view -- `(S1 n6 S2)' after a fold covered `n4'
  ;; and `n5' -- is not a run of the stored path at all. Checking the stored
  ;; path refuses a perfectly sound source as `source-stale', which is what a
  ;; summary-level fold hit first. Contiguity in what will be rendered is the
  ;; fact being checked; the anchor was one way of naming it and is now
  ;; vestigial.
  (define (path-segment-exact? state source)
    (let* ([lineage (fold-source-lineage source)]
           [active-head (state-context-head state lineage)]
           [expected (fold-source-nodes source)]
           [through-source
            (let ([view (selection-summarized
                         #f state lineage active-head #f)])
              (let loop ([rest view] [result-reverse '()])
                (cond
                 [(null? rest) #f]
                 [(string=? (entity-id (car rest))
                            (fold-source-head source))
                  (reverse (cons (car rest) result-reverse))]
                 [else
                  (loop
                   (cdr rest)
                   (cons (car rest) result-reverse))])))]
           [segment
            (and through-source
                 (>= (length through-source) (length expected))
                 (list-tail through-source
                            (- (length through-source) (length expected))))])
      (and segment
           (pair? expected)
           (for-all
            (lambda (node id) (string=? (entity-id node) id))
            segment
            expected))))

  (define (validate-fold-source state source)
    (ensure 'validate-fold-source
            (fold-source? source)
            "invalid fold source"
            source)
    (let* ([lineage (fold-source-lineage source)]
           [node-ids (fold-source-nodes source)]
           [nodes
            (map
             (lambda (id) (state-entity state 'context-node id))
             node-ids)]
           [pins (covered-pins state node-ids)])
      (cond
       [(not (path-segment-exact? state source))
        '(invalid source-stale)]
       ;; There was a `source-missing' refusal here: a source node id that no
       ;; longer resolved to an entity. It could not fire. The staleness probe
       ;; above has already matched every expected id, positionally, against
       ;; nodes it resolved out of the rendered view of this same state, and
       ;; an id with no entity cannot appear in that view -- so it fails the
       ;; segment match first and the complaint is `source-stale'. Removed
       ;; rather than kept untested: if the segment check is ever loosened,
       ;; whatever replaces it owes this guard's job an explicit answer.
       [(not
         (protocol-boundary-closed?
          state
          (car (reverse nodes))))
        '(invalid source-not-protocol-closed)]
       [(not
         (string=?
          (fold-source-digest source)
          (domain-hash
           'nom.fold-source.v1
           lineage
           (fold-source-anchor source)
           node-ids
           (fold-source-frontier source)
           (fold-source-head source))))
        '(invalid source-digest)]
       [(not
         (string=?
          (fold-source-covered-pin-digest source)
          (covered-pin-digest pins)))
        '(invalid covered-pins-stale)]
       ;; There was a `rebase-bound-exceeded' refusal here: the nodes appended
       ;; since the source was selected had to fit `rebase-bytes', because
       ;; activation was going to re-create every one of them on top of the
       ;; summary. Nothing is rebased any more, so there is nothing for the
       ;; tail to be too large for, and the refusal is gone with the thing it
       ;; protected.
       ;;
       ;; It was never doing the job anyway. A live audit refused every
       ;; in-request fold this way, and raising the bound six-fold refused
       ;; them all the same -- a bound on a tail that grows while the summary
       ;; is written moves the race rather than settling it. What actually
       ;; bounds the tail is that it is still there to be covered: it is
       ;; uncovered material, it counts toward pressure, and the next fold
       ;; takes it.
       ;;
       ;; The number itself stays, and stays load-bearing, in the
       ;; `summary-capacity' arithmetic (`policy.sls'): a route is admitted
       ;; only if a summary plus the tail it must leave room for fits the
       ;; usable window. That was always the honest reading of it, and it is
       ;; named for it now: `tail-reserve-bytes'.
       ;;
       ;; A second staleness probe went with it. It walked the stored path
       ;; from the source head to the active head and called the source stale
       ;; when that walk failed -- and it carried the tail it found out in
       ;; `(valid ...)' for the rebase to re-create. Nothing consumes the tail
       ;; now, and the probe cannot fail on its own: `path-segment-exact?'
       ;; above has already found the source head in the rendered view, and
       ;; the view is a subsequence of the stored path.
       [else '(valid)])))

  ;; Activation appends. The summary node's parent is the lineage head at the
  ;; moment the candidate lands, and the nodes it was made from stay exactly
  ;; where they are -- named in its `provenance', dropped from the rendered
  ;; view by `selection-summarized', still addressable in the store.
  ;;
  ;; It used to rebase: the summary was parented at the source anchor and every
  ;; node appended since was re-created on top of it. Two costs followed from
  ;; that and neither was incidental.
  ;;
  ;; A rebase has to be validated against a lineage that has stopped moving, so
  ;; anything appended while the summary generated made the source stale and
  ;; the fold died `rebase-bound-exceeded'. The runtime answered that by
  ;; holding the lineage still for the duration, which is BONE-16's
  ;; stop-the-world coupling: a summary is a provider round trip, and the
  ;; session stops during it. An append cannot go stale. Whatever arrives while
  ;; the summary generates is simply not covered by it and stays in the view,
  ;; which is precisely what step 5(b) taught the selection to read -- so the
  ;; dispatch half of that hold is gone and tools run throughout a fold. What
  ;; remains of it is narrower and has a different reason: a cell over its
  ;; context allowance is refused `context-exhausted' on every turn until the
  ;; summary lands, and spends a correction each time, so its turns wait. See
  ;; `fold-turn-held?' and `fold-activation-held?' in `runtime.sls'.
  ;;
  ;; A rebase also copies. Every descendant was re-created with a
  ;; `rebased-from' tag, so folding an active lineage duplicated its entire
  ;; tail. An append creates one node.
  ;;
  ;; What an append needs that a rebase did not: the head it lands on must be
  ;; protocol-closed. A rebase spliced the summary in behind a boundary the
  ;; source had already been checked to end on; appending puts it after
  ;; whatever is current, and putting a summary between an assistant message
  ;; and the tool results it is waiting for would break the exchange. That is a
  ;; condition of the moment rather than of the source, so it is classified
  ;; `superseded' -- the head closes on its own and the next attempt succeeds.
  (define (activate-fold state source summary-artifact provider-attempt
                         token-estimate)
    (ensure 'activate-fold
            (artifact-ref? summary-artifact)
            "summary candidate is not a durable artifact"
            summary-artifact)
    (ensure 'activate-fold
            (<= (artifact-ref-length summary-artifact)
                (fold-limits-candidate-bytes (fold-source-limits source)))
            "summary candidate exceeds its recorded bound"
            summary-artifact)
    (ensure 'activate-fold
            (= token-estimate
               (artifact-ref-length summary-artifact))
            "summary token bound must equal its byte upper bound"
            token-estimate
            (artifact-ref-length summary-artifact))
    (require-id 'activate-fold provider-attempt)
    (let ([validation (validate-fold-source state source)])
      (if (not (eq? (car validation) 'valid))
          validation
          (let* ([source-bytes
                  (apply
                   + 0
                   (map
                    (lambda (node-id)
                      (node-byte-estimate
                       (state-entity
                        state 'context-node node-id)))
                    (fold-source-nodes source)))]
                 [candidate-bytes
                  (artifact-ref-length summary-artifact)]
                 [lineage (fold-source-lineage source)]
                 [old-head (state-context-head state lineage)]
                 [head-node
                  (and old-head
                       (state-entity state 'context-node old-head))])
            (cond
             [(not head-node) '(invalid source-missing)]
             [(not (protocol-boundary-closed? state head-node))
              '(invalid head-not-protocol-closed)]
             [(>= candidate-bytes source-bytes)
              `(invalid
                candidate-not-reductive
                ,candidate-bytes
                ,source-bytes)]
             [else
              (let ([summary
                     (make-context-node
                      lineage
                      old-head
                      'summary
                      summary-artifact
                      `(provider-attempt ,provider-attempt)
                      'model-summary
                      '(user)
                      (fold-source-nodes source)
                      token-estimate
                      `((protocol-closed #t)
                        (closure-certificate
                         ,(source-field
                           (entity-field head-node 'source)
                           'closure-certificate))
                        (fold-source-digest
                         ,(fold-source-digest source))
                        (causal-frontier
                         ,(fold-source-frontier source))))])
                `(activated
                  ,(entity-id summary)
                  ,(entity-id summary)
                  ((entity-created ,summary)
                   (context-head-changed
                    ,lineage
                    ,old-head
                    ,(entity-id summary)))))]))))))
