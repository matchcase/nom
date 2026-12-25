(library (nom ledger)
  (export ledger-projection-version
          ledger-verdict-classes
          ledger-unjudged-reasons
          ledger-verdict-horizon
          ledger-page-bound
          ledger-of
          ledger?
          ledger-sessions
          ledger-tasks
          ledger-tally
          ledger-cost
          task?
          task-session
          task-request
          task-goal
          task-contract
          task-state
          task-terminal-reason
          task-verdict
          task-verdict-count
          task-verdict-reason
          task-reserved-micros
          task-settled-micros
          task-budget-ceiling
          task->datum
          ledger->datum)
  (import (chezscheme)
          (nom base)
          (nom trajectory))

  ;; A ledger is many trajectories read as one population.
  ;;
  ;; ASSUMPTIONS.md A10, corrected: `verification' was nom's `D_a' all along --
  ;; stated in `entity-schemas', and unprojected, unaggregated and unused.
  ;; `(nom trajectory)' fixed the first of those: a session now reports its
  ;; verdicts. This library fixes the second and third. Bennett's task-model
  ;; membership
  ;;
  ;;     M_a = { l : Z_{S_a} INTERSECT Z_l = D_a }
  ;;
  ;; is a statement about a *task*, and a harness is judged over a population
  ;; of them. One session's verdict says whether one contract held; it cannot
  ;; say whether a route, a policy or a model is any good. That question needs
  ;; the tally.
  ;;
  ;; It is deliberately weaker than the trajectory it folds:
  ;;
  ;;   - It reads no state. `ledger-of' takes trajectories, not stores and not
  ;;     `state' values, so it inherits the trajectory's purity rather than
  ;;     re-deriving it, and every fact it reports is one the trajectory
  ;;     already published. Nothing here can see a fact a session's own
  ;;     projection would not show.
  ;;   - It decides nothing and scores nothing. There is no quality number, no
  ;;     ranking and no threshold. It counts.
  ;;   - It adds no state: no entity, no event, no command, nothing to replay.
  ;;
  ;; The one judgement it does make is the classification below, and the whole
  ;; discipline of this library is in the fourth class.

  (define ledger-projection-version 1)

  ;; A task is a `work-request': it is the object that carries a goal, a
  ;; verification contract and a budget ceiling, which is exactly Bennett's
  ;; `S_a' together with the `D_a' its result is held to. A session is not the
  ;; task -- it may hold several, or none.
  ;;
  ;; The classes are closed, and the horizon below says what that costs.
  (define ledger-verdict-classes '(passed failed inconclusive unjudged))

  ;; A `verification` in state `passed` is not always a verdict.
  ;;
  ;; `make-default-verifier` answers `(verification-contract none)` with
  ;; `(passed <artifact> explicitly-disabled)` -- so a request sent with no
  ;; contract still produces a verification entity, and that entity rests in
  ;; `passed`. Reading `entity-state` alone, every uncontracted request in
  ;; every store nom has ever written counts as a success, and an aggregate
  ;; over a population that was never checked reports a perfect record.
  ;;
  ;; That is the A10 error in its most concrete form: absence of evidence
  ;; stored, in good faith, in the field that means evidence of correctness.
  ;; The runtime is not wrong to close the request -- a request with no
  ;; contract should complete rather than fail -- but the aggregate must not
  ;; read that closure as a verdict. So the reason is consulted, not only the
  ;; state, and the mapping is a named list rather than a literal buried in a
  ;; `cond` so that a test can pin it and a reader can audit it.
  (define ledger-unjudged-reasons '(explicitly-disabled))

  (define (verdict-of row)
    ;; `row' is `(id request state reason)'.
    (let ([state (caddr row)] [reason (cadddr row)])
      (if (and (eq? state 'passed) (memq reason ledger-unjudged-reasons))
          'unjudged
          state)))

  (define ledger-verdict-horizon
    (string-append
     "ledger-verdict-classes fixes what this projection can say about "
     "correctness, and it can say four things. (1) `passed': a verification "
     "naming this request rests in `passed', and no verification naming it "
     "rests in `failed'. (2) `failed': at least one verification naming this "
     "request rests in `failed'. (3) `inconclusive': a verification names "
     "this request but none of them reached a verdict -- they are pending, "
     "running, or cancelled -- so evidence was sought and not obtained. "
     "(4) `unjudged': no verification names this request, or every "
     "verification that names it recorded that it was not performed -- so no "
     "evidence about its correctness exists. The second half of that is not a "
     "corner case: `(verification-contract none)' produces a verification "
     "that rests in `passed' with reason `explicitly-disabled', so a request "
     "sent without a contract looks like a success to anything reading state "
     "alone. "
     "What is unrepresentable here is degree. There is no partial credit, no "
     "score, no confidence and no weighting by task difficulty, because the "
     "underlying `verification' entity has none of those and inventing them "
     "in the aggregate would be reporting a precision the store does not "
     "hold. A harness that wants graded outcomes must first make a graded "
     "verdict statable in `entity-schemas'; it cannot be recovered here. "
     "Also unrepresentable: which verdict is authoritative when a request "
     "was verified more than once. `failed' wins over `passed' by "
     "construction, so a re-verification cannot erase an earlier failure -- "
     "treating a later pass as superseding would assert the retry was "
     "legitimate, and this projection has no basis for that. The count "
     "travels with the row so a multiply-verified request is visible rather "
     "than silently collapsed."))

  ;; The two classes that are not verdicts are the point. `unjudged' is the
  ;; common case -- most sessions run with no contract -- and folding it into
  ;; `passed' would turn "we have no evidence" into "we have evidence of
  ;; correctness", which is the precise error A10 was opened about. They are
  ;; therefore counted separately and never summed into a rate here: `judged'
  ;; is published as its own number so that any rate a reader computes carries
  ;; its denominator with it. A ledger that reported one success percentage
  ;; over a population that is 95% unjudged would be the most confident and
  ;; least supported number in nom.

  (define-record-type (ledger raw-make-ledger ledger?)
    (fields
     (immutable sessions ledger-sessions)
     (immutable tasks ledger-tasks)
     (immutable tally ledger-tally)
     (immutable cost ledger-cost)))

  (define-record-type (task raw-make-task task?)
    (fields
     (immutable session task-session)
     (immutable request task-request)
     (immutable goal task-goal)
     (immutable contract task-contract)
     (immutable state task-state)
     (immutable terminal-reason task-terminal-reason)
     (immutable verdict task-verdict)
     (immutable verdict-count task-verdict-count)
     (immutable verdict-reason task-verdict-reason)
     (immutable reserved-micros task-reserved-micros)
     (immutable settled-micros task-settled-micros)
     (immutable budget-ceiling task-budget-ceiling)))

  (define (part name section)
    (let ([entry (assq name section)])
      (and entry (cadr entry))))

  (define (rest-of name section)
    (let ([entry (assq name section)])
      (if entry (cdr entry) '())))

  ;; --- classification ------------------------------------------------------

  (define (classify verdicts)
    ;; `verdicts' are the `(id request state reason)' rows the trajectory
    ;; published for one request. Strictest wins; see the horizon.
    ;;
    ;; A row that resolved to `unjudged' contributes nothing but its presence:
    ;; it is a verification that was created and explicitly not performed, so
    ;; it must not outvote a real verdict on the same request, and it must not
    ;; become one.
    (cond
     [(null? verdicts) (values 'unjudged 0 #f)]
     [else
      (let* ([resolved (map (lambda (v) (cons (verdict-of v) v)) verdicts)]
             [resolved-rows (map cdr resolved)]
             [pick-if (lambda (admits?)
                        (let ([hit (filter (lambda (r) (admits? (car r)))
                                           resolved)])
                          (and (pair? hit) (cdr (car hit)))))]
             [pick (lambda (class)
                     (pick-if (lambda (found) (eq? found class))))]
             [failed (pick 'failed)]
             [passed (pick 'passed)])
        (cond
         [failed (values 'failed (length verdicts) (cadddr failed))]
         [passed (values 'passed (length verdicts) (cadddr passed))]
         [(pick-if (lambda (class) (memq class '(pending running cancelled))))
          => (lambda (row)
               (values 'inconclusive (length verdicts) (cadddr row)))]
         [else
          ;; Everything present resolved to `unjudged': verifications exist,
          ;; and none of them judged anything. The reason comes from the row
          ;; that decided the class, here as in every branch above -- an
          ;; earlier version reported `(car verdicts)`'s reason regardless,
          ;; so a request with an unjudged verification followed by a
          ;; pending one was classified `inconclusive` and explained
          ;; `explicitly-disabled`.
          (values 'unjudged (length verdicts) (cadddr (car resolved-rows)))]))]))

  ;; --- one trajectory's tasks ---------------------------------------------

  (define (tasks-of value)
    (ensure 'tasks-of (trajectory? value) "expected trajectory" value)
    (let* ([session (trajectory-session value)]
           [specification (trajectory-specification value)]
           [outcome (trajectory-outcome value)]
           [cost (trajectory-cost value)]
           [goals (or (part 'goals specification) '())]
           [requests (or (part 'requests outcome) '())]
           [verdicts (or (part 'verdicts outcome) '())]
           [attribution (or (part 'by-request cost) '())])
      ;; Driven by `goals', because a goal is what makes something a task. A
      ;; request that settled without ever having been specified is not a task
      ;; this projection knows how to judge, and the trajectory reports it
      ;; either way.
      (map
       (lambda (goal)
         (let* ([id (car goal)]
                [row (assoc id requests)]
                [money (assoc id attribution)]
                [mine (filter (lambda (v) (equal? (cadr v) id)) verdicts)])
           (let-values ([(verdict count reason) (classify mine)])
             (raw-make-task
              session
              id
              (cadr goal)
              (caddr goal)
              (if row (cadr row) 'unknown)
              (and row (caddr row))
              verdict
              count
              reason
              (if money (cadr money) 0)
              (if money (caddr money) 0)
              ;; The ceiling the task was allowed. Cost without it is a
              ;; number with no scale: 40,000 micros is thrift against a
              ;; million and an overrun against ten thousand, and the
              ;; ceiling is part of what the caller specified, not
              ;; something the ledger can infer.
              (cadddr goal)))))
       goals)))

  ;; --- the fold ------------------------------------------------------------

  (define (tally-of tasks)
    (let loop ([rest tasks]
               [counts (map (lambda (class) (cons class 0))
                            ledger-verdict-classes)]
               [states '()])
      (if (null? rest)
          (let ([judged (+ (cdr (assq 'passed counts))
                           (cdr (assq 'failed counts)))])
            `((tasks ,(length tasks))
              ,@(map (lambda (class) `(,class ,(cdr (assq class counts))))
                     ledger-verdict-classes)
              ;; Published so that no rate can be quoted without it.
              (judged ,judged)
              (states
               ,(list-sort
                 (lambda (a b)
                   (string<? (symbol->string (car a)) (symbol->string (car b))))
                 (map (lambda (entry) (list (car entry) (cdr entry)))
                      states)))))
          (let* ([value (car rest)]
                 [class (task-verdict value)]
                 [state (task-state value)]
                 [seen (assq state states)])
            (loop (cdr rest)
                  (map (lambda (entry)
                         (if (eq? (car entry) class)
                             (cons class (+ (cdr entry) 1))
                             entry))
                       counts)
                  (if seen
                      (map (lambda (entry)
                             (if (eq? (car entry) state)
                                 (cons state (+ (cdr entry) 1))
                                 entry))
                           states)
                      (cons (cons state 1) states)))))))

  (define (cost-of trajectories)
    ;; Summed from each trajectory's own `cost' section, so the ledger cannot
    ;; disagree with the sessions it is made of. `unattributed' carries up for
    ;; the same reason it exists one level down: the per-task rows plus the
    ;; unattributed remainder are the whole bill, and a reader can check it.
    (let loop ([rest trajectories]
               [reserved 0] [settled 0] [unsettled 0]
               [latency 0] [records 0]
               [loose-reserved 0] [loose-settled 0])
      (if (null? rest)
          `((reserved-micros ,reserved)
            (settled-micros ,settled)
            (unsettled ,unsettled)
            (provider-latency-ms ,latency)
            (usage-records ,records)
            (unattributed-micros ,loose-reserved ,loose-settled))
          (let* ([cost (trajectory-cost (car rest))]
                 [loose (rest-of 'unattributed-micros cost)])
            (loop (cdr rest)
                  (+ reserved (or (part 'reserved-micros cost) 0))
                  (+ settled (or (part 'settled-micros cost) 0))
                  (+ unsettled (or (part 'unsettled cost) 0))
                  (+ latency (or (part 'provider-latency-ms cost) 0))
                  (+ records (or (part 'usage-records cost) 0))
                  (+ loose-reserved (if (pair? loose) (car loose) 0))
                  (+ loose-settled
                     (if (and (pair? loose) (pair? (cdr loose)))
                         (cadr loose)
                         0)))))))

  (define (ledger-of trajectories)
    (ensure 'ledger-of (list? trajectories) "expected a list" trajectories)
    (for-each
     (lambda (value)
       (ensure 'ledger-of (trajectory? value) "expected trajectory" value))
     trajectories)
    ;; Ordered by session, then by request within a session. Callers hand these
    ;; in whatever order they enumerated sessions, and a ledger whose bytes
    ;; depend on directory or query order is not one anyone can diff.
    (let* ([ordered
            (list-sort
             (lambda (a b)
               (string<? (trajectory-session a) (trajectory-session b)))
             trajectories)]
           [tasks
            (list-sort
             (lambda (a b)
               (if (string=? (task-session a) (task-session b))
                   (string<? (task-request a) (task-request b))
                   (string<? (task-session a) (task-session b))))
             (apply append (map tasks-of ordered)))])
      (raw-make-ledger
       (map trajectory-session ordered)
       tasks
       (tally-of tasks)
       (cost-of ordered))))

  ;; --- emission ------------------------------------------------------------

  (define (task->datum value)
    `((session ,(task-session value))
      (request ,(task-request value))
      (goal ,(task-goal value))
      (contract ,(task-contract value))
      (state ,(task-state value))
      (terminal-reason ,(task-terminal-reason value))
      (verdict ,(task-verdict value))
      (verdicts ,(task-verdict-count value))
      (verdict-reason ,(task-verdict-reason value))
      (reserved-micros ,(task-reserved-micros value))
      (settled-micros ,(task-settled-micros value))
      (budget-ceiling ,(task-budget-ceiling value))))

  ;; A ledger spans sessions, so it grows with the store rather than with one
  ;; conversation, and it crosses `canonical-byte-limit' sooner than a
  ;; trajectory does. It is paged for the reason `(nom trajectory)' is: an
  ;; unbounded projection stops being emittable exactly when the population is
  ;; large enough to be worth aggregating.
  ;;
  ;; The cursor is an index into the ordered task list rather than an event
  ;; sequence. Tasks come from many sessions and sequences are per-session, so
  ;; there is no global sequence to page by; the total order imposed above is
  ;; the only stable one available, and it is stable precisely because it is
  ;; derived from identifiers rather than from arrival.
  (define (taskless-count value)
    ;; Sessions that produced no task row: a session with no work-request, or
    ;; one whose requests were never specified. They are part of the population
    ;; and contribute to `cost`, so a reader comparing the task count against
    ;; the session count needs to know they exist.
    (let ([with-tasks
           (fold-left
            (lambda (seen task)
              (if (member (task-session task) seen)
                  seen
                  (cons (task-session task) seen)))
            '()
            (ledger-tasks value))])
      (length
       (filter
        (lambda (session) (not (member session with-tasks)))
        (ledger-sessions value)))))

  (define ledger-page-bound (* 256 1024))

  (define (page-tasks tasks after budget)
    (let* ([total (length tasks)]
           [start (min after total)]
           [rest (list-tail tasks start)])
      (let loop ([remaining rest] [kept '()] [spent 0] [index start])
        (cond
         [(null? remaining) (values (reverse kept) start #f)]
         [else
          (let* ([datum (task->datum (car remaining))]
                 [size (bytevector-length (canonical-bytes datum))])
            ;; At least one row always survives, for the reason `page-steps'
            ;; keeps one step: a page that reports only that everything was
            ;; dropped hides what the reader came for.
            (if (and (pair? kept) (> (+ spent size) budget))
                (values (reverse kept) start index)
                (loop (cdr remaining)
                      (cons (car remaining) kept)
                      (+ spent size)
                      (+ index 1))))]))))

  ;; The tally and the cost stay whole-population on every page, for the reason
  ;; the trajectory's outcome stays whole-session: a summary recomputed over a
  ;; window reads as a complete result and describes a fragment. That is the
  ;; one way an aggregate can lie, and it is the failure mode aggregates are
  ;; most often built with.
  (define (ledger->datum value . maybe-after-and-budget)
    (ensure 'ledger->datum (ledger? value) "expected ledger" value)
    (let ([after (if (pair? maybe-after-and-budget)
                     (car maybe-after-and-budget)
                     0)]
          [budget (if (and (pair? maybe-after-and-budget)
                           (pair? (cdr maybe-after-and-budget)))
                      (cadr maybe-after-and-budget)
                      ledger-page-bound)])
      (ensure 'ledger->datum
              (and (integer? after) (>= after 0))
              "invalid task cursor"
              after)
      (ensure 'ledger->datum
              (and (integer? budget) (positive? budget))
              "invalid page budget"
              budget)
      (let-values ([(kept dropped next)
                    (page-tasks (ledger-tasks value) after budget)])
        ;; The session list is counted, not enumerated.
        ;;
        ;; It was emitted whole at first, and that reintroduced -- in the
        ;; whole-population header, where it is repeated on *every* page --
        ;; exactly the defect the trajectory was reviewed for: a section that
        ;; grows with the store and has no budget. A store with ten thousand
        ;; sessions carries several hundred kilobytes of identifiers ahead of
        ;; the first task row, on every page, and a paged projection whose
        ;; unpaged header outgrows the page is not paged.
        ;;
        ;; Nothing is lost that a reader needs: each task row names its own
        ;; session, and `store-sessions` enumerates the store directly. What
        ;; the count cannot show is a session that contributed no task at all,
        ;; so that is counted too -- it is the number a reader would otherwise
        ;; have to reconstruct by subtraction, and it is the one that says
        ;; how much of the population this ledger is silent about.
        `(nom-ledger
          ,ledger-projection-version
          (sessions
           ,(length (ledger-sessions value))
           (taskless ,(taskless-count value)))
          (window ,after ,(length kept) ,dropped ,next)
          ,(map task->datum kept)
          ,(ledger-tally value)
          ,(ledger-cost value))))))
