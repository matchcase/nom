#!r6rs
(import (chezscheme)
        (nom base)
        (nom context)
        (nom domain)
        (nom policy)
        (nom reducer)
        (nom trajectory))

;; ARCHITECTURE.md 2a, the `v' obligation. Bennett's design space has exactly
;; two knobs -- the vocabulary and the situations -- and a closed vocabulary
;; buys weakness by making a region of task space *unrepresentable*, not merely
;; badly served. The Apperception remark is explicit that anything outside the
;; tailored vocabulary "will not be represented at all," and the deletion is
;; invisible from inside. So every closed vocabulary in nom publishes what it
;; deleted.
;;
;; A prose obligation rots. What makes this one hold is the cardinality pins
;; below: adding a symbol to any closed vocabulary fails a check here, and the
;; only way to make it pass is to open the horizon text and decide whether the
;; new symbol changed what is inexpressible. The tripwire is the point. It
;; forbids nothing -- it makes a silent deletion loud.

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'vocabulary-tests "check failed" name actual 'expected expected)))

;; A horizon has to say something. The floor is set well above "non-empty" so
;; that a placeholder cannot satisfy it, and it must name concrete classes
;; rather than gesture: the numbered-class form is what makes it auditable.
(define (horizon-check name text cardinality-name cardinality expected)
  (horizon-check/classes name text cardinality-name cardinality expected 3))

;; The numbered-class floor scales with the vocabulary: a two-symbol set
;; cannot honestly carry a "(3)", and padding prose to satisfy an audit
;; defeats the audit.
(define (horizon-check/classes
         name text cardinality-name cardinality expected class-count)
  (define (class-mark i)
    (string-append "(" (number->string i) ")"))
  (check name (string? text) #t)
  (check (string->symbol (string-append (symbol->string name) "-is-substantive"))
         (> (string-length text) 400)
         #t)
  (check (string->symbol (string-append (symbol->string name) "-names-classes"))
         (let loop ([i 1] [found #t])
           (cond
            [(> i class-count) found]
            [(substring-index text (class-mark i)) (loop (+ i 1) found)]
            [else #f]))
         #t)
  ;; The tripwire. If this fails, the vocabulary grew: reread the horizon and
  ;; decide whether the new symbol changed what cannot be said, then update
  ;; both the text and this number.
  (check cardinality-name cardinality expected))

(define (substring-index text needle)
  (let ([n (string-length needle)] [h (string-length text)])
    (let loop ([i 0])
      (cond
       [(> (+ i n) h) #f]
       [(string=? (substring text i (+ i n)) needle) i]
       [else (loop (+ i 1))]))))

(horizon-check 'known-selections-horizon
               known-selections-horizon
               'known-selections-cardinality
               (length known-selections)
               4)

;; The census, not the length of the list this test passes in. Counting the
;; argument was the first version and it was not a tripwire at all: it trips
;; when a tool is removed (the call raises on an unknown tool) and never when
;; one is added, which is the direction a silent-growth guard exists for.
(define default-policy (make-default-policy))
(horizon-check 'tool-vocabulary-horizon
               tool-vocabulary-horizon
               'tool-vocabulary-cardinality
               (length (tool-vocabulary))
               7)
;; A tool is only proposable if it has a rule and an adapter as well as a
;; schema. All three counts must move together, or one of the three tables
;; describes a vocabulary the other two do not.
(check 'tool-rule-cardinality
       (length (entity-field default-policy 'rules))
       (length (tool-vocabulary)))
(check 'tool-adapter-cardinality
       (length (entity-field default-policy 'adapters))
       (length (tool-vocabulary)))
(check 'every-censused-tool-has-a-schema
       (length (caddr (canonical-tool-schemas (tool-vocabulary))))
       (length (tool-vocabulary)))
(check 'every-censused-tool-has-a-rule
       (filter
        (lambda (tool)
          (not (find (lambda (rule) (eq? (cadr rule) tool))
                     (entity-field default-policy 'rules))))
        (tool-vocabulary))
       '())

(horizon-check 'entity-kind-horizon
               entity-kind-horizon
               'entity-kind-cardinality
               (length (entity-kinds))
               30)
;; The census and the predicate must agree in both directions, or one of them
;; is not describing the vocabulary the other enforces.
(check 'every-censused-kind-is-allowed
       (filter (lambda (kind) (not (allowed-entity-kind? kind))) (entity-kinds))
       '())
(check 'the-census-has-no-duplicates
       (let loop ([rest (entity-kinds)] [seen '()])
         (cond
          [(null? rest) #t]
          [(memq (car rest) seen) #f]
          [else (loop (cdr rest) (cons (car rest) seen))]))
       #t)

(horizon-check 'step-kind-horizon
               step-kind-horizon
               'step-kind-cardinality
               (length trajectory-step-kinds)
               11)

(horizon-check 'selection-requirements-horizon
               selection-requirements-horizon
               'selection-requirement-cardinality
               (length known-selection-requirements)
               2)
;; Every requirement any selection declares must be one the vocabulary admits,
;; and every requirement the vocabulary admits must be declared by something.
;; The first direction stops a typo; the second stops a symbol that survives
;; the deletion of the only selection that ever needed it, which would leave a
;; horizon describing a need nothing has.
(check 'declared-requirements-are-known
       (filter
        (lambda (requirement)
          (not (memq requirement known-selection-requirements)))
        (apply append (map selection-requirements known-selections)))
       '())
(check 'known-requirements-are-declared
       (filter
        (lambda (requirement)
          (not (exists
                (lambda (selection)
                  (selection-requires? selection requirement))
                known-selections)))
        known-selection-requirements)
       '())

;; The horizons must be distinct texts. A copied horizon is worse than none:
;; it reads as a discharged obligation and discharges nothing.
;;
;; The list is checked against the census below rather than written out
;; twice: it covered only the original five, so the five organ horizons
;; added later were cardinality-pinned but exempt from the one check that
;; catches a horizon pasted from its neighbour -- the failure this check
;; exists for. `every-horizon' is the single list; `horizon-census' pins
;; its length so adding a horizon without adding it here fails.
(define every-horizon
  (list known-selections-horizon tool-vocabulary-horizon
        entity-kind-horizon step-kind-horizon
        selection-requirements-horizon
        provider-consumer-kind-horizon await-target-horizon
        command-algebra-horizon oracle-kind-horizon
        containment-class-horizon))

(check 'horizon-census
       (length every-horizon)
       10)

(check 'horizons-are-distinct
       (let loop ([rest every-horizon] [seen '()])
         (cond
          [(null? rest) #t]
          [(member (car rest) seen) #f]
          [else (loop (cdr rest) (cons (car rest) seen))]))
       #t)

;; A horizon that is merely present is not a horizon. This applies the same
;; floor `horizon-check/classes' applies individually, which matters for a
;; horizon that joins the census without getting its own horizon-check: it
;; would otherwise satisfy distinctness by being uniquely short.
(check 'every-horizon-clears-the-substantive-floor
       (for-all (lambda (text) (> (string-length text) 400)) every-horizon)
       #t)

;; The claim that every one of these symbols is actually expressible -- that no
;; horizon overstates what it admits -- is checked in retrieve-tests, where a
;; store and a route exist to compile each selection for real.

;; ---------------------------------------------------------------------------
;; The unknown-state audit (ASSUMPTIONS.md A10.1)
;;
;; A10.1 found nom storing absence of evidence as a pass: `verification` has no
;; state meaning "closed without being checked", so `make-default-verifier`
;; answers `(verification-contract none)` with `passed`, and every uncontracted
;; request in every store rests in a success state.
;;
;; The general shape is worth guarding rather than the single instance. A closed
;; vocabulary with no state for "not attempted" does not fail loudly -- it
;; launders the missing case into whichever neighbouring state is nearest, and
;; the fact becomes invisible one layer up. nom has met this before outside the
;; entity vocabulary: `search-files` silently skipped a 278 KB file and answered
;; "not defined anywhere", which was repaired by reporting `partial` and
;; `unsearchable` rather than by raising the bound.
;;
;; So every entity kind is classified here, and the classification is the
;; tripwire: a new kind belongs to exactly one of the three lists below and the
;; partition check fails until someone puts it in one. That forces the question
;; -- can this kind record an act that might not happen, or happen unobservably?
;; -- to be answered once, in writing, at the moment the kind is added.

;; Kinds that record the outcome of a fallible external act, together with the
;; state that means "it was attempted and the result is not known". Every one
;; of these was thought about, and the vocabulary is better for it.
(define outcome-bearing-kinds
  '((provider-attempt lost)          ; the call went out; no terminal event came back
    (reservation unsettled)          ; money moved, or did not, and the bill is unresolved
    (effect-attempt in-doubt)        ; the effect started; the world may or may not have changed
    (artifact unavailable)))         ; the bytes were published and are no longer readable

;; Kinds that record progression through a lifecycle nom itself drives. There
;; is no external act to be uncertain about: each transition is caused by an
;; event in the log, so "did it happen" is answered by whether the event is
;; there.
;;
;; `work-request` is here deliberately. Its `completed` inherits A10.1 -- a
;; request closes `completed` when its verification passes, including when the
;; verification passed only because it was disabled -- but the claim `completed`
;; makes is about the work *finishing*, which is true either way. The claim
;; about correctness belongs to `verification`, and conflating the two is the
;; error `(nom ledger)` separates by tallying states and verdicts apart.
(define lifecycle-kinds
  '(session scope message reaction work-request work-attempt workflow-cont
            await join proposal approval authorization context-node pin fold-request
            ;; A premise and the position that holds it: held/retracted is a
            ;; lifecycle, and an environment is a single immutable state like
            ;; usage and receipt. research/ASSUMPTION-AUTHORITY.md.
            assumption environment
            ;; A promotion is nom's own decision, driven through requested ->
            ;; landed/refused by the obligation it opens -- a lifecycle, not an
            ;; external outcome. Whether the merge was *right* is the principal's
            ;; judgement, not a state of this kind.
            promotion
            route policy budget question usage receipt
            ;; A single immutable state, like usage and receipt: recording a
            ;; judgement is an internal act the log fully determines. Whether the
            ;; judgement is *right* is not a state of this kind -- deliberately, see
            ;; `entity-kind-horizon` (2).
            assessment))

;; Outcome-bearing, and with no state for the unknown. The audit found exactly
;; one, and it is the one the razor most cared about.
(define known-gaps '(verification))

(check 'every-kind-is-classified
       (let ([classified
              (append (map car outcome-bearing-kinds)
                      lifecycle-kinds
                      known-gaps)])
         (filter (lambda (kind) (not (memq kind classified))) (entity-kinds)))
       '())
;; ...and nothing is classified twice, or classified without existing.
(check 'no-kind-is-classified-twice
       (let loop ([rest (append (map car outcome-bearing-kinds)
                                lifecycle-kinds
                                known-gaps)]
                  [seen '()])
         (cond
          [(null? rest) 'each-once]
          [(memq (car rest) seen) (car rest)]
          [else (loop (cdr rest) (cons (car rest) seen))]))
       'each-once)
(check 'no-classified-kind-is-invented
       (filter
        (lambda (kind) (not (memq kind (entity-kinds))))
        (append (map car outcome-bearing-kinds) lifecycle-kinds known-gaps))
       '())

;; Each named unknown state must actually be one of its kind's states. A
;; hand-copied vocabulary drifts from the enforced one, which is why
;; `entity-states` exists rather than a second table here.
(check 'every-unknown-state-exists
       (filter
        (lambda (entry)
          (not (memq (cadr entry) (entity-states (car entry)))))
        outcome-bearing-kinds)
       '())

;; The gap is pinned. Closing it -- adding a state to `verification` meaning
;; closed-unchecked -- should fail here and be recorded deliberately, and so
;; should opening a second one.
(check 'the-audit-found-one-gap (length known-gaps) 1)
(check 'the-gap-is-verification known-gaps '(verification))
;; It is still a gap: nothing in `verification`'s states means "not performed".
;; If this starts failing, A10.1's projection-level workaround in `(nom ledger)`
;; -- classifying on `explicitly-disabled` -- has a structural replacement and
;; should be revisited rather than kept alongside it.
(check 'verification-still-has-no-unknown-state
       (entity-states 'verification)
       '(pending running passed failed cancelled))

;; --- the five organ horizons ----------------------------------------------
;;
;; These were published without tripwires, which is exactly the rot
;; vocabulary-tests exists to prevent: a horizon nobody counts is prose.
;; Each now carries its census and the numbered-class audit form.

(horizon-check/classes 'provider-consumer-kind-horizon
                       provider-consumer-kind-horizon
                       'known-provider-consumer-kinds-cardinality
                       (length known-provider-consumer-kinds)
                       2
                       2)

(horizon-check 'await-target-horizon
               await-target-horizon
               'known-await-targets-cardinality
               (length known-await-targets)
               3)

(horizon-check/classes 'command-algebra-horizon
                       command-algebra-horizon
                       'principal-commands-cardinality
                       (length principal-commands)
                       22
                       5)

(horizon-check/classes 'oracle-kind-horizon
                       oracle-kind-horizon
                       'known-oracle-kinds-cardinality
                       (length known-oracle-kinds)
                       4
                       4)

(horizon-check 'containment-class-horizon
               containment-class-horizon
               'known-containment-classes-cardinality
               (length known-containment-classes)
               4)

(printf "PASS vocabulary: ~d checks\n" checks)
