(library (nom trajectory)
  (export trajectory-projection-version
          trajectory-step-kinds
          trajectory-fault-states
          trajectory-settled-states
          step-kind-horizon
          voc-progress
          trajectory-of
          trajectory?
          trajectory-session
          trajectory-head-sequence
          trajectory-specification
          trajectory-steps
          trajectory-outcome
          trajectory-faults
          trajectory-cost
          step?
          step-sequence
          step-kind
          step-id
          step-state
          step-history
          step-fields
          step-fault?
          trajectory->datum)
  (import (chezscheme)
          (nom base)
          (nom domain))

  ;; A trajectory is the store read as an *outcome* rather than as a state.
  ;;
  ;; ASSUMPTIONS.md A10: every nom suite certifies conformance -- that the
  ;; harness does what nom said it does -- and none certifies that a decision
  ;; completed a task. Bennett's Definition 3 makes task-model membership
  ;;
  ;;     M_a = { l : Z_{S_a} INTERSECT Z_l = D_a }
  ;;
  ;; and D_a is the set of *correct* decisions. Without an object over which
  ;; correctness is even statable, M_a is uncomputable and the razor runs
  ;; open-loop. This library supplies the object.
  ;;
  ;; It is deliberately the weakest thing that does so:
  ;;
  ;;   - It is a pure projection of `state'. No store handle, no I/O, no clock.
  ;;     Artifacts appear as refs, never as contents, so projecting cannot read
  ;;     the workspace and cannot fail on a pruned blob.
  ;;   - It decides nothing. Nothing here gates, refuses, retries or schedules.
  ;;     A fault is *recorded*, never *acted on*. Downstream may rank, score,
  ;;     stop, search, or ignore; the projection forbids none of it.
  ;;   - It adds no state. There is no trajectory entity, no event, no command.
  ;;     Nothing to replay, nothing to version in the store, nothing to migrate.
  ;;
  ;; What it adds over `canonical-state' is causal order and classification.
  ;; `canonical-state' orders entities by key, because it exists to be hashed.
  ;; A trajectory orders them by the event sequence that created them, because
  ;; it exists to be read as a sequence of acts, and it sorts those acts into
  ;; the three parts an outcome has: what was asked, what was done, what went
  ;; wrong.

  ;; Version 2 widened `cost': provider latency, the usage-record count, and
  ;; the per-request money attribution the ledger folds over. Nothing was
  ;; removed and no existing field changed meaning, but the version is what a
  ;; reader checks before assuming a field is present, so it moves.
  (define trajectory-projection-version 2)

  ;; --- the step vocabulary -------------------------------------------------
  ;;
  ;; A closed vocabulary, and therefore one that must publish its own horizon
  ;; (ARCHITECTURE.md 2a, the `v' obligation). `step-kind-horizon' below states
  ;; what these symbols make inexpressible. Read it before adding to this list.

  (define trajectory-step-kinds
    '(message
      work-request
      work-attempt
      provider-attempt
      proposal
      approval
      effect-attempt
      await
      join
      verification
      question))

  ;; Per kind, the states that record something having gone wrong. A fault is
  ;; evidence, not a verdict: a denied proposal is a *correct* refusal by the
  ;; authority model and still belongs here, because a reader asking "what
  ;; happened" needs it. Whether a fault is bad is not this library's call.
  (define trajectory-fault-states
    '((verification failed cancelled)
      (question cancelled)
      (work-request failed cancelled)
      (work-attempt failed cancelled)
      (provider-attempt failed lost
                        cancelled-before-start cancelled-after-start)
      (proposal invalid denied rejected)
      (approval denied expired revoked)
      (effect-attempt aborted-before-start in-doubt)
      (await cancelled)
      (join cancelled)))

  ;; Per kind, the states that record the act having come to rest. A step in
  ;; neither this table nor the fault table is still in flight.
  (define trajectory-settled-states
    '((verification passed)
      (question answered)
      (message committed)
      (work-request completed)
      (work-attempt completed)
      (provider-attempt completed)
      (proposal resolved)
      (approval granted)
      ;; `observed' is where a successful effect comes to rest; `reconciled' is
      ;; where one that went in-doubt comes to rest after the authority model
      ;; resolves it. Both are terminal, and treating only the second as
      ;; settled would leave every ordinary tool call reading as in flight.
      (effect-attempt observed reconciled)
      (await consumed)
      (join released)))

  (define step-kind-horizon
    (string-append
     "trajectory-step-kinds is a closed vocabulary over nom's current entity "
     "kinds, so it can only describe acts that nom already records as "
     "entities. Three classes are therefore not merely unrecorded but "
     "inexpressible here. (1) Acts of an oracle that is not the provider: a "
     "human consulted, a cache hit, a second nom, a fixture. They have no "
     "entity because ASSUMPTIONS.md A2 makes the provider a subsystem rather "
     "than an effect, so only provider-attempt exists to name a decision. "
     "(2) Acts with no single owning entity: a change of mind that is not a "
     "command, a belief adjusted in prose. The store records commands and "
     "effects, and a decision that is neither has no entity to own it, so a "
     "trajectory can show the words but not name the act. A belief withdrawn "
     "on contradiction used to belong here; it is now the `assumption' "
     "kind's `retracted' state and is out of this class. "
     "(3) Acts of the surrounding process: a human editing the workspace out "
     "of band, a build, a CI run. nom's containment records footprints, not "
     "the world's own changes. Anything in these three classes will not read "
     "as a poor step; it will not appear. "
     "A note on judgement, since `verification' is the one kind here that "
     "speaks to whether the work was right rather than to what was done: it "
     "judges against a contract the caller supplied before the work started, "
     "so it can only answer the question that contract asked. A session run "
     "without a contract yields no verdict, which is the absence of evidence "
     "about correctness and not evidence of correctness, and nothing in this "
     "vocabulary can tell those two apart."))

  (define (states-for table kind)
    (let ([entry (assq kind table)])
      (if entry (cdr entry) '())))

  ;; --- steps ---------------------------------------------------------------

  (define-record-type step
    (fields sequence kind id state history fields))

  (define (step-fault? value)
    (and (memq (step-state value)
               (states-for trajectory-fault-states (step-kind value)))
         #t))

  (define-record-type trajectory
    (fields session head-sequence specification steps outcome faults cost))

  ;; --- the walk ------------------------------------------------------------
  ;;
  ;; One pass over the event log recovers, per entity, the sequence at which it
  ;; was created and the ordered sequence of states it passed through. Both are
  ;; facts about the log rather than about the state, which is exactly why they
  ;; cannot be read off `state-entities': an entity carries its revision, not
  ;; the history that produced it.

  (define (history-key kind id)
    ;; A string key, not the `(kind id)` pair `entity-key` uses. Both work, but
    ;; `key->sort-string` renders a non-string key through `canonical-string`
    ;; on *every* comparison, and a walk over a long log does O(log n) of them
    ;; per event. Composing the string once is the cheaper half of the same
    ;; identity. The space is not a separator any id may contain.
    (string-append (symbol->string kind) " " id))

  (define (decode-entity-datum datum)
    ;; One decode per event. Returns (kind id . state) or #f for a datum this
    ;; projection cannot read -- which it declines rather than raising, because
    ;; a projection that can fail is a projection a reader cannot trust.
    (let ([entity (datum->entity datum)])
      (and entity
           (cons* (entity-kind entity) (entity-id entity)
                  (entity-state entity)))))

  (define (walk-events events)
    ;; Returns a list, in creation order, of
    ;;   (kind id created-sequence (sequence state) ...)
    ;;
    ;; A history entry is a two-element list and not a `(sequence . state)`
    ;; pair. An improper pair is not a canonical datum, so a trajectory built
    ;; from them cannot leave the process: `emit` refuses any CLI result that
    ;; is not canonical, which would make the whole projection unreadable from
    ;; outside for the sake of one cons cell.
    ;;
    ;; `histories` is a persistent table rather than an association list. The
    ;; alist version was O(E^2) in the log -- one entry per state-changing
    ;; event, never pruned, scanned linearly on every event and once more per
    ;; entity at the end. Measured on a synthetic lineage it ran 1/4/13/47 ms
    ;; at 250/500/1000/2000 nodes: exactly the quadruple-per-doubling shape,
    ;; which is a projection that stops being readable on precisely the long
    ;; sessions it exists to read. `table-put` is O(log n) into a balanced
    ;; tree, so an entity's history is superseded rather than rewritten and
    ;; nothing is scanned.
    (let loop ([rest events] [created '()] [histories '()])
      (cond
       [(null? rest)
        (map
         (lambda (entry)
           (let ([history
                  (table-ref histories (history-key (car entry) (cadr entry)))])
             (append entry (reverse (or history '())))))
         (reverse created))]
       [else
        (let* ([event (car rest)]
               [sequence (event-sequence event)]
               [payload (event-payload event)]
               [created?
                (and (pair? payload)
                     (eq? (car payload) 'entity-created)
                     (= (length payload) 2))]
               [decoded
                (cond
                 [created? (decode-entity-datum (cadr payload))]
                 [(and (pair? payload)
                       (eq? (car payload) 'entity-transitioned)
                       (= (length payload) 3))
                  (decode-entity-datum (caddr payload))]
                 [else #f])])
          (if (not decoded)
              (loop (cdr rest) created histories)
              (let* ([kind (car decoded)]
                     [id (cadr decoded)]
                     [key (history-key kind id)]
                     [entry (list sequence (cddr decoded))]
                     [history (table-ref histories key)])
                (loop (cdr rest)
                      (if created?
                          (cons (list kind id sequence) created)
                          created)
                      (table-put histories key
                                 (cons entry (or history '())))))))])))

  (define (step-kind? kind) (and (memq kind trajectory-step-kinds) #t))

  (define (build-steps value walked)
    (filter-map
     (lambda (entry)
       (let ([kind (car entry)] [id (cadr entry)])
         (and (step-kind? kind)
              (let ([entity (state-entity value kind id)])
                (and entity
                     (make-step (caddr entry)
                                kind
                                id
                                (entity-state entity)
                                (cdddr entry)
                                (entity-fields entity)))))))
     walked))

  ;; --- the three parts of an outcome ---------------------------------------

  (define (optional-field entity name)
    (let ([entry (assq name (entity-fields entity))])
      (and entry (cadr entry))))

  (define (specification-of value steps)
    ;; What was asked. The session fixes the ground (workspace, the artifact
    ;; the session was initialized from, the route revision in force); each
    ;; work-request fixes a goal and the contract its result is held to.
    (let ([session (state-entity value 'session (state-session-id value))])
      `((workspace ,(and session (optional-field session 'workspace)))
        (init-artifact ,(and session (optional-field session 'init-artifact)))
        (route-revision ,(and session (optional-field session 'route-revision)))
        (goals
         ,(filter-map
           (lambda (s)
             (and (eq? (step-kind s) 'work-request)
                  (let ([entity (state-entity value 'work-request (step-id s))])
                    `(,(step-id s)
                      ,(optional-field entity 'goal-artifact)
                      ,(optional-field entity 'verification)
                      ,(optional-field entity 'budget-ceiling)))))
           steps)))))

  (define (outcome-of value steps)
    ;; What was produced. A work-request's resting state and reason, the
    ;; artifacts its attempts left behind, and -- separately, because it is a
    ;; different kind of fact -- the verdicts.
    ;;
    ;; A `verification` entity is the closest thing nom holds to Bennett's
    ;; `D_a`, the set of *correct* decisions. Every other part of this
    ;; projection reports what the harness did; a verification reports whether
    ;; what it did was right, judged against a contract the caller supplied
    ;; before the work started. ASSUMPTIONS.md A10 says nom certifies
    ;; conformance and never task completion; this is the one place the store
    ;; already knew otherwise, and leaving it out of the outcome was the
    ;; projection failing to surface the very fact it exists for.
    ;;
    ;; `passed` is not read here as authority. A contract can be weak, wrong, or
    ;; absent, and `(verdicts ())` is the honest and common answer -- a session
    ;; with no contract has no evidence about correctness, which is different
    ;; from evidence of correctness. The distinction is the reader's to make,
    ;; which is why the verdict is reported rather than folded into a score.
    ;;
    ;; Terminal artifacts are refs; reading them is the caller's business and
    ;; the caller's I/O.
    (let ([settled
           (lambda (s)
             (and (memq (step-state s)
                        (states-for trajectory-settled-states (step-kind s)))
                  #t))])
      `((requests
         ,(filter-map
           (lambda (s)
             (and (eq? (step-kind s) 'work-request)
                  (let ([entity (state-entity value 'work-request (step-id s))])
                    `(,(step-id s)
                      ,(step-state s)
                      ,(optional-field entity 'terminal-reason)))))
           steps))
        (artifacts
         ,(filter-map
           (lambda (s)
             (and (eq? (step-kind s) 'work-attempt)
                  (let ([entity (state-entity value 'work-attempt (step-id s))])
                    (let ([artifacts (optional-field entity 'artifacts)])
                      (and artifacts
                           (not (null? artifacts))
                           `(,(step-id s) ,(step-state s) ,artifacts))))))
           steps))
        (verdicts
         ,(filter-map
           (lambda (s)
             (and (eq? (step-kind s) 'verification)
                  (let ([entity (state-entity value 'verification (step-id s))])
                    `(,(step-id s)
                      ,(optional-field entity 'request)
                      ,(step-state s)
                      ,(optional-field entity 'reason)))))
           steps))
        (settled ,(length (filter settled steps)))
        (in-flight
         ,(length
           (filter
            (lambda (s) (not (or (settled s) (step-fault? s))))
            steps))))))

  (define (faults-of steps)
    ;; What went wrong -- or was correctly refused. Ordered by creation, so a
    ;; reader sees causes before consequences.
    (map
     (lambda (s)
       `(,(step-sequence s) ,(step-kind s) ,(step-id s) ,(step-state s)))
     (filter step-fault? steps)))

  (define (money value)
    (if (integer? value) value 0))

  (define (cost-of value)
    ;; What it took, in money and in provider time. Reservations are summed
    ;; over the whole log rather than over settled ones only, because an
    ;; unsettled reservation is money at risk and a reader asking what a
    ;; trajectory cost wants to know about it.
    ;;
    ;; Tokens are deliberately absent. A reservation carries a `usage` field,
    ;; but usage is a provider's own accounting in the provider's own units,
    ;; and summing it across adapters would produce a number that looks
    ;; comparable and is not. Money is already normalised to micros by the
    ;; route's pricing, so it is the one figure that means the same thing
    ;; whatever answered the call.
    ;;
    ;; Latency is reported and named for what it is. `latency-ms` on a `usage`
    ;; record is the time one provider call took, as the adapter measured it,
    ;; so the sum is *provider* time and not wall-clock: it excludes every
    ;; interval nom spends waiting on an approval, a question, a running
    ;; effect, or an operator. nom's event log carries no timestamp at all --
    ;; `event` has a sequence and no clock, which is exactly why replay is
    ;; deterministic -- so end-to-end wall-clock is not derivable here and is
    ;; not reported. A field called `wall-clock-ms` filled from these numbers
    ;; would be the projection lying in the direction a reader most wants.
    ;;
    ;; The per-request attribution is what makes cost aggregable across tasks:
    ;; a reservation names the `request` it was taken for, so money divides
    ;; between the work-requests that incurred it. Not every reservation names
    ;; one, so the remainder is reported separately rather than spread over the
    ;; named rows or quietly dropped. `by-request` plus `unattributed` sums to
    ;; the totals above it, and `ledger-tests` asserts that it does.
    (let loop ([rest (state-entities value 'reservation)]
               [reserved 0]
               [settled 0]
               [unsettled 0]
               [attributed '()]
               [loose-reserved 0]
               [loose-settled 0])
      (if (null? rest)
          `((reserved-micros ,reserved)
            (settled-micros ,settled)
            (unsettled ,unsettled)
            (provider-latency-ms ,(latency-of value))
            (usage-records ,(length (state-entities value 'usage)))
            (by-request ,(collate attributed))
            (unattributed-micros ,loose-reserved ,loose-settled))
          (let* ([entity (car rest)]
                 [request (optional-field entity 'request)]
                 [r (money (optional-field entity 'reserved-micros))]
                 [s (money (optional-field entity 'settled-micros))])
            (loop (cdr rest)
                  (+ reserved r)
                  (+ settled s)
                  (+ unsettled
                     (if (eq? (entity-state entity) 'unsettled) 1 0))
                  (if (string? request)
                      (cons (list request r s) attributed)
                      attributed)
                  (+ loose-reserved (if (string? request) 0 r))
                  (+ loose-settled (if (string? request) 0 s)))))))

  (define (latency-of value)
    (fold-left
     (lambda (total entity)
       (+ total (money (optional-field entity 'latency-ms))))
     0
     (state-entities value 'usage)))

  (define (collate rows)
    ;; Sum `(id reserved settled)` rows per id, ordered by id. Sorting first
    ;; makes the grouping a single linear pass and makes the output stable:
    ;; entity iteration order is the store's business, and a projection whose
    ;; bytes depend on it is not a projection anyone can diff.
    (let loop ([rest (list-sort (lambda (a b) (string<? (car a) (car b))) rows)]
               [out '()])
      (cond
       [(null? rest) (reverse out)]
       [(and (pair? out) (string=? (car (car rest)) (car (car out))))
        (let ([row (car out)] [next (car rest)])
          (loop (cdr rest)
                (cons (list (car row)
                            (+ (cadr row) (cadr next))
                            (+ (caddr row) (caddr next)))
                      (cdr out))))]
       [else (loop (cdr rest) (cons (car rest) out))])))

  ;; --- the projection ------------------------------------------------------

  (define (trajectory-of value)
    (ensure 'trajectory-of (state? value) "expected state" value)
    (let* ([walked (walk-events (state-events value))]
           [steps (build-steps value walked)])
      (make-trajectory
       (state-session-id value)
       (state-head-sequence value)
       (specification-of value steps)
       steps
       (outcome-of value steps)
       (faults-of steps)
       (cost-of value))))

  (define (step->datum value)
    `(,(step-sequence value)
      ,(step-kind value)
      ,(step-id value)
      ,(step-state value)
      ,(step-history value)
      ,(step-fields value)))

  ;; A page of steps, and the budget that makes it one.
  ;;
  ;; The first version emitted every step from the cursor to the head with no
  ;; page size, which made the cursor a lower bound and nothing else: every
  ;; page from every cursor ran to the head, so reading the first 500 steps of
  ;; a 5,000-step session was impossible and the only cursor that returned
  ;; quickly was one past the head, which returned nothing.
  ;;
  ;; Worse, it could not be emitted at all. `canonical-datum?` admits 100,000
  ;; nodes, a step costs roughly 50, and one ordinary turn creates a
  ;; work-attempt, a provider-attempt, a proposal, an approval and an
  ;; effect-attempt. So a few hundred real turns crossed the limit, and `emit`
  ;; degraded silently -- printing `(error noncanonical-cli-result "...")` with
  ;; the entire projection escaped inside one string. The outcome model became
  ;; unreadable exactly on the sessions it exists to read, which is the failure
  ;; `client.sls` already records for snapshots: "a session long enough to
  ;; cross that bound made every later snapshot fail -- permanently, and
  ;; identically, with no way for a client to recover or even to say what was
  ;; wrong."
  ;;
  ;; So a page is bounded in bytes, and says so. The budget is well under
  ;; `canonical-byte-limit` because the whole-session parts share the response.
  (define trajectory-page-bound (* 256 1024))

  (define (page-steps steps after budget)
    ;; Returns (kept dropped-before next), where `next` is the cursor to resume
    ;; from or #f when the page reached the head. Spends the budget forward
    ;; from the cursor, because a trajectory is read start-to-end -- unlike
    ;; `client.sls`'s sections, which keep the newest tail because an operator
    ;; is deciding on what just happened.
    (let* ([before (filter (lambda (s) (<= (step-sequence s) after)) steps)]
           [rest (filter (lambda (s) (> (step-sequence s) after)) steps)])
      (let loop ([remaining rest] [kept '()] [spent 0])
        (cond
         [(null? remaining)
          (values (reverse kept) (length before) #f)]
         [else
          (let* ([datum (step->datum (car remaining))]
                 [size (bytevector-length (canonical-bytes datum))])
            ;; At least one step is always kept: a page reporting that
            ;; everything was dropped would hide the state a reader most needs,
            ;; and one oversized step is better rendered than described.
            (if (and (pair? kept) (> (+ spent size) budget))
                ;; `kept` accumulates reversed, so its head is the last step
                ;; on this page and its sequence is where the next page
                ;; resumes.
                (values (reverse kept)
                        (length before)
                        (step-sequence (car kept)))
                (loop (cdr remaining)
                      (cons (car remaining) kept)
                      (+ spent size))))]))))

  ;; The cursor windows the emitted *steps*. The specification, outcome, faults
  ;; and cost stay whole-session on every page, and this is the part worth
  ;; being deliberate about. They are derived from every step, not from the
  ;; window, so a page taken from the middle of a session still reports what
  ;; was asked, what settled, what is still in flight and what it cost -- for
  ;; the session, not for the page. A summary recomputed over a window would
  ;; read as a complete outcome and describe a fragment, which is the one way
  ;; this projection could lie.
  ;;
  ;; Paging is by *creation* sequence, which is the trajectory's own ordering.
  ;; A step created before the cursor and transitioned after it therefore does
  ;; not reappear on the later page; its latest state is on the page that
  ;; carries it, and the whole-session outcome above accounts for it either
  ;; way.
  ;; The budget is a parameter rather than a constant so that a caller who
  ;; wants smaller pages can have them, and so that the multi-page path is
  ;; reachable from a test without manufacturing a session long enough to
  ;; cross 256 KiB. A parameter permits every page size including the default;
  ;; a constant permits one.
  (define (trajectory->datum value . maybe-after-and-budget)
    (ensure 'trajectory->datum (trajectory? value) "expected trajectory" value)
    (let ([after (if (pair? maybe-after-and-budget)
                     (car maybe-after-and-budget)
                     0)]
          [budget (if (and (pair? maybe-after-and-budget)
                           (pair? (cdr maybe-after-and-budget)))
                      (cadr maybe-after-and-budget)
                      trajectory-page-bound)])
      (ensure 'trajectory->datum
              (and (integer? after) (>= after 0))
              "invalid step cursor"
              after)
      (ensure 'trajectory->datum
              (and (integer? budget) (positive? budget))
              "invalid page budget"
              budget)
      (let-values ([(kept dropped next)
                    (page-steps (trajectory-steps value) after budget)])
        `(nom-trajectory
          ,trajectory-projection-version
          ,(trajectory-session value)
          ,(trajectory-head-sequence value)
          (window ,after ,(length kept) ,dropped ,next)
          ,(trajectory-specification value)
          ,(map step->datum kept)
          ,(trajectory-outcome value)
          ,(trajectory-faults value)
          ,(trajectory-cost value)))))


  ;; --- VOC progress signal --------------------------------------------------
  ;;
  ;; Value-Order Correlation (after LLM-as-a-Verifier, arXiv:2607.05391):
  ;; compares assessment scores across trajectory halves. Later-half scores
  ;; exceeding earlier-half means the cell is making measurable progress.
  ;; Flat or declining scores distinguish "stalled" from "unfinished."
  ;;
  ;; Scores the signal cannot use are dropped, not laundered into a verdict:
  ;; the schema admits any canonical datum as a score, and coercing junk to
  ;; zero biases every comparison toward `regressing'. Non-finite reals
  ;; (±inf.0, +nan.0) are unusable for the same reason. The sort tie-breaks
  ;; on entity id so the split does not depend on sort stability, which R6RS
  ;; does not promise; with both halves non-empty by construction, no mean
  ;; divides by zero.

  (define (score->real score)
    (let ([n (cond ((real? score) score)
                   ((string? score) (string->number score))
                   (else #f))])
      (and n (finite? n) n)))

  (define (voc-progress state)
    (let* ((assessments
            (list-sort
             (lambda (a b)
               (let ((sa (entity-field a 'head-sequence))
                     (sb (entity-field b 'head-sequence)))
                 (if (= sa sb)
                     (string<? (entity-id a) (entity-id b))
                     (< sa sb))))
             (state-entities state 'assessment)))
           (scores (filter-map score->real
                               (map (lambda (a) (entity-field a 'score))
                                    assessments)))
           (n (length scores)))
      (if (< n 2)
          'insufficient-data
          (let* ((mid (quotient n 2))
                 (mean (lambda (xs) (/ (fold-left + 0 xs) (length xs)))))
            (let ((early (mean (list-head scores mid)))
                  (late (mean (list-tail scores mid))))
              (cond
               ((> late early) 'progressing)
               ((< late early) 'regressing)
               (else 'stalled)))))))
  )
