#! /usr/bin/env chez --program
(import (chezscheme)
        (nom base)
        (nom artifact)
        (nom context)
        (nom domain)
        (nom policy))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'policy-tests "check failed" label actual 'expected expected)))

(define policy (make-default-policy))
(define provider-adapter
  '(provider-adapter
    "provider:fake"
    "provider:fake:v1"
    "deployment:local"
    "configuration:test"))
(define context-policy
  (make-context-policy
   "context:default"
   32768
   1
   2
   (make-fold-limits 19000 10000 3000)))
(define route
  (make-route
   "route:coding"
   'coding
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '(read-file write-file run-process git-status)
   4096
   '(pricing 1000000 100000 1250000 2000000 10)
   '(cellular 1 100 (research verification) 3 1)
   1))
(define (child-route id kind)
  (make-route
   id
   kind
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '(read-file write-file run-process git-status)
   4096
   '(pricing 1000000 100000 1250000 2000000 10)
   '(never)
   1))
(define research-route (child-route "route:research" 'research))
(define verification-route
  (child-route "route:verification" 'verification))
(define budget (make-budget "budget:session" 1000000 'usd-micros))

(define state0 (make-empty-state "session:policy"))
(define state
  (apply-batch
   state0
   (materialize-transition
    state0
    "input:init"
    (make-transition
     '(initialized)
     `((entity-created ,policy)
       (entity-created ,route)
       (entity-created ,research-route)
       (entity-created ,verification-route)
       (entity-created ,budget))
     '()))))

(check 'route (entity-id (find-route state 'coding)) "route:coding")
(check 'split (car (route-work state 'coding 150 200000)) 'split)
(check 'single (car (route-work state 'coding 10 200000)) 'single)
(check
 'unfunded-stays-single
 (car (route-work state 'coding 150 2))
 'single)

(define (priced-route id kind pricing split)
  (make-route
   id
   kind
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '(read-file)
   4096
   pricing
   split
   1))
(define cheap-parent
  (priced-route
   "route:cheap-parent"
   'coding
   '(pricing 1 1 1 1 0)
   '(cellular 1 1 (research verification) 3 1)))
(define expensive-research
  (priced-route
   "route:expensive-research"
   'research
   '(pricing 10000000 10000000 10000000 10000000 1000000)
   '(never)))
(define expensive-verification
  (priced-route
   "route:expensive-verification"
   'verification
   '(pricing 10000000 10000000 10000000 10000000 1000000)
   '(never)))
(define asymmetric-state0 (make-empty-state "session:asymmetric"))
(define asymmetric-state
  (apply-batch
   asymmetric-state0
   (materialize-transition
    asymmetric-state0
    "input:asymmetric"
    (make-transition
     '(initialized)
     `((entity-created ,policy)
       (entity-created ,cheap-parent)
       (entity-created ,expensive-research)
       (entity-created ,expensive-verification))
     '()))))
(check
 'cost-asymmetric-stays-single
 (car
  (route-work
   asymmetric-state 'coding 100 1000000000))
 'single)
(check 'reservation (route-reservation route 1000) 9454)
(check 'usage-cost
       (route-usage-cost route 1000 200 100 50)
       955)
(check 'invalid-usage-partition
       (route-usage-cost route 100 80 30 0)
       #f)
(check 'budget (budget-can-reserve? budget 9454) #t)
(check 'path-good (workspace-path? "src/main.rs") #t)
(check 'path-traversal (workspace-path? "../secret") #f)
(check 'path-absolute (workspace-path? "/etc/passwd") #f)
;; The git directory is refused at validation. A write into .git/config could
;; otherwise define filter.<name>.clean, which git executes during the diff
;; performed by the auto-approved git-status, turning one approved write into
;; an unapproved execution.
(check 'path-git-config (workspace-path? ".git/config") #f)
(check 'path-git-hook (workspace-path? ".git/hooks/pre-commit") #f)
(check 'path-git-case (workspace-path? ".GIT/config") #f)
(check 'path-git-nested (workspace-path? "vendor/.git/config") #f)
(check 'path-gitattributes (workspace-path? ".gitattributes") #t)

(define content
  (make-artifact-ref
   (sha256-hex (string->utf8 "new"))
   3
   "text/plain"))
(define write-proposal
  (validate-tool-proposal
   state
   "session:policy"
   "scope:root"
   "proposal:write"
   'write-file
   1
   `((path "src/main.rs")
     (content ,content)
     (expected (absent))
     (max-bytes 100))))

(check 'write-valid (validated-proposal? write-proposal) #t)
(check 'write-decision
       (validated-decision write-proposal)
       'approval)
(check 'binding-stable
       (recompute-execution-digest
        state
        "session:policy"
        "scope:root"
        "proposal:write"
        'write-file
        1
        `((max-bytes 100)
          (expected (absent))
          (content ,content)
          (path "src/main.rs")))
       (validated-execution-digest write-proposal))

(define injection
  (validate-tool-proposal
   state
   "session:policy"
   "scope:root"
   "proposal:process"
   'run-process
   1
   '((program "sh;rm")
     (argv ())
     (cwd ".")
     (timeout-ms 1000)
     (output-max 1000)
     (network #f))))
(check 'program-injection (car injection) 'invalid)
;; The refusal is structured data, not prose: field, kind, pattern, and the
;; actual value's shape, all at once -- the verbatim type error a correcting
;; turn feeds back to the model, instead of a
;; sentence it must parse.
(check 'program-injection-names-the-field-and-kind
       (caddr injection)
       `(refusals
         (refusal
          (field program)
          (kind matches)
          (pattern program-name)
          (got "string of length 5"))))
;; The model-facing bundle carries the same declarations the validator
;; enforces: one source of truth, projected twice.
(check 'schemas-carry-the-refinements-they-enforce
       (let ([entry
              (assq
               'run-process
               (list-ref (canonical-tool-schemas '(run-process)) 2))])
         (and (assq 'refinements (cdr entry)) #t))
       #t)

;; An unknown tool is a typed verdict, not a crash laundered through the
;; guard into prose: the else branch below owns it because
;; declared-refusal declines to destructure a schema entry that does not
;; exist.
(check 'unknown-tools-are-typed-not-crashed
       (validate-tool-proposal
        state
        "session:policy"
        "scope:root"
        "proposal:unknown"
        'no-such-tool
        1
        '((path "x")))
       '(invalid unknown-tool no-such-tool))

;; base-tree keeps its older, weaker admissibility: any positive length.
;; The grammar cannot declare an unbounded length and the horizon says so,
;; so the field stays hand-checked rather than silently capped.
(check 'a-five-thousand-character-tree-still-validates
       (validated-proposal?
        (validate-tool-proposal
         state
         "session:policy"
         "scope:root"
         "proposal:long-tree"
         'apply-patch
         1
         `((patch ,content)
           (base-tree ,(make-string 5000 #\a))
           (max-bytes 100))))
       #t)

;; The census discipline applies to declarations as much as to pattern
;; names: pin which fields each tool declares, so a field gaining or losing
;; coverage is a decision on the record.
(check 'declared-refinements-cover-exactly-these-fields
       (map
        (lambda (entry)
          (cons (car entry)
                (map
                 car
                 (cdr (assq 'refinements (cdr entry))))))
        (list-ref (canonical-tool-schemas (tool-vocabulary)) 2))
       '((apply-patch max-bytes)
         (git-status max-bytes)
         (list-files root max-entries)
         (read-file path max-bytes)
         (run-process program argv cwd timeout-ms output-max network)
         (search-files pattern root max-matches)
         (write-file path max-bytes)))


;; Reads are automatic so that ordinary work does not stop for an approval on
;; every source file. Dotfiles are where the credentials live -- .env, .npmrc,
;; .aws/credentials, .ssh keys, .netrc -- and an automatic read publishes them
;; as an artifact and folds them into the next provider prompt. The escalation
;; is one-way and is driven by the validated footprint, not by a list of
;; filenames that fails open on the next name nobody thought of.
(define (read-decision path)
  (let ([validated
         (validate-tool-proposal
          state
          "session:policy"
          "scope:root"
          "proposal:read"
          'read-file
          1
          `((path ,path) (max-bytes 100)))])
    (and (validated-proposal? validated)
         (validated-decision validated))))

(check 'ordinary-read-stays-automatic (read-decision "src/main.rs") 'auto)
(check 'dotfile-read-needs-approval (read-decision ".env") 'approval)
(check 'nested-dotfile-read-needs-approval
       (read-decision ".aws/credentials")
       'approval)
(check 'dotfile-below-a-directory-needs-approval
       (read-decision "vendor/.npmrc")
       'approval)
(check 'dot-directory-read-needs-approval
       (read-decision ".ssh/id_ed25519")
       'approval)
(check 'dotted-suffix-is-not-a-dotfile
       (read-decision "src/main.test.rs")
       'auto)

(define (listing-decision root)
  (let ([validated
         (validate-tool-proposal
          state
          "session:policy"
          "scope:root"
          "proposal:list"
          'list-files
          1
          `((root ,root) (max-entries 10)))])
    (and (validated-proposal? validated)
         (validated-decision validated))))

(check 'workspace-listing-stays-automatic (listing-decision ".") 'auto)
(check 'dot-directory-listing-needs-approval (listing-decision ".ssh") 'approval)

;; Escalation never softens a rule that already demands approval, and the
;; write path is unchanged.
(check 'approval-rule-is-not-weakened
       (validated-decision write-proposal)
       'approval)

(define tiny-rate-route
  (make-route
   "route:tiny-rates"
   'research
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '(read-file)
   1
   '(pricing 1 1 1 0 0)
   '(never)
   1))
(check 'partition-rounding-reserved
       (route-reservation tiny-rate-route 3)
       3)
(check 'partition-rounding-settled
       (route-usage-cost tiny-rate-route 3 1 1 0)
       3)
(check
 'reservation-dominates-small-partitions
 (for-all
  (lambda (total)
    (for-all
     (lambda (cache-read)
       (for-all
        (lambda (cache-write)
          (<=
           (route-usage-cost
            tiny-rate-route
            total
            cache-read
            cache-write
            0)
           (route-reservation tiny-rate-route total)))
        (iota (+ (- total cache-read) 1))))
     (iota (+ total 1))))
  (iota 20))
 #t)

;; A footprint states which paths an operation touches. For a `path-checked`
;; tool the adapter enforces exactly that, so the statement is a guarantee. For
;; an `opaque` tool it is a declaration the adapter cannot enforce -- the
;; process runs whatever it likes -- and the two must not read alike in a
;; durable receipt. `hosts` already said so inline with `network-unenforced`;
;; `reads` and `writes` now do too.
(define (footprint-of tool args)
  (let ([validated
         (validate-tool-proposal
          state "session:policy" "scope:root" "proposal:footprint"
          tool 1 args)])
    (and (validated-proposal? validated)
         (validated-footprint validated))))

(define (footprint-field footprint field)
  (cadr (assq field (cdr footprint))))

(check 'enforced-read-footprint-is-a-guarantee
       (footprint-field
        (footprint-of 'read-file '((path "src/main.rs") (max-bytes 100)))
        'reads)
       '("src/main.rs"))
(check 'opaque-read-footprint-says-it-is-unenforced
       (footprint-field
        (footprint-of 'git-status '((max-bytes 100)))
        'reads)
       '("." paths-unenforced))
(check 'opaque-write-footprint-says-it-is-unenforced
       (footprint-field
        (footprint-of
         'run-process
         '((program "make") (argv ("test")) (cwd ".")
           (timeout-ms 1000) (output-max 100) (network #f)))
        'writes)
       '("." paths-unenforced))

;; The marker is a symbol, not a path, so it cannot be mistaken for one by the
;; dotfile escalation that reads the same lists.
(check 'the-unenforced-marker-is-not-a-path
       (validated-decision
        (validate-tool-proposal
         state "session:policy" "scope:root" "proposal:marker"
         'git-status 1 '((max-bytes 100))))
       'auto)

;; The autonomous posture. Its whole point is that an unattended drive never
;; parks on a grant for an ordinary edit, and its one deliberate exception is
;; that touching a credential still asks. Both halves are pinned: without the
;; first the mode does nothing, and without the second it hands the workspace's
;; secrets to a third-party model with nobody watching.
(define autonomous-state
  (let ([empty (make-empty-state "session:autonomous")])
    (apply-batch
     empty
     (materialize-transition
      empty
      "input:init"
      (make-transition
       '(initialized)
       `((entity-created ,(make-autonomous-policy))
         (entity-created ,route)
         (entity-created ,research-route)
         (entity-created ,verification-route)
         (entity-created ,budget))
       '())))))

(define (autonomous-decision proposal tool args)
  (validated-decision
   (validate-tool-proposal
    autonomous-state "session:autonomous" "scope:root" proposal
    tool 1 args)))

(check 'an-ordinary-write-needs-no-grant
       (autonomous-decision
        "proposal:auto-write" 'write-file
        `((path "src/main.rs") (content ,content) (expected (absent))
          (max-bytes 100)))
       'auto)
(check 'and-neither-does-a-process
       (autonomous-decision
        "proposal:auto-process" 'run-process
        '((program "make") (argv ("test")) (cwd ".")
          (timeout-ms 1000) (output-max 100) (network #f)))
       'auto)
(check 'but-a-credential-still-asks
       (autonomous-decision
        "proposal:auto-secret" 'read-file
        '((path ".env") (max-bytes 100)))
       'approval)
(check 'and-so-does-writing-one
       (autonomous-decision
        "proposal:auto-secret-write" 'write-file
        `((path ".ssh/id_ed25519") (content ,content) (expected (absent))
          (max-bytes 100)))
       'approval)

;; Search is read-only, so it decides `auto` under the supervised default too --
;; it is the cheap alternative to shelling out through run-process, and putting
;; a grant in front of it would just push the model back to the opaque path.
(check 'search-needs-no-grant
       (validated-decision
        (validate-tool-proposal
         state "session:policy" "scope:root" "proposal:search"
         'search-files 1
         '((pattern "needle") (root ".") (max-matches 10))))
       'auto)
;; An empty pattern matches every line of every file: the listing tool in
;; disguise, and the most expensive way to ask for nothing.
(check 'an-empty-pattern-is-refused
       (validated-proposal?
        (validate-tool-proposal
         state "session:policy" "scope:root" "proposal:search-empty"
         'search-files 1
         '((pattern "") (root ".") (max-matches 10))))
       #f)

;; A source bound has to reach the first place a fold may split, and that is a
;; whole turn away rather than a segment away. The two differ by more than a
;; factor of two -- a turn is `calls * segment + output` -- so there is a band
;; of routes that hold a maximal segment and still cannot reach a split point.
;; The route below is one, built to pass every other capacity check: its bounds
;; are large, its envelopes fit its window, and the split-window inequality
;; holds. It is refused only because 100000 bytes of source stop 13332 bytes
;; short of the first node the fold could cut at, which would have been
;; `no-protocol-closed-source` on every fold for the life of the session.
(define reach-context
  (make-context-policy
   "context:reach" 400000 1 2
   (make-fold-limits 100000 10000 250000)))
(define reach-route
  (make-route
   "route:reach" 'coding "provider:fake" provider-adapter
   "endpoint:test" "model:test" "nom-canonical-v1"
   reach-context '(read-file) 20000
   '(pricing 1000000 100000 1250000 2000000 10)
   '(never) 1))
(check 'a-turn-is-several-segments-wide
       (list (route-segment-limit reach-route)
             (route-turn-limit reach-route))
       '(46666 113332))
(check 'this-route-holds-a-whole-segment
       (>= 100000 (route-segment-limit reach-route))
       #t)
;; And satisfies the window, which is why that check cannot stand in for this
;; one. `route-segment-limit` is solved from the window, so the window holds
;; with equality for any bounds at all: it constrains `source + rebase` and
;; never the source on its own.
(check 'and-satisfies-the-split-window
       (>= (+ 100000 250000)
           (+ (route-context-allowance reach-route)
              (* 2 (route-turn-limit reach-route))))
       #t)
(check 'but-does-not-reach-the-first-split-point
       (>= 100000 (route-turn-limit reach-route))
       #f)
;; The shipped defaults do reach it, and with room: 150000 of source against a
;; 128340-byte turn. That margin is what an output limit spends -- the source
;; bound covers the turn for any output limit up to 122600 bytes, which is well
;; past what a coding route asks for.
(define shipped-context
  (make-context-policy
   "context:shipped" 400000 1 2
   (make-fold-limits 150000 32768 152400)))
(define shipped-route
  (make-route
   "route:shipped" 'coding "provider:fake" provider-adapter
   "endpoint:test" "model:test" "nom-canonical-v1"
   shipped-context '(read-file) 90112
   '(pricing 1000000 100000 1250000 2000000 10)
   '(never) 1))
(check 'the-shipped-route-reaches-its-first-split-point
       (list (route-turn-limit shipped-route)
             (>= 150000 (route-turn-limit shipped-route)))
       '(128340 #t))

;; The route selection field (A3 step 3). Defaults to selection-summarized; an
;; explicit symbol is stored; an unknown symbol is refused at construction.
(check 'route-selection-default
       (route-selection route)
       'selection-summarized)
(check 'route-selection-explicit
       (route-selection
        (make-route
         "route:retrieval"
         'coding
         "provider:fake"
         provider-adapter
         "endpoint:test"
         "model:test"
         "nom-canonical-v1"
         context-policy
         '(read-file)
         4096
         '(pricing 1000000 100000 1250000 2000000 10)
         '(never)
         1
         'selection-retrieval))
       'selection-retrieval)
(check 'route-selection-unknown-refused
       (guard [condition (else 'refused)]
         (make-route
          "route:bogus"
          'coding
          "provider:fake"
          provider-adapter
          "endpoint:test"
          "model:test"
          "nom-canonical-v1"
          context-policy
          '(read-file)
          4096
          '(pricing 1000000 100000 1250000 2000000 10)
          '(never)
          1
          'selection-bogus))
       'refused)

;; --- oracle declarations in the registry -----------------------------------

(define oracle-policy
  (make-policy "policy:oracles" 1
               (entity-field (make-default-policy) 'rules)
               (append
                (entity-field (make-default-policy) 'adapters)
                (list '(oracle "provider:human" human "h:v1" "deployment:local")
                      '(oracle "provider:cache" cache "c:v1" "deployment:local")))
               '(approval-defaults)))

(check 'oracle-entries-validate-as-registry-rows
       (filter (lambda (e) (eq? (car e) 'oracle))
               (entity-field oracle-policy 'adapters))
       '((oracle "provider:human" human "h:v1" "deployment:local")
         (oracle "provider:cache" cache "c:v1" "deployment:local")))

(check 'oracle-for-resolves-a-declared-provider
       (oracle-for oracle-policy "provider:cache")
       '(oracle "provider:cache" cache "c:v1" "deployment:local"))

(check 'oracle-for-misses-an-undeclared-provider
       (oracle-for oracle-policy "provider:stranger") #f)

(check 'a-bad-oracle-kind-is-refused-at-construction
       (guard
           [condition (else 'refused)]
         (make-policy "policy:bad-oracle" 1
                      (entity-field (make-default-policy) 'rules)
                      (append
                       (entity-field (make-default-policy) 'adapters)
                       (list '(oracle "provider:x" psychic "p:v1" "d")))
                      '(approval-defaults)))
       'refused)

(printf "PASS policy: ~d checks\n" checks)
