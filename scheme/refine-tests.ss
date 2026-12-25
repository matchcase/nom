#! /usr/bin/env chez --program
;; The refinement vocabulary: a closed grammar over tool-argument values,
;; as described in CRITIQUE.md §6. What a check
;; returns on failure is load-bearing -- it is the verbatim type error the
;; correcting model acts on -- so these pins assert exact refusal datums,
;; not merely pass/fail. Every expected/got field below is a rendered
;; string, because that is what the checker emits; kinds, patterns, fields,
;; and indices are symbols and numbers. The horizon at the bottom publishes
;; what the grammar cannot express; adding a kind or a pattern must revisit
;; it.
(import (chezscheme)
        (nom base)
        (nom refine))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'refine-tests "check failed" label actual 'expected expected)))

(define (raises? thunk)
  (guard [condition (else #t)]
    (thunk)
    #f))

(define no-bounds '())

;; -- the six forms, satisfied and violated -------------------------------

(check 'base-shape-passes
       (check-refinement '(is string) "x" no-bounds)
       #f)
(check 'base-shape-names-the-mismatch
       (check-refinement '(is boolean) "yes" no-bounds)
       `(refusal
         (kind is)
         (expected "boolean")
         (got "string of length 3")))

(check 'enum-passes
       (check-refinement '(one-of "GET" "POST") "GET" no-bounds)
       #f)
(check 'enum-failure-shows-the-set
       (check-refinement '(one-of "GET" "POST") "DELETE" no-bounds)
       `(refusal
         (kind one-of)
         (expected "GET|POST")
         (got "string of length 6")))

(check 'range-passes
       (check-refinement '(int 1 600000) 42 no-bounds)
       #f)
(check 'range-failure-shows-the-bound
       (check-refinement '(int 1 600000) -5 no-bounds)
       `(refusal
         (kind int)
         (expected "1..600000")
         (got "integer -5")))
(check 'range-refuses-non-integers
       (check-refinement '(int 1 600000) "42" no-bounds)
       `(refusal
         (kind int)
         (expected "1..600000")
         (got "string of length 2")))

(check 'length-string-passes
       (check-refinement '(len 1 512) "needle" no-bounds)
       #f)
(check 'length-list-passes
       (check-refinement '(len 0 64) '(a b c) no-bounds)
       #f)
(check 'length-failure-measures-the-value
       (check-refinement '(len 1 4) "" no-bounds)
       `(refusal
         (kind len)
         (expected "1..4")
         (got "string of length 0")))
(check 'length-of-a-non-sequence-is-not-a-length-error
       (check-refinement '(len 1 4) 7 no-bounds)
       `(refusal
         (kind len)
         (expected "1..4")
         (got "integer 7")))

(check 'named-pattern-passes
       (check-refinement '(matches program-name) "python3" no-bounds)
       #f)
(check 'named-pattern-failure-carries-the-name
       (check-refinement '(matches program-name) "sh;rm" no-bounds)
       `(refusal
         (kind matches)
         (pattern program-name)
         (got "string of length 5")))

(check 'each-passes
       (check-refinement '(each (len 0 4096)) '("a" "bb") no-bounds)
       #f)
;; The index is the repair loop's location; the inner datum is its cause.
(check 'each-reports-the-offending-index
       (check-refinement '(each (int 0 10)) '(5 11 3) no-bounds)
       `(refusal
         (kind each)
         (index 1)
         (inner
          (refusal
           (kind int)
           (expected "0..10")
           (got "integer 11")))))

;; -- bound symbols -------------------------------------------------------

(check 'bound-symbols-resolve
       (check-refinement
        '(int 1 segment-limit) 65536 '((segment-limit . 65536)))
       #f)
(check 'resolved-failures-render-the-symbolic-bound
       (check-refinement
        '(int 1 segment-limit) 99999999 '((segment-limit . 65536)))
       `(refusal
         (kind int)
         (expected "1..segment-limit")
         (got "integer 99999999")))
(check 'an-unbound-symbol-is-a-declaration-bug
       (raises?
        (lambda ()
          (check-refinement '(int 1 missing-bound) 1 no-bounds)))
       #t)
(check 'an-unknown-base-type-is-a-declaration-bug-too
       ;; It must raise, not refuse: a silent refusal blames the model for
       ;; what the vocabulary never said.
       (raises?
        (lambda () (check-refinement '(is regex) "x" no-bounds)))
       #t)

(check 'enum-literals-render-whatever-they-are
       (check-refinement '(one-of 200 404) 500 no-bounds)
       `(refusal
         (kind one-of)
         (expected "200|404")
         (got "integer 500")))

;; -- declarations are audited before any proposal meets them -------------

(check 'the-auditor-passes-well-formed-declarations
       (validate-declarations
        '((path (matches workspace-path))
          (max-bytes (int 1 segment-limit))
          (argv (each (matches safe-argv-entry))))
        '(segment-limit list-bound))
       #t)
(check 'the-auditor-catches-an-unknown-pattern
       (raises?
        (lambda ()
          (validate-declarations '((x (matches nope))) '())))
       #t)
(check 'the-auditor-catches-an-unknown-base-type
       (raises?
        (lambda ()
          (validate-declarations '((x (is regex))) '())))
       #t)
(check 'the-auditor-catches-an-unresolvable-bound
       (raises?
        (lambda ()
          (validate-declarations '((n (int 1 limit))) '(other-bound))))
       #t)
(check 'the-auditor-catches-an-empty-enum
       (raises?
        (lambda ()
          (validate-declarations '((x (one-of))) '())))
       #t)
(check 'the-auditor-catches-an-unknown-kind
       (raises?
        (lambda ()
          (validate-declarations '((x (regex "^a"))) '())))
       #t)
(check 'an-unknown-pattern-is-a-declaration-bug
       (raises?
        (lambda ()
          (check-refinement '(matches no-such-pattern) "x" no-bounds)))
       #t)

;; -- several failures are reported together ------------------------------
;;
;; The repair loop feeds back every type error verbatim in one round trip.

(define requirements
  '((path (matches workspace-path))
    (network (is boolean))))
(define failures
  (check-refinements
   requirements
   '((path "/etc/passwd") (network "maybe"))
   no-bounds))
(check 'every-declared-field-is-checked
       (length failures)
       2)
(check 'first-failure-names-the-field
       (car failures)
       `(refusal
         (field path)
         (kind matches)
         (pattern workspace-path)
         (got "string of length 11")))
(check 'second-failure-names-its-field-too
       (cadr failures)
       `(refusal
         (field network)
         (kind is)
         (expected "boolean")
         (got "string of length 5")))
(check 'an-absent-declared-field-says-so
       (car
        (check-refinements
         '((max-bytes (int 1 100))) '((path "x")) no-bounds))
       `(refusal (field max-bytes) (kind required) (got absent)))
(check 'all-fields-present-and-valid-means-no-refusals
       (check-refinements
        requirements
        '((path "src/main.rs") (network #t))
        no-bounds)
       '())

;; -- the frozen patterns -------------------------------------------------

(check 'workspace-paths-are-relative
       (workspace-path? "/etc/passwd") #f)
(check 'workspace-paths-refuse-traversal
       (workspace-path? "../secret") #f)
(check 'workspace-paths-refuse-git-anywhere-in-the-path
       (and
        (workspace-path? ".git/config")
        (workspace-path? ".GIT/config")
        (workspace-path? "vendor/.git/config"))
       #f)
(check 'a-dotted-suffix-is-not-git
       (workspace-path? ".gitattributes") #t)
(check 'ordinary-workspace-paths-pass
       (workspace-path? "src/main.rs") #t)
(check 'program-names-refuse-metacharacters
       (program-name? "sh;rm") #f)
(check 'argv-lists-cap-at-sixty-four
       (let ([sixty-five (make-list 65 "x")])
         (check-refinement '(matches argv-list) sixty-five no-bounds))
       `(refusal
         (kind matches)
         (pattern argv-list)
         (got "list of length 65")))
(check 'search-patterns-are-bounded-literals
       (check-refinement
        '(matches search-pattern) (make-string 513 #\a) no-bounds)
       `(refusal
         (kind matches)
         (pattern search-pattern)
         (got "string of length 513")))
(check 'the-list-root-may-be-the-whole-workspace
       (check-refinement '(matches list-root) "." no-bounds)
       #f)

;; -- closed sets are audited ----------------------------------------------

;; Same census discipline as `tool-vocabulary': pin the names, so adding one
;; is a decision on the record rather than silent growth.
(check 'the-pattern-table-is-exactly-this-closed-set
       (map car named-patterns)
       '(workspace-path
         list-root
         program-name
         safe-argv-entry
         search-pattern
         argv-list))
(check 'the-horizons-cannot-express-list-carries-every-entry
       (map
        car
        (cdr (assq 'cannot-express (cddr refinement-horizon))))
       '(flow-taint-across-proposals
         conjunction-of-refinements
         cross-field-constraints
         unbounded-lengths
         general-predicates
         brands-beyond-fields))

(printf "PASS refine: ~d checks\n" checks)
