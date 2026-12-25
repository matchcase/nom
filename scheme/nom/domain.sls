(library (nom domain)
  (export make-empty-state
          state?
          state-session-id
          state-head-sequence
          state-event-count
          state-entity
          state-entities
          state-obligation
          state-context-head
          state-events
          ready-obligations
          canonical-state
          protocol-entity?
          active-protocol-entity?
          active-protocol-projection
          make-entity
          entity?
          entity->datum
          datum->entity
          entity-kind
          entity-id
          entity-revision
          entity-state
          entity-fields
          entity-field
          entity-set
          entity-change-state
          allowed-entity-kind?
          entity-kind-horizon
          entity-kinds
          entity-states
          make-transition
          transition?
          transition-result
          transition-event-payloads
          transition-obligation-specs
          make-obligation-spec
          obligation-spec?
          materialize-transition
          batch?
          batch-id
          batch-events
          batch-result
          batch->datum
          datum->batch
          event?
          event->datum
          datum->event
          event-session
          event-sequence
          event-id
          event-batch-id
          event-batch-index
          event-batch-count
          event-causes
          event-payload
          event-digest
          apply-event
          apply-batch
          replay-batches
          validate-projection
          obligation?
          obligation-id
          obligation-cause
          obligation-kind
          obligation-payload
          obligation-state
          obligation-created-sequence
          obligation-consumed-sequence
          world-oid?
          world-datum?)
  (import (chezscheme) (nom base))

  ;; The state uses one immutable entity table because every durable variant has
  ;; the same identity/revision/CAS behavior. The schema below is closed: a
  ;; generic representation does not mean arbitrary entity kinds or states.
  (define-record-type (state make-state state?)
    (fields
     (immutable session-id state-session-id)
     (immutable head-sequence state-head-sequence)
     (immutable entities raw-state-entities)
     (immutable obligations state-obligations)
     (immutable context-heads state-context-heads)
     (immutable event-ids state-event-ids)
     (immutable events-reverse state-events-reverse)))

  (define-record-type (transition raw-make-transition transition?)
    (fields
     (immutable result transition-result)
     (immutable event-payloads transition-event-payloads)
     (immutable obligation-specs transition-obligation-specs)))

  (define-record-type
      (obligation-spec raw-make-obligation-spec obligation-spec?)
    (fields
     (immutable cause-offset obligation-spec-cause-offset)
     (immutable kind obligation-spec-kind)
     (immutable payload obligation-spec-payload)))

  (define-record-type batch
    (fields id events result))

  (define-record-type (entity raw-make-entity entity?)
    (fields
     (immutable kind entity-kind)
     (immutable id entity-id)
     (immutable revision entity-revision)
     (immutable state entity-state)
     (immutable fields entity-fields)))

  (define-record-type (event raw-make-event event?)
    (fields
     (immutable session event-session)
     (immutable sequence event-sequence)
     (immutable id event-id)
     (immutable batch-id event-batch-id)
     (immutable batch-index event-batch-index)
     (immutable batch-count event-batch-count)
     (immutable causes event-causes)
     (immutable payload event-payload)
     (immutable digest event-digest)))

  (define-record-type
      (obligation raw-make-obligation obligation?)
    (fields
     (immutable id obligation-id)
     (immutable cause obligation-cause)
     (immutable kind obligation-kind)
     (immutable payload obligation-payload)
     (immutable state obligation-state)
     (immutable created-sequence obligation-created-sequence)
     (immutable consumed-sequence obligation-consumed-sequence)))

  (define entity-schemas
    '((session
       (active closing closed)
       (workspace init-artifact lineage policy budget route-revision))
      (scope
       (active cancellation-requested stopped)
       (session parent reason))
      (message
       (committed)
       (scope role channel artifact context-node reply-to))
      (reaction
       (active removed)
       (message scope emoji principal reason))
      (work-request
       (open verifying completed failed cancelled)
       (scope origin goal-artifact verification budget-ceiling attempts
              terminal-reason))
      ;; LINEAGE is the cell's stack frame. A root cell writes to the
      ;; session's lineage; a delegated cell gets its own, so its working
      ;; history accumulates in its own frame instead of the caller's.
      ;; WORLD is the cell's filesystem, as LINEAGE is its context. #f means
      ;; the session's own workspace, which is every cell today; a position
      ;; from a receipt means the cell runs in a mount of that world instead.
      ;; The two fields are the same idea over two DAGs -- a frame is a
      ;; position in the context-node chain, a world is one in git's object
      ;; graph. research/THREE-FORKS.md.
      ;;
      ;; ENVIRONMENT is the cell's premise set, and it is a third such
      ;; position: the assumptions the cell's work is allowed to rest on.
      ;; A cell opened by the session itself runs in the empty root; a fork
      ;; may name a recorded environment or extend the root with premises
      ;; the session already holds. research/ASSUMPTION-AUTHORITY.md.
      (work-attempt
       (running completed failed cancelled)
       (request scope continuation cell-kind route context-policy allocation
                lineage world environment waiting-await pending-tools artifacts
                terminal-reason))
      (workflow-cont
       (pending consumed)
       (attempt on-success on-failure on-cancel consumed-branch consumed-by))
      (await
       (waiting consumed cancelled)
       (scope owner-kind owner-id awaited target created-by outcome consumed-by))
      ;; CONTEXT-HEAD records where the caller was when it made the call --
      ;; the call site. Children stopped inheriting it when delegated cells
      ;; got their own frames, so nothing reads it today; it is kept because
      ;; it is the one place the fork point is directly addressable rather
      ;; than recoverable by replaying the caller's frame to the join's
      ;; sequence.
      (join
       (waiting released cancelled)
       (scope parent-attempt children context-head stimulus-artifact outcomes
              on-release on-cancel released-by))
      (provider-attempt
       (planned prepared started completed failed cancelled-before-start
                cancelled-after-start lost)
       (scope consumer-kind consumer-id route adapter model request-artifact
              context-head prefix-key reservation next outcome
              usage start-obligation terminal-event))
      (reservation
       (reserved settled unsettled reconciled released)
       (scope request attempt provider-attempt reserved-micros
              settled-micros usage evidence reason))
      (proposal
       (raw invalid validated awaiting-approval denied authorized resolved
            rejected)
       (scope work provider tool schema raw-artifact args execution-binding
              approval authorization effect rejection outcome))
      (approval
       (waiting granted denied expired revoked)
       (scope proposal execution-digest allowed-principals expires-at
              decided-by decision reason))
      (authorization
       (available consumed revoked expired)
       (scope proposal execution-digest approval single-use consumed-by reason))
      (effect-attempt
       (prepared aborted-before-start started observed in-doubt reconciled)
       (scope work proposal authorization await execution-digest adapter
              containment footprint preconditions start-obligation outcome
              receipt reconciliation))
      (context-node
       (committed)
       (lineage parent segment-kind artifact author trust roles provenance
                token-estimate source))
      (pin
       (active superseded)
       (scope target value-artifact policy-revision superseded-by))
      (fold-request
       (requested generating candidate activated rejected failed superseded)
       (scope lineage anchor nodes source-head source-key source-digest frontier
              covered-pin-digest pin-policy limits provider candidate
              summary-node route configuration-generation attempt
              retry-class retry-after-ms manual-generation
              reason))
      ;; A promotion is the recorded decision that a forked cell's world
      ;; replaces the session's -- the merge made a command, per
      ;; research/THREE-FORKS.md §5. BASE is the world the cell forked from,
      ;; TARGET its final receipt world; the runtime refuses unless the
      ;; session's world is still BASE, which is what makes the apply clean
      ;; by construction (research/PROMOTE-AUTHORITY.md). States: requested,
      ;; then landed or refused.
      (promotion
       (requested landed refused)
       (scope cell base target landed-world reason))
      (route
       (active superseded)
       (work-kind provider adapter endpoint-scope model api-format
                  context-policy tools output-limit pricing split-policy selection
                  version superseded-by))
      (policy
       (active superseded)
       (version rules adapters approval-defaults superseded-by))
      (budget
       (active exhausted)
       (session-ceiling reserved settled unsettled currency reason))
      (verification
       (pending running passed failed cancelled)
       (request work contract evidence reason))
      (assessment
       (recorded)
       (subject head-sequence judge criteria score evidence))
      ;; A premise a cell reasons from: durable, defeasible, retractable.
      ;; Different cells may hold different premise sets at once, which is
      ;; why this is not a pin. `reason` is #f while held.
      ;; research/ASSUMPTION-AUTHORITY.md.
      (assumption
       (held retracted)
       (scope proposition author reason))
      ;; A position in the assumption DAG: a parent environment plus the
      ;; assumption ids this one adds. A cell's `environment` names one; a
      ;; fork may inherit, name, or extend one. Immutable once created.
      (environment
       (active)
       (parent assumptions))
      (question
       (open answered cancelled)
       (scope await event artifact response-event response-artifact reason))
      (usage
       (recorded)
       (provider-attempt prefix-key input-tokens cache-read-tokens
                         cache-write-tokens output-tokens cost-micros latency-ms
                         provider-report))
      ;; WORLD is the position this effect left the workspace in -- a tree
      ;; oid and the artifacts that rebuild it -- or #f for an effect that did
      ;; not touch it. `before` and `after` carry digests, which prove a world
      ;; did not move and cannot name or rebuild one; this is the field a
      ;; second future can be opened at. research/WORLD-AUTHORITY.md.
      (receipt
       (recorded)
       (effect execution-digest outcome output-artifact before after usage
               reconciliation-class world))
      (artifact
       (available unavailable)
       (digest length mime reason))))

  ;; A closed vocabulary (ARCHITECTURE.md 2a): `allowed-entity-kind?' refuses
  ;; anything not in `entity-schemas', and the closed-schema decode refuses any
  ;; field not declared for its kind. That strictness is what makes replay
  ;; trustworthy, and it is also what makes the deletion below total.
  (define entity-kind-horizon
    (string-append
     "entity-schemas fixes what nom can hold a fact about. Three classes of "
     "fact are inexpressible. (1) A retraction. Every kind here is a thing "
     "that happened; a later entity can supersede an earlier one, and pin and "
     "route both do. A justification-carrying, retractable belief "
     "is now the `assumption' kind, so a "
     "premise can be recorded and withdrawn. The environment that holds it "
     "and the cascade that reaches what was built on it are the next step "
     "(research/ASSUMPTION-AUTHORITY.md). What remains inexpressible is the "
     "retraction of an arbitrary observation, which a receipt should not "
     "have. "
     "(2) A graded judgement with authority. The `verification' kind records a "
     "contract being run and its boolean verdict; the `assessment' kind "
     "records a judgement formed after the fact -- a judge, a criteria "
     "datum, a score datum, over the trajectory as of a named sequence -- "
     "so an after-the-fact reading is now statable, which is the half of "
     "the old absence (ASSUMPTIONS.md A10) that a kind could discharge. "
     "What no kind holds is an assessment anything *acts on*: no reducer "
     "path reads one, no aggregate weighs one, and two assessments of the "
     "same subject by different judges are not comparable by anything "
     "recorded here. Score and criteria are opaque canonical data, so the "
     "store asserts who judged what and when, never what the numbers mean. "
     "(3) An actor "
     "who is not the model, the runtime or a principal. A reviewer, a peer "
     "agent, a scheduler, an upstream caller: each would need identity, "
     "budget and lifetime, and A4 bundles all three into the one session."))

  ;; A closed vocabulary that cannot be enumerated cannot be audited, and an
  ;; unauditable horizon is a horizon nobody will notice going stale. This is
  ;; the census `allowed-entity-kind?' answers one question at a time.
  (define (entity-kinds) (map car entity-schemas))

  ;; The same census one level down. `allowed-state?' answers "is this state
  ;; legal for this kind", which is the question the decode asks; this answers
  ;; "what states does this kind have", which is the question an audit asks.
  ;; Without it, anything reasoning about a kind's lifecycle -- the trajectory's
  ;; fault and settled tables, the unknown-state audit in `vocabulary-tests' --
  ;; has to hand-copy the states, and a hand-copied vocabulary drifts silently
  ;; from the one that is enforced.
  (define (entity-states kind)
    (let ([schema (schema-for kind)])
      (and schema (car schema))))

  (define (schema-for kind)
    (cond
     [(assq kind entity-schemas) => cdr]
     [else #f]))

  (define (allowed-entity-kind? kind)
    (and (symbol? kind) (schema-for kind) #t))

  (define (allowed-state? kind state)
    (let ([schema (schema-for kind)])
      (and schema (memq state (car schema)) #t)))

  (define (required-fields kind)
    (cadr (schema-for kind)))

  (define (field-entry? value)
    (and (list? value)
         (= (length value) 2)
         (symbol? (car value))
         (canonical-datum? (cadr value))))

  (define (field-name<? left right)
    (string<? (symbol->string (car left))
              (symbol->string (car right))))

  (define (unique-symbols? values)
    (let loop ([rest values] [seen '()])
      (cond
       [(null? rest) #t]
       [(memq (car rest) seen) #f]
       [else (loop (cdr rest) (cons (car rest) seen))])))

  (define (normalize-fields who kind fields)
    (ensure who (list? fields) "fields must be a list" fields)
    (ensure who
            (for-all field-entry? fields)
            "invalid entity field"
            fields)
    (let ([sorted (list-sort field-name<? fields)]
          [required
           (list-sort
            (lambda (left right)
              (string<? (symbol->string left)
                        (symbol->string right)))
            (required-fields kind))])
      (ensure who
              (equal? (map car sorted) required)
              "entity fields do not match the closed schema"
              kind
              (map car sorted)
              'required
              required)
      (ensure who
              (unique-symbols? (map car sorted))
              "duplicate entity field"
              fields)
      sorted))

  (define (make-entity kind id revision state fields)
    (ensure 'make-entity
            (allowed-entity-kind? kind)
            "unknown entity kind"
            kind)
    (require-id 'make-entity id)
    (ensure 'make-entity
            (and (integer? revision) (exact? revision) (>= revision 0))
            "invalid entity revision"
            revision)
    (ensure 'make-entity
            (allowed-state? kind state)
            "invalid state for entity kind"
            kind
            state)
    (raw-make-entity
     kind
     id
     revision
     state
     (normalize-fields 'make-entity kind fields)))

  (define (entity->datum value)
    (require-entity 'entity->datum value)
    `(entity
      ,(entity-kind value)
      ,(entity-id value)
      ,(entity-revision value)
      ,(entity-state value)
      ,(entity-fields value)))

  (define (datum->entity value)
    (guard
        [condition (else #f)]
      (if (entity? value)
          value
          (match-tagged-list
           value
           [(entity kind id revision state fields)
            (make-entity
             kind id revision state
             ;; A3 step 3 added `selection` to the closed route schema. Routes
             ;; serialized before that step carry no such field; they meant the
             ;; pre-step default, which `selection-summarized` aliases
             ;; byte-for-byte until step 5 deletes the fold pre-pass.
             (if (and (eq? kind 'route) (not (assq 'selection fields)))
                 (cons '(selection selection-summarized) fields)
                 fields))]
           [else #f]))))

  (define (require-entity who value)
    (ensure who (entity? value) "invalid entity" value)
    value)

  (define (entity-field value name)
    (require-entity 'entity-field value)
    (let ([entry (assq name (entity-fields value))])
      (if entry
          (cadr entry)
          (error 'entity-field
                 "field is not in the entity schema"
                 (entity-kind value)
                 name))))

  (define (fields-set fields name value)
    (ensure 'entity-set
            (canonical-datum? value)
            "field value is not canonical"
            value)
    (ensure 'entity-set
            (assq name fields)
            "field is not in the entity schema"
            name)
    (map
     (lambda (entry)
       (if (eq? (car entry) name)
           (list name value)
           entry))
     fields))

  (define (entity-set value . updates)
    (require-entity 'entity-set value)
    (ensure 'entity-set
            (even? (length updates))
            "updates must be field/value pairs"
            updates)
    (let loop ([rest updates] [fields (entity-fields value)])
      (if (null? rest)
          (make-entity
           (entity-kind value)
           (entity-id value)
           (+ (entity-revision value) 1)
           (entity-state value)
           fields)
          (loop
           (cddr rest)
           (fields-set fields (car rest) (cadr rest))))))

  (define (entity-change-state value new-state . updates)
    (require-entity 'entity-change-state value)
    (ensure 'entity-change-state
            (allowed-state? (entity-kind value) new-state)
            "invalid state for entity kind"
            (entity-kind value)
            new-state)
    (let ([updated
           (if (null? updates)
               value
               (apply entity-set value updates))])
      (make-entity
       (entity-kind updated)
       (entity-id updated)
       (if (null? updates)
           (+ (entity-revision updated) 1)
           (entity-revision updated))
       new-state
       (entity-fields updated))))

  (define legal-state-transitions
    '((session
       (active closing)
       (closing closed))
      (scope
       (active cancellation-requested)
       (active stopped)
       (cancellation-requested stopped))
      (work-request
       (open verifying)
       (open completed)
       (open failed)
       (open cancelled)
       (verifying completed)
       (verifying failed)
       (verifying cancelled))
      (work-attempt
       (running completed)
       (running failed)
       (running cancelled))
      (workflow-cont
       (pending consumed))
      (await
       (waiting consumed)
       (waiting cancelled))
      (join
       (waiting released)
       (waiting cancelled))
      (provider-attempt
       (planned prepared)
       (planned cancelled-before-start)
       (planned failed)
       (prepared started)
       (prepared cancelled-before-start)
       (started completed)
       (started failed)
       (started cancelled-after-start)
       (started lost))
      (reservation
       (reserved settled)
       (reserved unsettled)
       (reserved released)
       (unsettled reconciled)
       (unsettled released))
      (proposal
       (raw invalid)
       (raw validated)
       (invalid rejected)
       (validated awaiting-approval)
       (validated denied)
       (validated authorized)
       (awaiting-approval denied)
       (awaiting-approval authorized)
       (denied rejected)
       (authorized resolved)
       (authorized rejected))
      (approval
       (waiting granted)
       (waiting denied)
       (waiting expired)
       (waiting revoked)
       (granted revoked))
      (authorization
       (available consumed)
       (available revoked)
       (available expired))
      (effect-attempt
       (prepared aborted-before-start)
       (prepared started)
       (started observed)
       (started in-doubt)
       (in-doubt reconciled))
      (promotion
       (requested landed)
       (requested refused))
      (pin
       (active superseded))
      (fold-request
       (requested generating)
       (requested failed)
       (requested superseded)
       (generating candidate)
       (generating failed)
       (generating superseded)
       (candidate activated)
       (candidate rejected)
       (candidate failed)
       (candidate superseded))
      (route
       (active superseded))
      (policy
       (active superseded))
      (budget
       (active exhausted))
      (verification
       (pending running)
       (pending cancelled)
       (running passed)
       (running failed)
       (running cancelled))
      (question
       (open answered)
       (open cancelled))
      (reaction
       (active removed))
      (assumption
       (held retracted))
      (artifact
       (available unavailable))))

  (define immutable-kinds
    '(message context-node usage receipt assessment environment))

  (define same-state-mutable-fields
    '((session policy route-revision)
      (scope reason)
      (work-request attempts terminal-reason)
      (work-attempt
       waiting-await pending-tools artifacts allocation terminal-reason)
      (join outcomes released-by)
      (provider-attempt next usage start-obligation terminal-event outcome)
      (budget reserved settled unsettled reason)
      (proposal approval authorization effect rejection outcome)
      (fold-request
       provider candidate summary-node retry-class retry-after-ms
       manual-generation reason)))

  (define (changed-field-names old new)
    (filter-map
     (lambda (entry)
       (let ([new-entry (assq (car entry) (entity-fields new))])
         (and (not (equal? (cadr entry) (cadr new-entry)))
              (car entry))))
     (entity-fields old)))

  (define (same-state-amendment? old new)
    (let ([entry (assq (entity-kind old) same-state-mutable-fields)]
          [changed (changed-field-names old new)])
      (and entry
           (pair? changed)
           (for-all
            (lambda (name) (memq name (cdr entry)))
            changed))))

  (define (legal-transition? old new)
    (and (equal? (entity-kind old) (entity-kind new))
         (equal? (entity-id old) (entity-id new))
         (= (+ (entity-revision old) 1) (entity-revision new))
         (not (memq (entity-kind old) immutable-kinds))
         (or
          (and (eq? (entity-state old) (entity-state new))
               (same-state-amendment? old new))
          (let ([kind-transitions
                 (assq (entity-kind old) legal-state-transitions)])
            (and kind-transitions
                 (member
                  (list (entity-state old) (entity-state new))
                  (cdr kind-transitions)))))
         #t))

  (define (make-empty-state session-id)
    (require-id 'make-empty-state session-id)
    (make-state session-id 0 '() '() '() '() '()))

  (define (state-event-count value)
    (length (state-events-reverse value)))

  (define (entity-key kind id)
    (list kind id))

  (define (state-entity value kind id)
    (table-ref (raw-state-entities value) (entity-key kind id)))

  (define (state-entities value . maybe-kind)
    (let ([entities (raw-state-entities value)])
      (if (null? maybe-kind)
          (map cdr (canonical-table entities))
          (begin
            (ensure 'state-entities
                    (null? (cdr maybe-kind))
                    "expected at most one kind")
            (filter
             (lambda (entity)
               (eq? (entity-kind entity) (car maybe-kind)))
             (map cdr (canonical-table entities)))))))

  (define (state-obligation value id)
    (table-ref (state-obligations value) id))

  (define (state-context-head value lineage)
    (table-ref (state-context-heads value) lineage))

  (define (state-events value)
    (reverse (state-events-reverse value)))

  (define (make-obligation id cause kind payload state created consumed)
    (require-id 'make-obligation id)
    (require-id 'make-obligation cause)
    (ensure 'make-obligation (symbol? kind) "invalid obligation kind" kind)
    (ensure 'make-obligation
            (canonical-datum? payload)
            "invalid obligation payload"
            payload)
    (ensure 'make-obligation
            (memq state '(ready consumed))
            "invalid obligation state"
            state)
    (ensure 'make-obligation
            (and (integer? created) (positive? created))
            "invalid obligation creation sequence"
            created)
    (ensure 'make-obligation
            (if (eq? state 'ready)
                (eq? consumed #f)
                (and (integer? consumed) (positive? consumed)))
            "invalid obligation consumption sequence"
            consumed)
    (raw-make-obligation id cause kind payload state created consumed))

  (define (require-obligation who value)
    (ensure who (obligation? value) "invalid obligation" value)
    value)

  (define (obligation->datum value)
    (require-obligation 'obligation->datum value)
    `(obligation
      ,(obligation-id value)
      ,(obligation-cause value)
      ,(obligation-kind value)
      ,(obligation-payload value)
      ,(obligation-state value)
      ,(obligation-created-sequence value)
      ,(obligation-consumed-sequence value)))

  ;; Every kind here must be reachable by a dispatcher: the four adapter-started
  ;; kinds have cases in `drive-obligation!`, and the rest have cases in
  ;; `deliver`. A kind allowed but dispatched nowhere is worse than a kind that
  ;; is rejected -- the obligation is created durably, no handler can consume
  ;; it, and the driver blocks on `unimplemented-obligation` forever. This list
  ;; is the only place that can refuse it, and it should refuse at creation.
  (define allowed-obligation-kinds
    '(compile-provider-request
      provider-dispatch
      apply-provider-next
      validate-proposal
      apply-grant
      effect-dispatch
      resume-provider
      finish-work
      run-verification
      close-request
      cancel-work
      cancel-await
      cancel-fold
      validate-fold-candidate
      run-promotion
      start-children
      evaluate-join
      continue-after-user
      continue-after-approval
      close-scope))

  (define (ready-obligations value)
    (list-sort
     (lambda (left right)
       (or (< (obligation-created-sequence left)
              (obligation-created-sequence right))
           (and (= (obligation-created-sequence left)
                   (obligation-created-sequence right))
                (string<? (obligation-id left)
                          (obligation-id right)))))
     (filter
      (lambda (obligation)
        (eq? (obligation-state obligation) 'ready))
      (table-values (state-obligations value)))))

  (define (event-preimage session sequence event-id batch-id index count
                          causes payload)
    `(nom-event 1
                ,session
                ,sequence
                ,event-id
                ,batch-id
                ,index
                ,count
                ,causes
                ,payload))

  (define (make-event session sequence batch-id index count causes payload)
    (require-id 'make-event session)
    (require-id 'make-event batch-id)
    (ensure 'make-event
            (and (integer? sequence) (positive? sequence))
            "invalid event sequence"
            sequence)
    (ensure 'make-event
            (and (integer? index) (>= index 0) (< index count))
            "invalid batch index/count"
            index
            count)
    (ensure 'make-event
            (and (list? causes)
                 (for-all
                  (lambda (cause)
                    (and (list? cause)
                         (= (length cause) 2)
                         (memq (car cause) '(input event))
                         (valid-id? (cadr cause))))
                  causes))
            "invalid event causes"
            causes)
    (ensure 'make-event
            (canonical-datum? payload)
            "event payload is not canonical"
            payload)
    (let* ([event-id
            (string-append session ":e" (number->string sequence))]
           [preimage
            (event-preimage
             session sequence event-id batch-id index count causes payload)]
           [digest (domain-hash 'nom.event.v1 preimage)])
      (raw-make-event
       session sequence event-id batch-id index count causes payload digest)))

  (define (event->datum value)
    (require-event 'event->datum value)
    `(event 1
            ,(event-session value)
            ,(event-sequence value)
            ,(event-id value)
            ,(event-batch-id value)
            ,(event-batch-index value)
            ,(event-batch-count value)
            ,(event-causes value)
            ,(event-payload value)
            ,(event-digest value)))

  (define (datum->event value)
    (guard
        [condition (else #f)]
      (if (event? value)
          value
          (match-tagged-list
           value
           [(event version session sequence event-id-value batch-id-value
                   index count causes payload digest)
            (and
             (= version 1)
             (let ([rebuilt
                    (make-event
                     session sequence batch-id-value index count
                     causes payload)])
               (and
                (string=? event-id-value (event-id rebuilt))
                (string=? digest (event-digest rebuilt))
                rebuilt)))]
           [else #f]))))

  (define (require-event who value)
    (ensure who (event? value) "invalid event" value)
    value)

  (define (normalize-event-payload payload)
    (match-tagged-list
     payload
     [(entity-created entity-value)
      (let ([entity
             (if (entity? entity-value)
                 entity-value
                 (datum->entity entity-value))])
        (ensure 'make-transition entity "invalid created entity" entity-value)
        `(entity-created ,(entity->datum entity)))]
     [(entity-transitioned expected-revision entity-value)
      (let ([entity
             (if (entity? entity-value)
                 entity-value
                 (datum->entity entity-value))])
        (ensure 'make-transition
                (and (integer? expected-revision)
                     (>= expected-revision 0)
                     entity)
                "invalid transitioned entity"
                payload)
        `(entity-transitioned
          ,expected-revision
          ,(entity->datum entity)))]
     [else payload]))

  (define (make-transition result event-payloads obligation-specs)
    (ensure 'make-transition
            (canonical-datum? result)
            "transition result is not canonical"
            result)
    (let ([normalized (map normalize-event-payload event-payloads)])
      (ensure 'make-transition
              (and (pair? normalized)
                   (for-all canonical-datum? normalized))
              "transition must contain canonical event payloads"
              normalized)
      (ensure 'make-transition
              (and (list? obligation-specs)
                   (for-all obligation-spec? obligation-specs))
              "invalid obligation specifications"
              obligation-specs)
      (raw-make-transition result normalized obligation-specs)))

  (define (make-obligation-spec cause-offset kind payload)
    (ensure 'make-obligation-spec
            (and (integer? cause-offset) (>= cause-offset 0))
            "invalid cause offset"
            cause-offset)
    (ensure 'make-obligation-spec
            (memq kind allowed-obligation-kinds)
            "unknown obligation kind"
            kind)
    (ensure 'make-obligation-spec
            (canonical-datum? payload)
            "obligation payload is not canonical"
            payload)
    (raw-make-obligation-spec cause-offset kind payload))

  (define (materialize-transition value input-id transition)
    (ensure 'materialize-transition
            (state? value)
            "expected state"
            value)
    (require-id 'materialize-transition input-id)
    (ensure 'materialize-transition
            (transition? transition)
            "expected transition"
            transition)
    (let* ([payloads (transition-event-payloads transition)]
           [specs (transition-obligation-specs transition)]
           [domain-count (length payloads)]
           [total (+ domain-count (length specs))]
           [first-sequence (+ (state-head-sequence value) 1)]
           [batch-id-value
            (string-append
             (state-session-id value)
             ":b"
             (number->string first-sequence))]
           [domain-events
            (let loop ([rest payloads] [index 0] [result '()])
              (if (null? rest)
                  (reverse result)
                  (loop
                   (cdr rest)
                   (+ index 1)
                   (cons
                    (make-event
                     (state-session-id value)
                     (+ first-sequence index)
                     batch-id-value
                     index
                     total
                     `((input ,input-id))
                     (car rest))
                    result))))]
           [domain-event-vector (list->vector domain-events)]
           [obligation-events
            (let loop ([rest specs] [ordinal 0] [result '()])
              (if (null? rest)
                  (reverse result)
                  (let* ([spec (car rest)]
                         [offset (obligation-spec-cause-offset spec)])
                    (ensure 'materialize-transition
                            (< offset domain-count)
                            "obligation cause offset is outside transition"
                            offset)
                    (let* ([cause-event
                            (vector-ref domain-event-vector offset)]
                           [cause-id (event-id cause-event)]
                           [obligation-id-value
                            (string-append
                             cause-id
                             ":o"
                             (number->string ordinal))]
                           [index (+ domain-count ordinal)])
                      (loop
                       (cdr rest)
                       (+ ordinal 1)
                       (cons
                        (make-event
                         (state-session-id value)
                         (+ first-sequence index)
                         batch-id-value
                         index
                         total
                         `((event ,cause-id))
                         `(obligation-created
                           ,obligation-id-value
                           ,cause-id
                           ,ordinal
                           ,(obligation-spec-kind spec)
                           ,(obligation-spec-payload spec)))
                        result))))))]
           [events (append domain-events obligation-events)])
      (make-batch
       batch-id-value
       events
       (transition-result transition))))

  (define (batch->datum value)
    (ensure 'batch->datum (batch? value) "expected batch" value)
    `(batch
      1
      ,(batch-id value)
      ,(batch-result value)
      ,(map event->datum (batch-events value))))

  (define (datum->batch value)
    (match-tagged-list
     value
     [(batch version id result event-data)
      (let ([events
             (and
              (= version 1)
              (valid-id? id)
              (canonical-datum? result)
              (pair? event-data)
              (map datum->event event-data))])
        (ensure 'datum->batch
                (and events (for-all event? events))
                "invalid durable batch"
                value)
        (let ([batch-value (make-batch id events result)])
          (validate-batch-shape batch-value)
          batch-value))]
     [else
      (error 'datum->batch "invalid durable batch" value)]))

  (define (event-known? value id)
    (table-has? (state-event-ids value) id))

  (define (validate-event-causes value event)
    (for-each
     (lambda (cause)
       (case (car cause)
         [(input) (void)]
         [(event)
          (ensure 'apply-event
                  (event-known? value (cadr cause))
                  "event refers to a future or missing cause"
                  (event-id event)
                  cause)]
         [else (error 'apply-event "invalid cause" cause)]))
     (event-causes event)))

  (define (state-replace value entities obligations context-heads event)
    (make-state
     (state-session-id value)
     (event-sequence event)
     entities
     obligations
     context-heads
     (table-put (state-event-ids value) (event-id event) #t)
     (cons event (state-events-reverse value))))

  (define (apply-payload value event)
    (let ([payload (event-payload event)])
      (ensure 'apply-event
              (and (pair? payload) (symbol? (car payload)))
              "invalid event payload"
              payload)
      (case (car payload)
        [(entity-created)
         (ensure 'apply-event
                 (= (length payload) 2)
                 "entity-created has wrong shape"
                 payload)
         (let* ([entity (datum->entity (cadr payload))]
                [_ (ensure 'apply-event entity "invalid entity datum" payload)]
                [key (entity-key (entity-kind entity) (entity-id entity))])
           (ensure 'apply-event
                   (zero? (entity-revision entity))
                   "new entity must begin at revision zero"
                   entity)
           (ensure 'apply-event
                   (not (table-has? (raw-state-entities value) key))
                   "entity already exists"
                   key)
           (state-replace
            value
            (table-put (raw-state-entities value) key entity)
            (state-obligations value)
            (state-context-heads value)
            event))]
        [(entity-transitioned)
         (ensure 'apply-event
                 (= (length payload) 3)
                 "entity-transitioned has wrong shape"
                 payload)
         (let* ([expected-revision (cadr payload)]
                [entity (datum->entity (caddr payload))]
                [_ (ensure 'apply-event entity "invalid entity datum" payload)]
                [key (entity-key (entity-kind entity) (entity-id entity))]
                [old (table-ref (raw-state-entities value) key)])
           (ensure 'apply-event old "entity does not exist" key)
           (ensure 'apply-event
                   (= expected-revision (entity-revision old))
                   "entity compare-and-swap revision mismatch"
                   key
                   expected-revision
                   (entity-revision old))
           (ensure 'apply-event
                   (legal-transition? old entity)
                   "illegal entity state transition"
                   old
                   entity)
           (state-replace
            value
            (table-put (raw-state-entities value) key entity)
            (state-obligations value)
            (state-context-heads value)
            event))]
        [(obligation-created)
         (ensure 'apply-event
                 (= (length payload) 6)
                 "obligation-created has wrong shape"
                 payload)
         (let* ([id (cadr payload)]
                [cause (caddr payload)]
                [ordinal (list-ref payload 3)]
                [kind (list-ref payload 4)]
                [obligation-payload-value (list-ref payload 5)]
                [expected-id
                 (string-append cause ":o" (number->string ordinal))]
                [obligation
                 (make-obligation
                  id cause kind obligation-payload-value 'ready
                  (event-sequence event) #f)])
           (ensure 'apply-event
                   (and (integer? ordinal) (>= ordinal 0))
                   "invalid obligation ordinal"
                   ordinal)
           (ensure 'apply-event
                   (string=? id expected-id)
                   "obligation ID is not derived from cause and ordinal"
                   id
                   expected-id)
           (ensure 'apply-event
                   (memq kind allowed-obligation-kinds)
                   "unknown obligation kind"
                   kind)
           (ensure 'apply-event
                   (canonical-datum? obligation-payload-value)
                   "invalid obligation payload"
                   obligation-payload-value)
           (ensure 'apply-event
                   (event-known? value cause)
                   "obligation cause does not exist"
                   cause)
           (ensure 'apply-event
                   (not (table-has? (state-obligations value) id))
                   "obligation already exists"
                   id)
           (state-replace
            value
            (raw-state-entities value)
            (table-put (state-obligations value) id obligation)
            (state-context-heads value)
            event))]
        [(obligation-consumed)
         (ensure 'apply-event
                 (= (length payload) 2)
                 "obligation-consumed has wrong shape"
                 payload)
         (let* ([id (cadr payload)]
                [obligation (state-obligation value id)])
           (ensure 'apply-event obligation "obligation does not exist" id)
           (ensure 'apply-event
                   (eq? (obligation-state obligation) 'ready)
                   "obligation was already consumed"
                   id)
           (let ([consumed
                  (make-obligation
                   id
                   (obligation-cause obligation)
                   (obligation-kind obligation)
                   (obligation-payload obligation)
                   'consumed
                   (obligation-created-sequence obligation)
                   (event-sequence event))])
             (state-replace
              value
              (raw-state-entities value)
              (table-put (state-obligations value) id consumed)
              (state-context-heads value)
              event)))]
        [(context-head-changed)
         (ensure 'apply-event
                 (= (length payload) 4)
                 "context-head-changed has wrong shape"
                 payload)
         (let* ([lineage (cadr payload)]
                [expected (caddr payload)]
                [new-head (cadddr payload)]
                [actual (state-context-head value lineage)]
                [node (and new-head
                           (state-entity value 'context-node new-head))])
           (require-id 'apply-event lineage)
           (ensure 'apply-event
                   (equal? actual expected)
                   "context head compare-and-swap mismatch"
                   lineage
                   expected
                   actual)
           ;; The node must exist. It need not carry this lineage: a head
           ;; is a position in the DAG, and a frame that begins at an
           ;; existing node -- a fork -- names one written elsewhere. See
           ;; `context-path'.
           (when new-head
             (require-id 'apply-event new-head)
             (ensure 'apply-event node "new context head is missing"
                     new-head))
           (state-replace
            value
            (raw-state-entities value)
            (state-obligations value)
            (if new-head
                (table-put (state-context-heads value) lineage new-head)
                (table-remove (state-context-heads value) lineage))
            event))]
        [(fact)
         (ensure 'apply-event
                 (and (= (length payload) 3)
                      (symbol? (cadr payload))
                      (canonical-datum? (caddr payload)))
                 "fact has wrong shape"
                 payload)
         (state-replace
          value
          (raw-state-entities value)
          (state-obligations value)
          (state-context-heads value)
          event)]
        [else
         (error 'apply-event "unknown event payload" payload)])))

  (define (apply-event value event)
    (ensure 'apply-event (state? value) "expected state" value)
    (require-event 'apply-event event)
    (ensure 'apply-event
            (string=? (event-session event) (state-session-id value))
            "event belongs to another session"
            (event-session event)
            (state-session-id value))
    (ensure 'apply-event
            (= (event-sequence event)
               (+ (state-head-sequence value) 1))
            "event sequence is not monotonic"
            (event-sequence event)
            (state-head-sequence value))
    (validate-event-causes value event)
    (apply-payload value event))

  (define (validate-batch-shape value)
    (ensure 'validate-batch
            (and (batch? value)
                 (pair? (batch-events value))
                 (canonical-datum? (batch-result value)))
            "invalid batch"
            value)
    (let* ([events (batch-events value)]
           [count (length events)]
           [id (batch-id value)])
      (let loop ([rest events] [index 0] [previous #f])
        (unless (null? rest)
          (let ([event (car rest)])
            (require-event 'validate-batch event)
            (ensure 'validate-batch
                    (string=? (event-batch-id event) id)
                    "mixed batch IDs"
                    id
                    (event-batch-id event))
            (ensure 'validate-batch
                    (= (event-batch-index event) index)
                    "batch index gap"
                    index
                    (event-batch-index event))
            (ensure 'validate-batch
                    (= (event-batch-count event) count)
                    "truncated or extended batch"
                    count
                    (event-batch-count event))
            (when previous
              (ensure 'validate-batch
                      (= (event-sequence event) (+ previous 1))
                      "non-contiguous event sequence inside batch"))
            (loop
             (cdr rest)
             (+ index 1)
             (event-sequence event))))))
    value)

  (define (await-owner-target-valid? entity)
    (and
     (eq? (entity-kind entity) 'await)
     (let ([owner-kind (entity-field entity 'owner-kind)]
           [target (entity-field entity 'target)])
       (or
        (and (eq? owner-kind 'work-attempt)
             (pair? target)
             (eq? (car target) 'resume-provider))
        (and (eq? owner-kind 'workflow-scope)
             (pair? target)
             (memq (car target)
                   '(continue-after-user continue-after-approval)))))))

  (define (validate-running-work value work)
    (let* ([continuation-id (entity-field work 'continuation)]
           [continuation
            (state-entity value 'workflow-cont continuation-id)]
           [waiting-await-id (entity-field work 'waiting-await)])
      (ensure 'validate-projection
              continuation
              "running work has no continuation"
              (entity-id work)
              continuation-id)
      (ensure 'validate-projection
              (eq? (entity-state continuation) 'pending)
              "running work continuation is not pending"
              (entity-id work)
              continuation-id)
      (ensure 'validate-projection
              (string=? (entity-field continuation 'attempt)
                        (entity-id work))
              "continuation belongs to another work attempt"
              continuation-id)
      (when waiting-await-id
        (let ([await (state-entity value 'await waiting-await-id)])
          (ensure 'validate-projection
                  await
                  "work points to a missing await"
                  (entity-id work)
                  waiting-await-id)
          (ensure 'validate-projection
                  (and (eq? (entity-state await) 'waiting)
                       (eq? (entity-field await 'owner-kind) 'work-attempt)
                       (string=? (entity-field await 'owner-id)
                                 (entity-id work))
                       (await-owner-target-valid? await))
                  "work points to an invalid waiting await"
                  (entity-id work)
                  waiting-await-id)))))

  (define (context-ancestor? value lineage ancestor descendant)
    (let loop ([node-id descendant] [visited '()])
      (cond
       [(not node-id) (not ancestor)]
       [(and ancestor (string=? node-id ancestor)) #t]
       [(member node-id visited) #f]
       [else
        (let ([node (state-entity value 'context-node node-id)])
          ;; Every node on the chain must exist and the chain must
          ;; terminate; which frame each was written into is not what
          ;; ancestry means. See `context-path'.
          (and node
               (loop
                (entity-field node 'parent)
                (cons node-id visited))))])))

  (define (validate-entity-projection value entity)
    (require-entity 'validate-projection entity)
    (when (eq? (entity-kind entity) 'await)
      (ensure 'validate-projection
              (await-owner-target-valid? entity)
              "crossed await owner and target"
              entity))
    (when (and (eq? (entity-kind entity) 'work-attempt)
               (eq? (entity-state entity) 'running))
      (validate-running-work value entity))
    (when (and (eq? (entity-kind entity) 'authorization)
               (eq? (entity-state entity) 'consumed))
      (let ([effect-id (entity-field entity 'consumed-by)])
        (ensure 'validate-projection
                (and effect-id
                     (state-entity value 'effect-attempt effect-id))
                "consumed authorization has no effect"
                (entity-id entity)
                effect-id)))
    entity)

  (define (validate-touched-projection value events)
    (let ([entity-keys '()]
          [obligation-ids '()]
          [lineages '()])
      (define (remember-entity! entity)
        (let ([key (entity-key (entity-kind entity) (entity-id entity))])
          (unless (member key entity-keys)
            (set! entity-keys (cons key entity-keys)))))
      (for-each
       (lambda (event)
         (let ([payload (event-payload event)])
           (case (car payload)
             [(entity-created)
              (let ([entity (datum->entity (cadr payload))])
                (ensure 'validate-projection
                        entity
                        "invalid created entity datum"
                        payload)
                (remember-entity! entity))]
             [(entity-transitioned)
              (let ([entity (datum->entity (caddr payload))])
                (ensure 'validate-projection
                        entity
                        "invalid transitioned entity datum"
                        payload)
                (remember-entity! entity))]
             [(obligation-created obligation-consumed)
              (unless (member (cadr payload) obligation-ids)
                (set! obligation-ids
                      (cons (cadr payload) obligation-ids)))]
             [(context-head-changed)
              (unless (member (cadr payload) lineages)
                (set! lineages (cons (cadr payload) lineages)))]
             [else (void)])))
       events)
      (for-each
       (lambda (key)
         (let ([entity (table-ref (raw-state-entities value) key)])
           (ensure 'validate-projection
                   entity
                   "touched entity is missing"
                   key)
           (validate-entity-projection value entity)
           ;; A changed continuation/await can invalidate the running work
           ;; that owns it even if that work was not itself changed.
           (case (entity-kind entity)
             [(workflow-cont)
              (let ([work
                     (state-entity
                      value
                      'work-attempt
                      (entity-field entity 'attempt))])
                (when (and work (eq? (entity-state work) 'running))
                  (validate-running-work value work)))]
             [(await)
              (when (eq? (entity-field entity 'owner-kind) 'work-attempt)
                (let ([work
                       (state-entity
                        value
                        'work-attempt
                        (entity-field entity 'owner-id))])
                  (when (and work (eq? (entity-state work) 'running))
                    (validate-running-work value work))))]
             [else (void)])))
       entity-keys)
      (for-each
       (lambda (id)
         (let ([obligation (state-obligation value id)])
           (ensure 'validate-projection
                   (and obligation (obligation? obligation))
                   "touched obligation is invalid"
                   id)))
       obligation-ids)
      (for-each
       (lambda (lineage)
         (let ([head (state-context-head value lineage)])
           (when head
             (ensure 'validate-projection
                     (context-ancestor? value lineage #f head)
                     "touched context head has invalid ancestry"
                     lineage
                     head))))
       lineages)
      value))

  (define (validate-projection value)
    (ensure 'validate-projection (state? value) "expected state" value)
    (for-each
     (lambda (entry)
       (let ([entity (cdr entry)])
         (validate-entity-projection value entity)
         (ensure 'validate-projection
                 (equal? (car entry)
                         (entity-key
                          (entity-kind entity)
                          (entity-id entity)))
                 "entity table key mismatch"
                 entry)))
     (canonical-table (raw-state-entities value)))
    (for-each
     (lambda (entry)
       (let ([obligation (cdr entry)])
         (require-obligation 'validate-projection obligation)
         (ensure 'validate-projection
                 (string=? (car entry) (obligation-id obligation))
                 "obligation table key mismatch"
                 entry)))
     (canonical-table (state-obligations value)))
    (for-each
     (lambda (entry)
       (let ([lineage (car entry)] [head (cdr entry)])
         (require-id 'validate-projection lineage)
         (ensure 'validate-projection
                 (context-ancestor? value lineage #f head)
                 "context head has invalid ancestry"
                 lineage
                 head)))
     (canonical-table (state-context-heads value)))
    value)

  (define (apply-batch value batch-value)
    (validate-batch-shape batch-value)
    (let loop ([state value] [events (batch-events batch-value)])
      (if (null? events)
          (validate-touched-projection
           state
           (batch-events batch-value))
          (loop (apply-event state (car events)) (cdr events)))))

  (define (replay-batches session-id batches)
    (ensure 'replay-batches (list? batches) "expected batches" batches)
    (let loop ([state (make-empty-state session-id)] [rest batches])
      (if (null? rest)
          (validate-projection state)
          (loop (apply-batch state (car rest)) (cdr rest)))))

  (define protocol-kinds
    '(scope work-request work-attempt workflow-cont await join provider-attempt
            reservation proposal approval authorization effect-attempt
            fold-request verification question))

  (define (protocol-entity? entity)
    (and (entity? entity)
         (memq (entity-kind entity) protocol-kinds)
         #t))

  (define terminal-protocol-state?
    (lambda (entity)
      (case (entity-kind entity)
        [(scope) (eq? (entity-state entity) 'stopped)]
        [(work-request) (memq (entity-state entity)
                              '(completed failed cancelled))]
        [(work-attempt) (memq (entity-state entity)
                              '(completed failed cancelled))]
        [(workflow-cont) (eq? (entity-state entity) 'consumed)]
        [(await) (memq (entity-state entity) '(consumed cancelled))]
        [(join) (memq (entity-state entity) '(released cancelled))]
        [(provider-attempt)
         (and (memq (entity-state entity)
                    '(completed failed cancelled-before-start
                                cancelled-after-start lost))
              (memq (entity-field entity 'next) '(applied suppressed)))]
        [(reservation)
         (memq (entity-state entity) '(settled reconciled released))]
        [(proposal)
         (memq (entity-state entity) '(resolved rejected))]
        [(approval)
         (memq (entity-state entity) '(granted denied expired revoked))]
        [(authorization)
         (memq (entity-state entity) '(consumed revoked expired))]
        [(effect-attempt)
         (memq (entity-state entity)
               '(aborted-before-start observed reconciled))]
        [(fold-request)
         (memq (entity-state entity)
               '(activated rejected failed superseded))]
        [(promotion)
         (memq (entity-state entity) '(landed refused))]
        [(verification)
         (memq (entity-state entity) '(passed failed cancelled))]
        [(question)
         (memq (entity-state entity) '(answered cancelled))]
        [else #f])))

  (define (active-protocol-entity? entity)
    (and (protocol-entity? entity)
         (not (terminal-protocol-state? entity))))

  (define (active-protocol-projection value)
    `(active-protocol-view
      1
      ,(map
        (lambda (entity)
          `(,(entity-kind entity)
            ,(entity-id entity)
            ,(entity-revision entity)
            ,(entity-state entity)
            ,(entity-fields entity)))
        (filter
         active-protocol-entity?
         (state-entities value)))
      ,(map
        (lambda (obligation)
          `(,(obligation-id obligation)
            ,(obligation-kind obligation)
            ,(obligation-payload obligation)))
        (ready-obligations value))))

  ;; A world position is one git tree oid, mountable; a world datum is either
  ;; such a position or a stated reason it could not be recorded. It is never
  ;; a bare digest: the `before`/`after` receipt fields already carry those,
  ;; and a fingerprint presenting itself as a position would be a promise the
  ;; record cannot keep. Both tools (which mount and merge worlds) and the
  ;; reducer (which validates receipts and promotions) need these, so they
  ;; live beside the world-bearing schemas rather than in either consumer.
  ;; See research/WORLD-AUTHORITY.md.
  (define (world-oid? value)
    (and (string? value)
         (= (string-length value) 40)
         (for-all
          (lambda (character)
            (or (char<=? #\0 character #\9)
                (char<=? #\a character #\f)))
          (string->list value))))

  (define (world-datum? value)
    (or (not value)
        (and (list? value)
             (or (and (= (length value) 2)
                      (eq? (car value) 'world)
                      (world-oid? (cadr value)))
                 (and (>= (length value) 2)
                      (eq? (car value) 'world-unavailable)
                      (symbol? (cadr value)))))))

  (define (canonical-state value)
    ;; The aggregate is derived from already bounded durable constituents.
    ;; Reapplying canonical-datum?'s single-input node ceiling here would make
    ;; a sufficiently long, otherwise valid session impossible to verify.
    ;; Full projection validation establishes the trusted aggregate boundary;
    ;; Chez's writer is the same writer used by canonical-string.
    (validate-projection value)
    (let-values ([(port extract) (open-string-output-port)])
      (write
       `(nom-state
         1
         ,(state-session-id value)
         ,(state-head-sequence value)
         ,(state-entities value)
         ,(map
           (lambda (entry) (obligation->datum (cdr entry)))
           (canonical-table (state-obligations value)))
         ,(map
           (lambda (entry) (list (car entry) (cdr entry)))
           (canonical-table (state-context-heads value)))
         ,(map event-digest (state-events value)))
       port)
      (extract))))
