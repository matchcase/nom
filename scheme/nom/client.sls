(library (nom client)
  (export client-initialize!
          client-send!
          client-fork!
          client-steer!
          client-revise-configuration!
          client-react!
          client-remove-reaction!
          client-respond!
          client-grant!
          client-deny!
          client-cancel!
          client-pin!
          client-unpin!
          client-retry-fold!
          client-promote!
          client-assume!
          client-retract!
          client-record-assessment!
          client-assessments
          client-reconcile-effect!
          client-reconcile-charge!
          client-release-exposure!
          client-chat
          client-development
          client-status
          client-context
          client-cost
          client-events
          client-events-window
          events-page-bound
          client-trajectory
          client-pending
          client-input-status
          client-snapshot)
  (import (chezscheme)
          (matchable)
          (nom artifact)
          (nom base)
          (nom context)
          (nom domain)
          (nom reducer)
          (nom runtime)
          (nom store)
          (nom trajectory))

  ;; Three projections grow with the session and never shrink: chat gains an
  ;; entry per message, development an entry per durable lifecycle event, and
  ;; cost a reservation and usage record per provider attempt. Each was
  ;; serialized whole into one snapshot bounded by `canonical-byte-limit`, so a
  ;; session long enough to cross that bound made every later snapshot fail --
  ;; permanently, and identically, with no way for a client to recover or even
  ;; to say what was wrong. A working session became an unopenable one.
  ;;
  ;; Bounding entry *counts* would not fix it: one entry carries a text preview
  ;; of up to `chat-preview-bound` bytes, so any fixed count still admits a
  ;; response larger than the limit. The budget is therefore in bytes, spent
  ;; from the newest entry backward, because recency is what a client shows
  ;; first and what an operator is deciding on.
  ;;
  ;; Truncation is reported rather than silent. `(window KEPT DROPPED)` accompanies
  ;; every bounded section: a client that renders "showing the last 40 of 900"
  ;; is displaying a partial view; a client that silently renders 40 entries is
  ;; lying about the session. `nom events` remains the complete, unbounded
  ;; record for anything that needs it.
  ;; The five bounded sections sum to 672 KiB against a 1 MiB whole-response
  ;; limit. The headroom is deliberate and not slack: `pending` and the
  ;; blockers are unbounded here because they hold only unresolved work, and a
  ;; snapshot has to stay legal even when an operator has let both grow.
  (define chat-section-bound (* 256 1024))
  (define development-section-bound (* 192 1024))
  (define cost-section-bound (* 48 1024))
  (define chat-preview-bound 65536)

  ;; A section budget is stated in bytes, but bytes are only one of the two
  ;; bounds a datum has to clear. The node share is the same share of
  ;; `canonical-node-limit' that the byte budget is of `canonical-byte-limit',
  ;; so a section allowed a quarter of the response's bytes is allowed a
  ;; quarter of its nodes and the second bound needs no second constant.
  (define (node-budget byte-budget)
    (div (* canonical-node-limit byte-budget) canonical-byte-limit))

  ;; Keep the longest suffix of `entries` that fits `budget`, with the count
  ;; dropped from the front. At least one entry is always kept: a section that
  ;; reported everything dropped would hide the very state a client most
  ;; needs, and one oversized entry is better rendered than described.
  ;;
  ;; The size that matters is what `canonical-datum?` charges, not what the
  ;; encoding happens to occupy -- this spent `canonical-bytes` against a byte
  ;; budget and ignored nodes entirely, so a section of many small entries
  ;; could pass its own bound and still fail the predicate it exists to
  ;; satisfy.
  (define (bounded-tail entries budget)
    (let ([nodes-budget (node-budget budget)])
      (let loop ([rest (reverse entries)]
                 [kept '()]
                 [spent-nodes 0]
                 [spent-bytes 0])
        (if (null? rest)
            (values kept 0)
            (let-values ([(nodes bytes) (canonical-cost (car rest))])
              (ensure 'bounded-tail
                      nodes
                      "projection entry is not canonical data"
                      (car rest))
              (if (and (pair? kept)
                       (or (> (+ spent-nodes nodes) nodes-budget)
                           (> (+ spent-bytes bytes) budget)))
                  (values kept (length rest))
                  (loop (cdr rest)
                        (cons (car rest) kept)
                        (+ spent-nodes nodes)
                        (+ spent-bytes bytes))))))))

  ;; The same two purses spent forward from a cursor rather than backward from
  ;; the newest entry: a page starts where the reader left off. The longest
  ;; prefix of a list is the reverse of the longest suffix of its reverse --
  ;; `bounded-tail' reverses again internally, so this walks three times over
  ;; a list the count cap already holds to `client-events-window'. The count
  ;; dropped comes out meaning "dropped from the end", which is what a page
  ;; wants to hear.
  (define (bounded-head entries budget)
    (let-values ([(kept dropped) (bounded-tail (reverse entries) budget)])
      (values (reverse kept) dropped)))

  (define (bounded-section entries budget)
    (let-values ([(kept dropped) (bounded-tail entries budget)])
      `((window ,(length kept) ,dropped) ,kept)))

  (define-record-type reaction-view
    (fields id emoji principal state reason))

  (define-record-type chat-entry
    (fields id node segment-kind role channel author trust visibility
            artifact preview reactions))

  (define-record-type development-entry
    (fields sequence event-id category action subject revision state
            details artifacts))

  (define-record-type artifact-collector
    (fields reference-limit node-limit
            (mutable node-count)
            (mutable references)))

  (define (client-initialize! runtime input-id workspace init-text policy
                              routes budget lineage root-scope)
    (let ([init (runtime-publish-text! runtime init-text)])
      (runtime-submit!
       runtime
       input-id
       `(initialize
         ,workspace
         ,init
         ,policy
         ,routes
         ,budget
         ,lineage
         ,root-scope))))

  ;; `send-message' and `fork-context' differ in exactly one thing: where
  ;; the work starts. The ids derived from the input id, the published
  ;; artifact and the shape of the summary are shared, so the two clients are
  ;; one function and a verb prefix.
  ;;
  ;; What is NOT shared is the name on the summary. This returned
  ;; `(client-send ...)` for both, so `nom fork` was indistinguishable from
  ;; `nom send` in its output -- a published vocabulary with two acts and one
  ;; word for them. The shared body returns the fields; each verb puts its own
  ;; name on the front.
  (define (client-open! runtime input-id verb scope text work-kind
                        verification ceiling allocation complexity)
    (let* ([artifact (runtime-publish-text! runtime text)]
           [message-id (derived-id 'message input-id)]
           [request-id (derived-id 'request input-id)]
           [work-id (derived-id 'work input-id)]
           [continuation-id (derived-id 'continuation input-id)]
           [provider-id (derived-id 'provider input-id)]
           [submission
            (runtime-submit!
             runtime
             input-id
             (append
              verb
              `(,scope
                ,message-id
                ,artifact
                ,request-id
                ,work-id
                ,continuation-id
                ,provider-id
                ,work-kind
                ,verification
                ,ceiling
                ,allocation
                ,complexity)))])
      (list
       message-id
       request-id
       work-id
       (submission-status submission)
       (submission-result submission))))

  (define (client-send! runtime input-id scope text work-kind verification
                        ceiling allocation complexity)
    (cons
     'client-send
     (client-open!
      runtime input-id '(send-message) scope text work-kind
      verification ceiling allocation complexity)))

  ;; NODE is the fork point: an existing context node, from `client-context'.
  ;; The work opened here sees the record up to that node and nothing after
  ;; it, in a frame of its own.
  ;;
  ;; MAYBE-WORLD is the filesystem it runs in -- absent, the session's own,
  ;; which is what a fork over conversation wants. A position from a receipt
  ;; gives the forked cell a mount of that world instead, which is what a fork
  ;; over edits needs. research/WORLD-AUTHORITY.md.
  ;;
  ;; MAYBE-ENVIRONMENT is the premise set the cell runs under -- `#f' inherits
  ;; the session's root, a name selects a recorded one, `(extend ID ...)'
  ;; creates a child of the root holding assumptions the session already
  ;; holds. A fork may name or extend, never mint. research/ASSUMPTION-AUTHORITY.md.
  (define (client-fork! runtime input-id node scope text work-kind
                        verification ceiling allocation complexity
                        . maybe-world-and-environment)
    (ensure 'client-fork!
            (<= (length maybe-world-and-environment) 2)
            "expected at most a world and an environment"
            maybe-world-and-environment)
    (let-values ([(world environment)
                  (match maybe-world-and-environment
                    [(w e) (values w e)]
                    [(w) (values w #f)]
                    [_ (values #f #f)])])
      (cons
       'client-fork
       (client-open!
        runtime input-id
        `(fork-context
          ,node
          ,world
          ,environment)
        scope text work-kind
        verification ceiling allocation complexity))))

  ;; MAYBE-LINEAGE is the frame to steer; absent, the session's own, which is
  ;; what every caller wanted before frames existed.
  (define (client-steer! runtime input-id scope text . maybe-lineage)
    (ensure 'client-steer!
            (or (null? maybe-lineage)
                (and (null? (cdr maybe-lineage))
                     (valid-id? (car maybe-lineage))))
            "lineage must be a single identifier when supplied"
            maybe-lineage)
    (let ([artifact (runtime-publish-text! runtime text)]
          [state (runtime-state runtime)])
      (runtime-submit!
       runtime
       input-id
       `(steer
         ,scope
         ,(derived-id 'message input-id)
         ,artifact
         ,(if (null? maybe-lineage)
              (entity-field
               (state-entity state 'session (state-session-id state))
               'lineage)
              (car maybe-lineage))))))

  (define (client-revise-configuration! runtime input-id expected policy
                                        routes)
    (runtime-submit!
     runtime
     input-id
     `(revise-configuration ,expected ,policy ,routes)))

  (define (client-react! runtime input-id reaction-id message-id emoji)
    (runtime-submit!
     runtime
     input-id
     `(react ,reaction-id ,message-id ,emoji)))

  (define (client-remove-reaction! runtime input-id reaction-id reason)
    (runtime-submit!
     runtime
     input-id
     `(remove-reaction ,reaction-id ,reason)))

  (define (client-record-assessment! runtime input-id assessment-id subject
                                     head-sequence judge criteria score
                                     evidence)
    (runtime-submit!
     runtime
     input-id
     `(record-assessment
       ,assessment-id ,subject ,head-sequence ,judge ,criteria ,score
       ,evidence)))

  ;; Every assessment on record, oldest sequence first, as data a reader can
  ;; print or fold without holding entities. Reading them is the entire
  ;; consumer story: nothing in the runtime consults an assessment.
  (define (client-assessments runtime)
    (let ([state (runtime-state runtime)])
      `(assessments
        ,@(map
           (lambda (entity)
             `(assessment
               ,(entity-id entity)
               ,(entity-field entity 'subject)
               ,(entity-field entity 'head-sequence)
               ,(entity-field entity 'judge)
               ,(entity-field entity 'criteria)
               ,(entity-field entity 'score)
               ,(entity-field entity 'evidence)))
           (list-sort
            (lambda (left right)
              (let ([a (entity-field left 'head-sequence)]
                    [b (entity-field right 'head-sequence)])
                (or (< a b)
                    (and (= a b)
                         (string<? (entity-id left)
                                   (entity-id right))))))
            (state-entities state 'assessment))))))

  (define (client-respond! runtime input-id await-id question-id text)
    (let ([artifact (runtime-publish-text! runtime text)])
      (runtime-submit!
       runtime
       input-id
       `(respond
         ,await-id
         ,question-id
         ,(derived-id 'message input-id)
         ,artifact))))

  (define (client-grant! runtime input-id approval-id execution-digest)
    (runtime-submit!
     runtime input-id
     `(grant ,approval-id ,execution-digest)))

  (define (client-deny! runtime input-id approval-id reason)
    (runtime-submit!
     runtime input-id `(deny ,approval-id ,reason)))

  (define (client-cancel! runtime input-id scope reason)
    (runtime-submit!
     runtime input-id `(cancel-scope ,scope ,reason)))

  (define (client-pin! runtime input-id pin-id scope target text)
    (let ([artifact (runtime-publish-text! runtime text)])
      (runtime-submit!
       runtime
       input-id
       `(pin ,pin-id ,scope ,target ,artifact))))

  (define (client-unpin! runtime input-id pin-id replacement)
    (runtime-submit!
     runtime input-id `(unpin ,pin-id ,replacement)))

  (define (client-retry-fold! runtime input-id fold-id)
    (runtime-submit!
     runtime input-id `(retry-fold ,fold-id)))

  ;; Move the session's world to a terminal forked cell's outcome. The reducer
  ;; checks the durable facts; the runtime observes the live workspace and
  ;; applies or refuses. research/PROMOTE-AUTHORITY.md.
  (define (client-promote! runtime input-id cell-id promotion-id)
    (runtime-submit!
     runtime input-id `(promote ,cell-id ,promotion-id)))

  ;; A premise, and its withdrawal. research/ASSUMPTION-AUTHORITY.md.
  (define (client-assume! runtime input-id assumption-id scope text)
    (let ([artifact (runtime-publish-text! runtime text)])
      (runtime-submit!
       runtime input-id `(assume ,assumption-id ,scope ,artifact))))

  (define (client-retract! runtime input-id assumption-id text)
    (let ([artifact (runtime-publish-text! runtime text)])
      (runtime-submit!
       runtime input-id `(retract ,assumption-id ,artifact))))

  (define (client-reconcile-effect! runtime input-id effect-id classification
                                    receipt)
    (runtime-submit!
     runtime
     input-id
     `(reconcile-effect ,effect-id ,classification ,receipt)))

  (define (client-reconcile-charge! runtime input-id reservation-id actual
                                    evidence)
    (runtime-submit!
     runtime
     input-id
     `(reconcile-charge ,reservation-id ,actual ,evidence)))

  (define (client-release-exposure! runtime input-id reservation-id reason)
    (runtime-submit!
     runtime
     input-id
     `(release-exposure ,reservation-id ,reason)))

  (define (artifact-preview runtime reference maximum)
    (if (> (artifact-ref-length reference) maximum)
        `(omitted
          ,(artifact-ref-digest reference)
          ,(artifact-ref-length reference)
          exceeds-preview-bound)
        (guard
            [condition
             (else
              `(binary
                ,(artifact-ref-digest reference)
                ,(artifact-ref-length reference)))]
          ;; `utf8->string` substitutes U+FFFD instead of raising, so this guard
          ;; never fired and a binary artifact was projected as replacement
          ;; characters rather than as the `(binary ...)` form the client
          ;; renders. `utf8->text` refuses.
          `(text ,(utf8->text
                   (read-artifact
                    (runtime-store runtime)
                    reference))))))

  (define (created-messages state)
    (filter-map
     (lambda (event)
       (match-tagged-list
        (event-payload event)
        [(entity-created entity-datum)
         (let ([entity (datum->entity entity-datum)])
           (and
            entity
            (eq? (entity-kind entity) 'message)
            entity))]
        [else #f]))
     (state-events state)))

  (define (reaction-view->datum value)
    `(reaction
      ,(reaction-view-id value)
      ,(reaction-view-emoji value)
      ,(reaction-view-principal value)
      ,(reaction-view-state value)
      ,(reaction-view-reason value)))

  (define (message-reactions state message-id)
    (map
     (lambda (reaction)
       (make-reaction-view
        (entity-id reaction)
        (entity-field reaction 'emoji)
        (entity-field reaction 'principal)
        (entity-state reaction)
        (entity-field reaction 'reason)))
     (filter
      (lambda (reaction)
        (string=?
         (entity-field reaction 'message)
         message-id))
      (state-entities state 'reaction))))

  (define (chat-entry->datum value)
    `(entry
      ,(chat-entry-id value)
      ,(chat-entry-node value)
      ,(chat-entry-segment-kind value)
      ,(chat-entry-role value)
      ,(chat-entry-channel value)
      ,(chat-entry-author value)
      ,(chat-entry-trust value)
      ,(chat-entry-visibility value)
      ,(chat-entry-artifact value)
      ,(chat-entry-preview value)
      (reactions
       ,(map
         reaction-view->datum
         (chat-entry-reactions value)))))

  (define (client-chat runtime . maybe-preview-bound)
    (let* ([state (runtime-state runtime)]
           [session
            (state-entity
             state 'session (state-session-id state))]
           [maximum
            (if (null? maybe-preview-bound)
                chat-preview-bound
                (car maybe-preview-bound))])
      (if (not session)
          '(chat uninitialized)
          (let* ([lineage (entity-field session 'lineage)]
                 [head (state-context-head state lineage)]
                 [active-node-ids
                  (map
                   entity-id
                   (context-path state lineage head))])
            `(chat
              5
              ,@(bounded-section
                 (map
                  chat-entry->datum
                  (filter-map
                   (lambda (message)
                     (let* ([node-id
                             (entity-field message 'context-node)]
                            [node
                             (state-entity
                              state 'context-node node-id)]
                            [artifact
                             (entity-field message 'artifact)])
                       (and
                        node
                        (eq?
                         (entity-field message 'channel)
                         'relationship)
                        (make-chat-entry
                         (entity-id message)
                         (entity-id node)
                         (entity-field node 'segment-kind)
                         (entity-field message 'role)
                         (entity-field message 'channel)
                         (entity-field node 'author)
                         (entity-field node 'trust)
                         (if (member node-id active-node-ids)
                             'active
                             'folded)
                         artifact
                         (artifact-preview
                          runtime artifact maximum)
                         (message-reactions
                          state (entity-id message))))))
                   (created-messages state)))
                 chat-section-bound))))))

  (define development-field-table
    '((session workspace init-artifact lineage policy budget route-revision)
      (scope parent reason)
      (message scope role channel reply-to)
      (reaction message scope emoji principal reason)
      (work-request scope origin verification budget-ceiling terminal-reason)
      (work-attempt request scope cell-kind route allocation waiting-await
                    terminal-reason)
      (workflow-cont attempt consumed-branch consumed-by)
      (await scope owner-kind owner-id awaited outcome consumed-by)
      (join scope parent-attempt children outcomes released-by)
      (provider-attempt scope consumer-kind consumer-id route model reservation
                        outcome usage)
      (reservation scope request attempt provider-attempt reserved-micros
                   settled-micros usage reason)
      (proposal scope work provider tool schema approval authorization effect
                rejection outcome)
      (approval scope proposal execution-digest expires-at decided-by decision
                reason)
      (authorization scope proposal approval consumed-by reason)
      (effect-attempt scope work proposal execution-digest adapter containment
                      outcome reconciliation)
      (context-node lineage parent segment-kind author trust roles provenance
                    token-estimate source)
      (pin scope target value-artifact policy-revision superseded-by)
      (assumption scope proposition author reason)
      (environment parent assumptions)
      (fold-request scope route attempt retry-class retry-after-ms
                    manual-generation summary-node reason)
      (budget session-ceiling reserved settled unsettled currency reason)
      (verification request work contract reason)
      (assessment subject head-sequence judge criteria score evidence)
      (question scope await response-event reason)
      (usage provider-attempt input-tokens cache-read-tokens
             cache-write-tokens output-tokens cost-micros latency-ms)
      (receipt effect execution-digest outcome output-artifact
               reconciliation-class)
      (artifact digest length mime reason)
      (policy version superseded-by)
      (route work-kind provider model selection version superseded-by)))

  (define (development-category entity)
    (case (entity-kind entity)
      [(session) 'session]
      [(message)
       (if (eq? (entity-field entity 'channel) 'development)
           'cell
           'relationship)]
      [(reaction) 'relationship]
      [(scope) 'scope]
      [(work-request work-attempt workflow-cont await join) 'work]
      [(provider-attempt) 'provider]
      [(proposal approval authorization effect-attempt receipt) 'tool]
      [(reservation budget usage) 'cost]
      [(context-node pin fold-request assumption environment) 'context]
      [(verification) 'verification]
      [(assessment) 'assessment]
      [(question) 'question]
      [(artifact) 'artifact]
      [(policy route) 'configuration]
      [else #f]))

  (define (development-entity? entity)
    (development-category entity))

  (define (development-details entity)
    (let ([entry
           (assq (entity-kind entity) development-field-table)])
      (if (not entry)
          '()
          (map
           (lambda (name)
             `(,name ,(entity-field entity name)))
           (cdr entry)))))

  (define (bounded-datum value maximum)
    (let ([bytes (canonical-bytes value)])
      (if (<= (bytevector-length bytes) maximum)
          value
          `(omitted
            ,(domain-hash 'nom.projection-detail.v1 value)
            ,(bytevector-length bytes)
            exceeds-preview-bound))))

  (define (collector-add! collector reference)
    (unless
        (exists
         (lambda (prior)
           (string=?
            (artifact-ref-digest prior)
            (artifact-ref-digest reference)))
         (artifact-collector-references collector))
      (when
          (< (length (artifact-collector-references collector))
             (artifact-collector-reference-limit collector))
        (artifact-collector-references-set!
         collector
         (cons
          reference
          (artifact-collector-references collector))))))

  (define (collect-artifacts value)
    (let ([collector
           (make-artifact-collector 8 4096 0 '())])
      (let visit ([value value])
        (when
            (< (artifact-collector-node-count collector)
               (artifact-collector-node-limit collector))
          (artifact-collector-node-count-set!
           collector
           (+ 1 (artifact-collector-node-count collector)))
          (cond
           [(artifact-ref? value)
            (collector-add! collector value)]
           [(pair? value)
            (visit (car value))
            (visit (cdr value))])))
      (reverse (artifact-collector-references collector))))

  (define (development-artifacts runtime entity maximum)
    (map
     (lambda (reference)
       `(artifact
         ,reference
         ,(artifact-preview runtime reference maximum)))
     (collect-artifacts (entity-fields entity))))

  (define (development-entry->datum value)
    `(entry
      ,(development-entry-sequence value)
      ,(development-entry-event-id value)
      ,(development-entry-category value)
      ,(development-entry-action value)
      ,(development-entry-subject value)
      ,(development-entry-revision value)
      ,(development-entry-state value)
      ,(development-entry-details value)
      ,(development-entry-artifacts value)))

  (define (entity-development-entry runtime event action entity maximum)
    (and
     (development-entity? entity)
     (make-development-entry
      (event-sequence event)
      (event-id event)
      (development-category entity)
      action
      `(,(entity-kind entity) ,(entity-id entity))
      (entity-revision entity)
      (entity-state entity)
      (bounded-datum
       (development-details entity)
       maximum)
      (development-artifacts
       runtime entity maximum))))

  (define (event-development-entry runtime event maximum)
    (match-tagged-list
     (event-payload event)
     [(entity-created entity-datum)
      (let ([entity (datum->entity entity-datum)])
        (and
         entity
         (entity-development-entry
          runtime event 'created entity maximum)))]
     [(entity-transitioned expected-revision entity-datum)
      (let ([entity (datum->entity entity-datum)])
        (and
         entity
         (entity-development-entry
          runtime event 'transitioned entity maximum)))]
     [else #f]))

  (define (client-development runtime . maybe-preview-bound)
    (let* ([state (runtime-state runtime)]
           [maximum
            (if (null? maybe-preview-bound)
                chat-preview-bound
                (car maybe-preview-bound))])
      `(development
        4
        ,@(bounded-section
           (map
            development-entry->datum
            (filter-map
             (lambda (event)
               (event-development-entry
                runtime event maximum))
             (state-events state)))
           development-section-bound))))

  (define protocol-summary-kinds
    '(scope work-request work-attempt workflow-cont await join
            provider-attempt reservation proposal approval authorization
            effect-attempt fold-request verification question))

  (define (entity-summary entity)
    `(,(entity-kind entity)
      ,(entity-id entity)
      ,(entity-revision entity)
      ,(entity-state entity)
      ,(entity-fields entity)))

  ;; `protocol` lists every protocol entity the session has ever created,
  ;; terminal ones included, so it grows exactly as monotonically as chat and
  ;; development do. It is bounded here for the same reason.
  ;;
  ;; Scopes are listed separately and in full. A client needs the root scope to
  ;; offer cancellation at all, and finding it by scanning a list that may have
  ;; been truncated would make the offer depend on session length. The list is
  ;; complete without qualification because exactly one scope entity exists per
  ;; session -- the root created at initialization -- so completeness here costs
  ;; nothing and removes the client's need to scan for it.
  (define status-protocol-bound (* 128 1024))

  (define (client-status runtime)
    (let ([state (runtime-state runtime)])
      `(status
        2
        (session ,(state-session-id state))
        (head ,(state-head-sequence state))
        (scopes
         ,(map entity-summary (state-entities state 'scope)))
        (protocol
         ,@(bounded-section
            (map
             entity-summary
             (filter
              (lambda (entity)
                (memq
                 (entity-kind entity)
                 protocol-summary-kinds))
              (state-entities state)))
            status-protocol-bound))
        ,(runtime-blockers runtime))))

  ;; The frames that exist, one per cell, derived from the cells themselves
  ;; rather than from the heads table -- a frame is only interesting beside
  ;; the cell whose stack frame it is.
  ;;
  ;; This listing exists because delegated cells got their own frames and
  ;; promptly became invisible: their nodes are durable and replayable, and
  ;; nothing could show them. A stack you cannot look at is a worse deal
  ;; than no stack.
  (define (context-frames state)
    (let loop ([rest (state-entities state 'work-attempt)]
               [seen '()]
               [out '()])
      (if (null? rest)
          (reverse out)
          (let* ([work (car rest)]
                 [lineage (entity-field work 'lineage)])
            (if (member lineage seen)
                (loop (cdr rest) seen out)
                (loop
                 (cdr rest)
                 (cons lineage seen)
                 (cons
                  (let ([head (state-context-head state lineage)])
                    `(frame
                      ,lineage
                      (cell ,(entity-id work))
                      (kind ,(entity-field work 'cell-kind))
                      (head ,head)
                      (nodes
                       ,(length (context-path state lineage head)))))
                  out)))))))

  ;; LINEAGE selects which frame to walk; absent, the session's own.
  (define (client-context runtime . maybe-lineage)
    ;; Validated like every other optional argument in the tree. Without
    ;; this a second argument was silently discarded and a typo answered
    ;; `(context 1 (lineage "typo") (head #f) ... (path ()))` -- a
    ;; well-formed report that a frame nobody has ever had is empty.
    (ensure 'client-context
            (or (null? maybe-lineage)
                (and (null? (cdr maybe-lineage))
                     (valid-id? (car maybe-lineage))))
            "lineage must be a single identifier when supplied"
            maybe-lineage)
    (let* ([state (runtime-state runtime)]
           [session
            (state-entity
             state 'session (state-session-id state))])
      (if (not session)
          '(context uninitialized)
          (let* ([lineage
                  (if (null? maybe-lineage)
                      (entity-field session 'lineage)
                      (car maybe-lineage))]
                 [head (state-context-head state lineage)])
            `(context
              2
              (lineage ,lineage)
              (head ,head)
              (frames
               ,@(bounded-section
                  (context-frames state) context-frames-bound))
              ;; The tail, as everywhere else: an operator reads the end of a
              ;; frame, and a fork point is usually counted back from it.
              ;; `nom events` remains the complete record for the rest.
              (path
               ,@(bounded-section
                  (map entity-summary
                       (context-path state lineage head))
                  context-path-bound))
              (pins
               ,@(bounded-section
                  (map entity-summary (state-entities state 'pin))
                  context-pins-bound))
              (folds
               ,@(bounded-section
                  (map entity-summary
                       (state-entities state 'fold-request))
                  context-folds-bound)))))))

  (define (client-cost runtime)
    (let* ([state (runtime-state runtime)]
           [session
            (state-entity
             state 'session (state-session-id state))]
           [budget
            (and session
                 (state-entity
                  state 'budget (entity-field session 'budget)))])
      `(cost
        2
        (budget ,(and budget (entity-summary budget)))
        (reservations
         ,@(bounded-section
            (map entity-summary
                 (state-entities state 'reservation))
            cost-section-bound))
        (usage
         ,@(bounded-section
            (map entity-summary
                 (state-entities state 'usage))
            cost-section-bound)))))

  ;; The outcome projection, over the same cursor as `client-events`.
  ;;
  ;; ASSUMPTIONS.md A10: a trajectory that can only be reached from inside a
  ;; Scheme process is not an evaluable object, it is an internal record.
  ;; Meta-Harness's proposer beats scalar-reward search because it reads raw
  ;; traces off a filesystem; nom's event log is a strictly better substrate --
  ;; causally ordered, receipted, byte-replayable -- and until it can be handed
  ;; out, none of that is available to a verifier, a benchmark, or a person.
  ;; This is a read: it opens nothing, decides nothing, and appends nothing.
  (define (client-trajectory runtime after-sequence)
    (ensure 'client-trajectory
            (and (integer? after-sequence)
                 (>= after-sequence 0))
            "invalid step cursor"
            after-sequence)
    (trajectory->datum
     (trajectory-of (runtime-state runtime))
     after-sequence))

  ;; How many events one projection carries. The window exists because the
  ;; projection is canonical data and canonical data is bounded -- by node
  ;; count and by bytes, deliberately, since durable data that can grow
  ;; without limit is the thing this vocabulary refuses.
  ;;
  ;; This projection did grow without limit. It mapped every event in the
  ;; store, so a long session produced a datum over the canonical bounds,
  ;; `canonical-string' refused to render it, and the CLI fell back to
  ;; printing the whole thing escaped inside an error string. The store was
  ;; fine and every individual event was canonical; only the unbounded
  ;; wrapper was not. A session became unreadable exactly when there was
  ;; most to read -- observed on a 1114-event delegating run whose dump came
  ;; to 1,012,335 bytes against a 1 MiB limit.
  ;;
  ;; A cursor was already in the signature. Now it is load-bearing: a full
  ;; page ends with `(more SEQUENCE)', which is the argument to pass back to
  ;; read the next one, and a final page ends with `(more #f)'.
  ;; Two caps, because the count alone was never the bound that binds. A page
  ;; of 256 tool results carrying diagnostics is over the limit the window
  ;; exists to respect, and the failure is the same one described above: the
  ;; projection renders as an escaped error string. The count keeps pages a
  ;; predictable size for a reader; the budget is what keeps them legal.
  (define client-events-window 256)

  ;; A page is a whole response rather than a section of one, so it may spend
  ;; nearly the whole-datum budget -- but not all of it. It sits inside
  ;; `(events 1 CURSOR (...) (more N))', so the eighth left over is the
  ;; wrapper's room.
  (define events-page-bound
    (- canonical-byte-limit (div canonical-byte-limit 8)))

  ;; Four parts of this report grow without limit and never shrink: a frame's
  ;; path gains a node per turn, the frame LISTING gains a row per cell --
  ;; `fork` adds one per invocation -- and pins and folds accumulate with the
  ;; session. It was the events projection's defect exactly, in the sibling
  ;; function, and it had the same ending: past the canonical bound the report
  ;; stops rendering and `nom context` prints the whole thing escaped inside
  ;; an error string. A session becomes unreadable when there is most to read.
  ;;
  ;; This is a whole response rather than a section of a snapshot, so the four
  ;; share what a page of events gets. The path takes half because it is what
  ;; the verb is for and what carries artifact refs; the listing a quarter;
  ;; pins and folds an eighth each. They sum to `events-page-bound' exactly,
  ;; and the eighth it already holds back is this report's wrapper room.
  (define context-path-bound (div events-page-bound 2))
  (define context-frames-bound (div events-page-bound 4))
  (define context-pins-bound (div events-page-bound 8))
  (define context-folds-bound (div events-page-bound 8))

  ;; One event may legally cost the whole canonical budget by itself: a
  ;; `provider-report' is bounded by `canonical-datum?' and by nothing
  ;; tighter. `bounded-head' keeps one entry unconditionally -- it must, or a
  ;; page of nothing stalls the cursor and paging never terminates -- so an
  ;; event that does not fit a page ALONE came back whole and put the page
  ;; over the limit. That is the unrenderable projection this window exists to
  ;; prevent, surviving in the one case a budget cannot help with: the entry
  ;; is too big whatever the budget.
  ;;
  ;; It cannot be rendered and it cannot be skipped, so it is rendered as its
  ;; own absence. A reader gets the sequence to go look up and the size that
  ;; disqualified it, the page stays legal, and the cursor advances past it.
  (define (page-datum event)
    (let ([datum (event->datum event)])
      (let-values ([(nodes bytes) (canonical-cost datum)])
        (if (and nodes
                 (<= nodes (node-budget events-page-bound))
                 (<= bytes events-page-bound))
            datum
            `(event-elided ,(event-sequence event) ,nodes ,bytes)))))

  (define (client-events runtime after-sequence)
    (ensure 'client-events
            (and (integer? after-sequence)
                 (>= after-sequence 0))
            "invalid event cursor"
            after-sequence)
    (let*-values
        ([(pending)
          (filter
           (lambda (event)
             (> (event-sequence event) after-sequence))
           (state-events (runtime-state runtime)))]
         [(counted) (take-up-to client-events-window pending)]
         [(page ignored-dropped)
          (bounded-head (map page-datum counted) events-page-bound)])
      `(events
        1
        ,after-sequence
        ,page
        ;; `bounded-head' keeps a PREFIX, so the last event that made the
        ;; page sits at the same index in `counted' as in `page'.
        (more
         ,(and (> (length pending) (length page))
               (event-sequence
                (list-ref counted (- (length page) 1))))))))

  ;; An approval is only inspectable if the operation it authorizes is visible
  ;; beside it. The approval entity names a proposal; resolving that proposal's
  ;; tool, arguments, effects and containment lets a client show exactly what a
  ;; grant would execute instead of the bare word "waiting". Arguments are
  ;; already bounded: file content and patches are content-addressed refs, so
  ;; this adds a small fixed amount per waiting approval.
  (define (binding-field binding name)
    (and (list? binding)
         (let ([entry (assq name (cddr binding))])
           (and (pair? entry) (cadr entry)))))

  (define (approval-summary state approval)
    (let* ([summary (entity-summary approval)]
           [proposal
            (state-entity state 'proposal (entity-field approval 'proposal))]
           [binding
            (and proposal (entity-field proposal 'execution-binding))]
           [operation
            (if (not proposal)
                '(operation #f)
                `(operation
                  ((tool ,(entity-field proposal 'tool))
                   (schema ,(entity-field proposal 'schema))
                   (args ,(entity-field proposal 'args))
                   (effects ,(binding-field binding 'effects))
                   (containment ,(binding-field binding 'containment)))))])
      `(,@(list-head summary 4)
        ,(append (list-ref summary 4) (list operation)))))

  (define (client-pending runtime)
    (let ([state (runtime-state runtime)])
      `(pending
        2
        (approvals
         ,(map
           (lambda (entity) (approval-summary state entity))
           (filter
            (lambda (entity)
              (eq? (entity-state entity) 'waiting))
            (state-entities state 'approval))))
        (questions
         ,(map
           entity-summary
           (filter
            (lambda (entity)
              (eq? (entity-state entity) 'open))
            (state-entities state 'question))))
        (in-doubt
         ,(map
           entity-summary
           (filter
            (lambda (entity)
              (eq? (entity-state entity) 'in-doubt))
            (state-entities state 'effect-attempt))))
        (unsettled
         ,(map
           entity-summary
           (filter
            (lambda (entity)
              (eq? (entity-state entity) 'unsettled))
            (state-entities state 'reservation)))))))

  ;; The input id is the idempotency key: store-submit! applies an id at most
  ;; once and reports a content-identical resubmission as a duplicate. That
  ;; guarantee is only reachable by a client that can reuse the id, and a
  ;; client whose reply was lost cannot otherwise tell an applied input from an
  ;; unapplied one. Minting a fresh id to try again is precisely what turns one
  ;; user intent into two durable ones, so the client needs to be able to ask
  ;; what became of the id it already used. The payload is deliberately not
  ;; projected; the caller is resolving its own submission and needs only
  ;; whether it landed and what it was told at the time.
  (define (client-input-status runtime input-id)
    (let ([binding (store-input-binding (runtime-store runtime) input-id)])
      (if binding
          `(input-status
            ,input-id
            applied
            ,(list-ref binding 5)
            ,(list-ref binding 6)
            ,(list-ref binding 8))
          `(input-status ,input-id absent))))

  ;; One client read should describe one replayed state.  In particular, the
  ;; TUI must not combine chat from one head with approvals or development
  ;; entries from a later head merely because it launched several processes.
  (define (client-snapshot runtime)
    `(snapshot
      1
      ,(client-chat runtime)
      ,(client-development runtime)
      ,(client-status runtime)
      ,(client-cost runtime)
      ,(client-pending runtime)))
  )
