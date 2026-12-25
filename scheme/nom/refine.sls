(library (nom refine)
  (export check-refinements
          check-refinement
          validate-declarations
          describe-value
          describe-spec
          named-patterns
          refinement-horizon
          workspace-path?
          program-name?
          split-path
          contains-character?)
  (import (chezscheme) (nom base))

  ;; A closed grammar of argument refinements, as discussed in
  ;; CRITIQUE.md §6 item 1: Enum, Range, Length, Pattern, Brand,
  ;; Taint. The point of a strong vocabulary is the Apperception lesson's
  ;; second half (SYNTHESIS.md §4): what the grammar cannot say is not handled
  ;; badly, it is unsayable -- so the horizon below publishes exactly that.
  ;;
  ;; One spec refines one value. The six forms:
  ;;
  ;;   (is string|integer|boolean|symbol)   base shape
  ;;   (one-of v ...)                       enum membership over literals
  ;;   (int lo hi)                          exact integer, inclusive bounds;
  ;;                                        lo/hi may name a bound symbol
  ;;   (len lo hi)                          string or list length in bounds;
  ;;                                        bound symbols as above
  ;;   (matches name)                       a frozen named predicate
  ;;   (each spec)                          every list element satisfies spec
  ;;
  ;; There is deliberately no conjunction and no general predicate language:
  ;; compound requirements freeze into the named pattern table, which keeps
  ;; each check decidable by inspection and every failure reportable as data.
  ;; Brand has no form here because nom's arguments are nominal already --
  ;; an exact field set makes user-id unpassable where order-id is required --
  ;; so brands degenerate to field identity, which is the weaker structure.
  ;; Taint appears only as sink-side patterns; flow-based taint across
  ;; proposals is the horizon's first entry, not a feature.

  ;; Moved verbatim from policy.sls, where they lived as ad-hoc predicates.
  ;; They are here so the frozen patterns own one copy and the validator and
  ;; the model-facing schema cannot drift apart.
  (define (contains-character? string character)
    (exists (lambda (value) (char=? value character))
            (string->list string)))

  (define (split-path path)
    (let ([length (string-length path)])
      (let loop ([start 0] [index 0] [result '()])
        (cond
         [(= index length)
          (reverse (cons (substring path start index) result))]
         [(char=? (string-ref path index) #\/)
          (loop (+ index 1)
                (+ index 1)
                (cons (substring path start index) result))]
         [else (loop start (+ index 1) result)]))))

  (define (workspace-path? value)
    (and (string? value)
         (positive? (string-length value))
         (<= (string-length value) 4096)
         (not (char=? (string-ref value 0) #\/))
         (not (contains-character? value #\\))
         (not (contains-character? value #\:))
         (not (contains-character? value #\nul))
         (let ([parts (split-path value)])
           (and (for-all
                 (lambda (part)
                   (and (positive? (string-length part))
                        (not (string=? part "."))
                        (not (string=? part ".."))
                        ;; The git directory is not an ordinary workspace
                        ;; path: .git/config can define a clean filter that
                        ;; git then executes during the diff performed by the
                        ;; auto-approved git-status. Refusing it at
                        ;; validation keeps such a proposal from ever
                        ;; reaching an approval prompt.
                        (not (and (= (string-length part) 4)
                                  (string-ci=? part ".git")))))
                 parts)
                #t))))

  (define (program-name? value)
    ;; A bare executable name starts with a letter: '.', '..', '-rf' and
    ;; '+x' are paths or flags wearing a name's clothes.
    (and (string? value)
         (<= 1 (string-length value) 200)
         (char-alphabetic? (string-ref value 0))
         (for-all
          (lambda (character)
            (or (char-alphabetic? character)
                (char-numeric? character)
                (memv character '(#\- #\_ #\. #\+))))
          (string->list value))))

  (define (list-root? value)
    (or (string=? value ".") (workspace-path? value)))

  (define (safe-argv-entry? value)
    (and (string? value)
         (<= (string-length value) 4096)
         (not (contains-character? value #\nul))))

  (define (search-pattern? value)
    (and (string? value)
         (positive? (string-length value))
         (<= (string-length value) 512)))

  (define (argv-list? value)
    (and (list? value)
         (<= (length value) 64)
         (for-all safe-argv-entry? value)))

  ;; The closed table. Adding a name here is a vocabulary decision and must
  ;; move the horizon; nothing else may grow.
  (define named-patterns
    `((workspace-path
       "workspace-relative path; no traversal, drive letters, or .git"
       ,workspace-path?)
      (list-root
       "\".\" or a workspace path"
       ,list-root?)
      (program-name "bare executable name; no separators or metacharacters"
                    ,program-name?)
      (safe-argv-entry "string of at most 4096 bytes without NUL"
                       ,safe-argv-entry?)
      (search-pattern "literal needle of 1..512 characters"
                      ,search-pattern?)
      (argv-list "at most 64 safe argv entries"
                 ,argv-list?)))

  (define (pattern-procedure name)
    (cond ((assq name named-patterns) => (lambda (entry) (list-ref entry 2)))
          (else #f)))

  ;; Bound symbols resolve through an alist carried with each tool's contract
  ;; ((segment-limit . n) ...); a symbol without a binding is a declaration
  ;; bug and stops validation rather than failing the model's proposal.
  (define (resolve-bound value bounds)
    (if (symbol? value)
        (cond ((assq value bounds) => cdr)
              (else (error 'resolve-bound "unresolved bound symbol" value)))
        value))

  (define (describe-value value)
    (cond
     [(string? value)
      (string-append "string of length "
                     (number->string (string-length value)))]
     [(integer? value) (string-append "integer " (number->string value))]
     [(boolean? value) "boolean"]
     [(symbol? value) (string-append "symbol " (symbol->string value))]
     [(null? value) "empty list"]
     [(list? value)
      (string-append "list of length " (number->string (length value)))]
     [else "value of another shape"]))

  ;; Enum members render as themselves whatever canonical type they are;
  ;; a numeric enum's failure must not crash inside its own renderer.
  (define (describe-literal value)
    (cond
     [(string? value) value]
     [(symbol? value) (symbol->string value)]
     [(integer? value) (number->string value)]
     [(eq? value #t) "#t"]
     [(eq? value #f) "#f"]
     [else "literal"]))

  (define (describe-spec spec)
    (case (car spec)
      [(is) (symbol->string (cadr spec))]
      [(one-of)
       ;; An empty enum cannot be declared (validate-declarations refuses
       ;; it), so the join always sees at least one literal.
       (string-join (map describe-literal (cdr spec)) "|")]
      [(int) (spec-bounds->string (cdr spec))]
      [(len) (spec-bounds->string (cdr spec))]
      [(matches) (symbol->string (cadr spec))]
      [(each)
       (string-append "every element: " (describe-spec (cadr spec)))]
      [else "unknown refinement kind"]))

  (define (spec-bounds->string pair)
    (string-append
     (bound->string (car pair))
     ".."
     (bound->string (cadr pair))))

  (define (bound->string bound)
    (if (symbol? bound)
        (symbol->string bound)
        (number->string bound)))

  ;; #f when satisfied; otherwise a canonical datum naming the kind, the
  ;; expectation, and the actual shape -- never the raw value, which may be
  ;; large or secret-shaped. This datum is what the repairing model sees.
  (define (check-refinement spec value bounds)
    (case (car spec)
      [(is)
       ;; An unrecognized base type is a declaration bug, not the model's
       ;; mistake: it would otherwise refuse every value while claiming the
       ;; value was wrong -- absence laundered into refusal, the exact
       ;; failure mode SYNTHESIS §2 records. Sibling declaration bugs
       ;; (unknown patterns, unbound symbols) raise too.
       (let ([ok?
              (case (cadr spec)
                [(string) string?]
                [(integer) integer?]
                [(boolean) boolean?]
                [(symbol) symbol?]
                [else #f])])
         (unless ok?
           (error 'check-refinement "unknown base type" spec))
         (and (not (ok? value))
              `(refusal
                (kind is)
                (expected ,(describe-spec spec))
                (got ,(describe-value value)))))]
      [(one-of)
       (if (member value (cdr spec))
           #f
           `(refusal
             (kind one-of)
             (expected ,(describe-spec spec))
             (got ,(describe-value value))))]
      [(int)
       (let ([lo (resolve-bound (cadr spec) bounds)]
             [hi (resolve-bound (caddr spec) bounds)])
         (and (not (and (integer? value) (<= lo value hi)))
              `(refusal
                (kind int)
                (expected ,(spec-bounds->string (cdr spec)))
                (got ,(describe-value value)))))]
      [(len)
       (let ([lo (resolve-bound (cadr spec) bounds)]
             [hi (resolve-bound (caddr spec) bounds)]
             [n (cond
                 [(string? value) (string-length value)]
                 [(list? value) (length value)]
                 [else #f])])
         (and (not (and n (<= lo n hi)))
              `(refusal
                (kind len)
                (expected ,(spec-bounds->string (cdr spec)))
                (got ,(describe-value value)))))]
      [(matches)
       (let ([procedure (pattern-procedure (cadr spec))])
         (unless procedure
           (error 'check-refinement "unknown named pattern" spec))
         (and (not (procedure value))
              `(refusal
                (kind matches)
                (pattern ,(cadr spec))
                (got ,(describe-value value)))))]
      [(each)
       (let loop ([rest value] [index 0])
         (cond
          [(not (list? value))
           `(refusal
             (kind each)
             (expected ,(describe-spec spec))
             (got ,(describe-value value)))]
          [(null? rest) #f]
          [else
           (let ([inner (check-refinement (cadr spec) (car rest) bounds)])
             (or (and inner
                      `(refusal
                        (kind each)
                        (index ,index)
                        (inner ,inner)))
                 (loop (cdr rest) (+ index 1))))]))]
      [else
       (error 'check-refinement "unknown refinement kind" spec)]))

  ;; requirements: ((field spec) ...). Returns '() when every declared field
  ;; passes, else one entry per failing field, so the repairing model sees all
  ;; of its type errors at once rather than one per round trip.
  (define (check-refinements requirements args bounds)
    (filter-map
     (lambda (requirement)
       (let* ([field (car requirement)]
              [entry (assq field args)]
              [failure
               (if (not entry)
                   `(refusal (field ,field) (kind required) (got absent))
                   (let ([inner
                          (check-refinement (cadr requirement) (cadr entry)
                                            bounds)])
                     (and inner
                          `(refusal (field ,field) ,@(cdr inner)))))])
         failure))
     requirements))

  ;; Walks declared requirements once, when the schema bundle is built, so a
  ;; malformed declaration fails loudly at startup instead of at some later
  ;; proposal, where it would surface as either a crash or -- worse -- as a
  ;; refusal blaming the model's value. bound-symbols names the symbols the
  ;; caller is prepared to resolve; anything else in a bound position is a
  ;; declaration bug.
  (define (validate-declarations requirements bound-symbols)
    (for-all
     (lambda (requirement)
       (unless (and
                (pair? requirement)
                (= (length requirement) 2)
                (symbol? (car requirement))
                (pair? (cadr requirement))
                (pair? (cdadr requirement)))
         (error 'validate-declarations
                "malformed refinement declaration" requirement))
       (let walk ([spec (cadr requirement)])
         (unless (and (pair? spec) (symbol? (car spec)) (pair? (cdr spec)))
           (error 'validate-declarations "malformed refinement" spec))
         (case (car spec)
           [(is)
            (unless (memq (cadr spec) '(string integer boolean symbol))
              (error 'validate-declarations "unknown base type" spec))]
           [(one-of)
            (unless (pair? (cdr spec))
              (error 'validate-declarations "empty enum" spec))]
           [(int)
            (unless (= (length spec) 3)
              (error 'validate-declarations "range needs exactly two bounds" spec))
            (for-each
             (lambda (bound)
               (unless (or (integer? bound) (memq bound bound-symbols))
                 (error 'validate-declarations "unresolvable bound symbol" spec)))
             (cdr spec))]
           [(len)
            (unless (= (length spec) 3)
              (error 'validate-declarations "length needs exactly two bounds" spec))
            (for-each
             (lambda (bound)
               (unless (or (integer? bound) (memq bound bound-symbols))
                 (error 'validate-declarations "unresolvable bound symbol" spec)))
             (cdr spec))]
           [(matches)
            (unless (pattern-procedure (cadr spec))
              (error 'validate-declarations "unknown named pattern" spec))]
           [(each) (walk (cadr spec))]
           [else (error 'validate-declarations "unknown refinement kind" spec)]))
       #t)
     requirements))

  ;; The horizon this vocabulary owes (SYNTHESIS.md §4): a closed grammar
  ;; deletes task space invisibly, so what became inexpressible is a decision
  ;; on the record. Adding a form or a pattern here must revisit these.
  (define refinement-horizon
    `(refinement-horizon
      v1
      (cannot-express
       (flow-taint-across-proposals
        "A value read by an earlier effect and reused as an argument in a later proposal carries no recorded taint; sinks are guarded only by their own frozen patterns, never by where the value came from.")
       (conjunction-of-refinements
        "One field carries exactly one refinement; compound requirements must freeze into the named pattern table.")
       (cross-field-constraints
        "write-file's content-length<=max-bytes and every coupling between two arguments of one proposal stay hand-written beside the declarations.")
       (unbounded-lengths
        "Every length carries both bounds, so a field that must accept any length -- apply-patch's base-tree -- cannot be declared here and stays hand-checked with its older, weaker check.")
       (general-predicates
        "There is no predicate language, no regex engine, and no SMT step; new constraint shapes are new kinds or named patterns.")
       (brands-beyond-fields
        "Nominal identity is the argument set's field names; no value carries a brand tag across proposals."))))
  )
