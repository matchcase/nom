#!r6rs
(import (chezscheme)
        (nom artifact)
        (nom base)
        (nom context)
        (nom domain)
        (nom platform)
        (nom policy)
        (nom reducer)
        (nom store)
        (nom tools))

(define checks 0)
(define fixture-counter 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'tools-tests "check failed" name actual 'expected expected)))

(define arguments (command-line))
(define database (cadr arguments))
(define workspace-input (caddr arguments))
(mkdir workspace-input)
(define workspace (canonical-directory workspace-input))

(define store (create-store database "session:tools"))
(define init
  (publish-artifact!
   store "text/plain" (string->utf8 "Tools test.")))
(define context-policy
  (make-context-policy
   "context:tools"
   32768
   1
   2
   (make-fold-limits 19000 10000 3000)))
(define route
  (make-route
   "route:coding"
   'coding
   "provider:test"
   '(provider-adapter
     "provider:test"
     "provider:test:v1"
     "deployment:local"
     "configuration:test")
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   context-policy
   '(read-file list-files search-files write-file apply-patch run-process
               git-status)
   1024
   '(pricing 0 0 0 0 0)
   '(never)
   1))
(define empty (make-empty-state "session:tools"))
(define initialized
  (apply-batch
   empty
   (materialize-transition
    empty
    "input:initialize"
    (reduce
     empty
     (make-local-principal "principal:local")
     `(initialize
       ,workspace
       ,init
       ,(make-default-policy)
       (,route)
       ,(make-budget "budget:tools" 1000000 'usd-micros)
       "lineage:main"
       "scope:root")))))

(define (adapter-for tool)
  (make-effect-identity
   (string-append "builtin:" (symbol->string tool) ":v1")
   (string-append "builtin:" (symbol->string tool) ":v1")
   "deployment:local"))

(define (tool-state label tool args preconditions effect-state)
  (set! fixture-counter (+ fixture-counter 1))
  (let* ([suffix (symbol->string label)]
         [proposal-id (string-append "proposal:" suffix)]
         [effect-id (string-append "effect:" suffix)]
         [proposal
          (make-entity
           'proposal proposal-id 0 'authorized
           `((scope "scope:root")
             (work ,(string-append "work:" suffix))
             (provider ,(string-append "provider:" suffix))
             (tool ,tool)
             (schema 1)
             (raw-artifact ,init)
             (args ,args)
             (execution-binding (binding ,suffix))
             (approval #f)
             (authorization ,(string-append "authorization:" suffix))
             (effect ,effect-id)
             (rejection #f)
             (outcome #f)))]
         [effect
          (make-entity
           'effect-attempt effect-id 0 effect-state
           `((scope "scope:root")
             (work ,(string-append "work:" suffix))
             (proposal ,proposal-id)
             (authorization ,(string-append "authorization:" suffix))
             (await ,(string-append "await:" suffix))
             (execution-digest ,(string-append "digest:" suffix))
             (adapter ,(adapter-for tool))
             (containment path-checked)
             (footprint
              (footprint
               (reads ())
               (writes ())
               (hosts ())
               (repositories ())))
             (preconditions ,preconditions)
             (start-obligation ,(string-append "obligation:" suffix))
             (outcome #f)
             (receipt #f)
             (reconciliation #f)))]
         [transition
          (make-transition
           `(fixture ,label)
           `((entity-created ,proposal)
             (entity-created ,effect))
           '())])
    (values
     (apply-batch
      initialized
      (materialize-transition
       initialized
       (string-append
        "fixture:" (number->string fixture-counter))
       transition))
     effect-id)))

(define (execution state effect-id . maybe-cancellation)
  (apply execute-effect! store state effect-id maybe-cancellation))

(define (outcome-output outcome)
  (let ([receipt-data (caddr outcome)])
    (caddr receipt-data)))

(define source-path
  (resolve-workspace-target workspace "source.txt"))
(atomic-write-file source-path (string->utf8 "source contents\n"))

(let-values
    ([(state effect-id)
      (tool-state
       'read
       'read-file
       '((path "source.txt") (max-bytes 1024))
       '(preconditions)
       'started)])
  (let* ([outcome
          (effect-execution-outcome
           (execution state effect-id))]
         [output (outcome-output outcome)])
    (check 'read-observed (list-head outcome 2) '(observed succeeded))
    (check 'read-bytes
           (utf8->string (read-artifact store output))
           "source contents\n")
    ;; #f, not `world-unavailable`: a read-only effect did not touch the
    ;; world, which is a different fact from being unable to name it.
    (check 'a-read-only-effect-records-no-world
           (list-ref (caddr outcome) 7)
           #f)))

(mkdir (string-append workspace "/.git"))
(atomic-write-file
 (string-append workspace "/.git/internal")
 (string->utf8 "hidden"))
(let-values
    ([(state effect-id)
      (tool-state
       'list
       'list-files
       '((root ".") (max-entries 100))
       '(preconditions)
       'started)])
  (let* ([outcome
          (effect-execution-outcome
           (execution state effect-id))]
         [listing
          (read-canonical
           (utf8->string
            (read-artifact
             store (outcome-output outcome))))])
    (check 'list-observed (cadr outcome) 'succeeded)
    (check 'git-internals-hidden
           (exists
            (lambda (entry)
              (string-prefix? ".git" (cadr entry)))
            (list-ref listing 3))
           #f)))

;; Search. The point of having this at all is that reaching a repository
;; through run-process means `opaque` containment for a read-only operation;
;; this one is path-checked, so the same confinement that hides .git from
;; list-files hides it here.
(atomic-write-file
 (string-append workspace "/haystack.txt")
 (string->utf8 "alpha\nNEEDLE-c41f here\ngamma\nNEEDLE-c41f again\n"))
(atomic-write-file
 (string-append workspace "/binary.bin")
 (make-bytevector 8 200))
(let-values
    ([(state effect-id)
      (tool-state
       'search
       'search-files
       '((pattern "NEEDLE-c41f") (root ".") (max-matches 100))
       '(preconditions)
       'started)])
  (let* ([outcome
          (effect-execution-outcome
           (execution state effect-id))]
         [result
          (read-canonical
           (utf8->string
            (read-artifact store (outcome-output outcome))))]
         [matches (list-ref result 5)])
    (check 'search-observed (cadr outcome) 'succeeded)
    (check 'search-finds-every-line (length matches) 2)
    (check 'search-reports-the-line-number
           (map caddr matches)
           '(2 4))
    (check 'search-reports-the-line
           (cadddr (car matches))
           "NEEDLE-c41f here")
    ;; A file whose bytes are not text is not a failed search -- otherwise one
    ;; binary anywhere makes the tool useless -- but it is not silently empty
    ;; either. A live run skipped a 278 KB source file and then reported the
    ;; constant defined in it as "not defined anywhere", which is the failure
    ;; mode of a bound that drops data without saying so.
    (check 'search-skips-unreadable-files
           (exists
            (lambda (entry) (string-prefix? "binary" (cadr entry)))
            matches)
           #f)
    (check 'but-names-them-as-unsearchable
           (cadr (list-ref result 6))
           '("binary.bin"))
    (check 'and-does-not-call-that-complete
           (list-ref result 4)
           'partial)
    (check 'search-hides-git-internals
           (exists
            (lambda (entry) (string-prefix? ".git" (cadr entry)))
            matches)
           #f)))

;; The receipt's unsearchable figure is a count, not the length of the bounded
;; sample beside it. Seventy unreadable files against a 64-entry sample used to
;; durably record "64": `partial` still fired, so absence was not falsely
;; licensed, but the number a later reader audits was wrong.
(mkdir (string-append workspace "/opaque"))
(let loop ([n 0])
  (when (< n 70)
    (atomic-write-file
     (string-append workspace "/opaque/blob-" (number->string n) ".bin")
     (make-bytevector 8 200))
    (loop (+ n 1))))
(let-values
    ([(state effect-id)
      (tool-state
       'search-opaque
       'search-files
       '((pattern "NEEDLE-c41f") (root "opaque") (max-matches 100))
       '(preconditions)
       'started)])
  (let* ([outcome
          (effect-execution-outcome
           (execution state effect-id))]
         [notes (list-ref (caddr outcome) 5)]
         [result
          (read-canonical
           (utf8->string
            (read-artifact store (outcome-output outcome))))])
    (check 'the-unsearchable-count-is-exact
           (cadr (assq 'unsearchable notes))
           70)
    (check 'while-the-named-sample-stays-bounded
           (length (cadr (list-ref result 6)))
           64)
    (check 'and-the-search-still-says-partial
           (list-ref result 4)
           'partial)))

;; Truncation has to be said out loud: "two matches" and "at least two matches"
;; are different answers and the rows alone cannot distinguish them.
(let-values
    ([(state effect-id)
      (tool-state
       'search-bounded
       'search-files
       '((pattern "NEEDLE-c41f") (root ".") (max-matches 1))
       '(preconditions)
       'started)])
  (let* ([outcome
          (effect-execution-outcome
           (execution state effect-id))]
         [result
          (read-canonical
           (utf8->string
            (read-artifact store (outcome-output outcome))))])
    (check 'search-stops-at-the-bound (length (list-ref result 5)) 1)
    (check 'search-admits-truncation (list-ref result 4) 'truncated)))

;; Replace the placeholder directory with a real Git repository before testing
;; Git-backed tools.
(run-argv "rm" '("-rf" ".git") workspace 5000 1024)
(check 'git-init
       (process-result-exit-code
        (run-argv "git" '("init" "-q") workspace 5000 4096))
       0)

(define same-status-path
  (resolve-workspace-target workspace "same-status.txt"))
(atomic-write-file same-status-path (string->utf8 "one\n"))
(define same-status-first (git-state-digest workspace))
(atomic-write-file same-status-path (string->utf8 "two\n"))
(define same-status-second (git-state-digest workspace))
(check
 'git-state-binds-untracked-content
 (string=? same-status-first same-status-second)
 #f)

;; The guarantee directly above is what a non-UTF-8 filename used to defeat.
;; Git reports paths as raw bytes; decoding them with `utf8->string`
;; substitutes U+FFFD instead of refusing, so `bad\xff` and a genuine `bad<fffd>`
;; collapse to one name, and the name handed back to `git hash-object` opens
;; the second file twice. The first file's content then never enters the
;; digest: rewriting it left the digest byte-identical, which is exactly the
;; statement apply-patch relies on `base_tree` to make. Chez encodes pathnames
;; as UTF-8, so the pair has to be created through the shell.
(define (git-state-refusal)
  (guard [condition (else (condition-message condition))]
    (git-state-digest workspace)
    'no-refusal))
(check
 'twin-fixture-created
 (process-result-exit-code
  (run-argv
   "sh"
   (list "-c"
         (string-append
          "printf 'AAA\\n' > \"$(printf 'twin\\377')\" && "
          "printf 'BBB\\n' > \"$(printf 'twin\\357\\277\\275')\""))
   workspace 5000 4096))
 0)
(check 'undecodable-untracked-path-refuses-the-digest
       (git-state-refusal)
       "Git returned a path that is not valid UTF-8")
(check
 'twin-fixture-removed
 (process-result-exit-code
  (run-argv
   "sh"
   (list "-c" "rm -f -- \"$(printf 'twin\\377')\" \"$(printf 'twin\\357\\277\\275')\"")
   workspace 5000 4096))
 0)
(check 'digest-returns-once-the-workspace-is-nameable
       (string? (git-state-digest workspace))
       #t)

;; --- a world is a position, not a fingerprint ---------------------------
;;
;; `git-state-digest` above proves a world has not moved and cannot name or
;; rebuild it: every part it observes, the tree oid included, is reduced to a
;; sha256 before it is returned. A second future needs the other thing.
;; research/WORLD-AUTHORITY.md.
(define world-repo (string-append workspace "-world"))
(mkdir world-repo)
(define (in-world-repo argv)
  (process-result-exit-code
   (run-argv "sh" (list "-c" argv) world-repo 20000 65536)))

(check 'world-repo-created
       (in-world-repo
        (string-append
         "git init -q -b main . && "
         "git config user.email t@nom.local && "
         "git config user.name nom && "
         "printf 'one\\n' > a.txt && git add a.txt && "
         "git commit -q -m seed"))
       0)

;; A directory that is not a repository has no position, and the record says
;; so rather than omitting it or inventing one. A fabricated position would be
;; worse than none: a promise the record cannot keep, discovered at mount
;; time, far from here.
(define not-a-repo (string-append workspace "-not-a-repo"))
(mkdir not-a-repo)
(check 'a-world-that-cannot-be-named-says-so
       (world-position store not-a-repo)
       '(world-unavailable not-a-git-workspace))

(define first-world (world-position store world-repo))

(check 'a-world-is-a-position
       (car first-world)
       'world)
;; One tree oid, in the clear -- which is the whole difference from the
;; digest. `write-tree` answers with a trailing newline, and an oid with a
;; newline in it is not an oid: it would be rejected by every git command
;; that received it back, at mount time, far from here.
(check 'and-names-a-tree-oid-with-no-newline-in-it
       (let ([oid (cadr first-world)])
         (list (string-length oid)
               (for-all
                (lambda (c)
                  (or (char-numeric? c)
                      (and (char>=? c #\a) (char<=? c #\f))))
                (string->list oid))))
       '(40 #t))
;; ...and that oid is a real object in the repository, retained by a ref so
;; `git gc` cannot reap it. An oid nothing keeps is a position that stops
;; existing on a schedule nobody controls.
(check 'and-the-tree-is-retained-against-gc
       (begin
         (check 'gc-runs
                (in-world-repo "git gc --prune=now --quiet")
                0)
         (in-world-repo
          (string-append "git cat-file -t " (cadr first-world)
                         " | grep -qx tree")))
       0)

;; Content-addressed: an unchanged world has one name.
(check 'an-unchanged-world-has-the-same-position
       (equal? (world-position store world-repo) first-world)
       #t)

;; ...and a changed one does not. Without this the check above passes on a
;; position that is constant.
(check 'a-changed-world-has-a-different-one
       (begin
         (check 'world-repo-changed
                (in-world-repo "printf 'two\\n' >> a.txt")
                0)
         (equal? (world-position store world-repo) first-world))
       #f)

;; The case that sank the first design: an UNTRACKED file moves the position.
;; `git diff` does not report untracked files and `hash-object` without `-w`
;; names their content without storing it, so a position built from HEAD's
;; tree and the two diffs could not see this at all -- and nearly every file
;; an agent creates is untracked until something adds it.
(define world-before-untracked (world-position store world-repo))
(check 'an-untracked-file-moves-the-position
       (begin
         (check 'untracked-file-created
                (in-world-repo "printf 'brand new\n' > b.txt")
                0)
         (equal? (world-position store world-repo) world-before-untracked))
       #f)

;; ...and its content is IN the position, not merely named by it. Mounting is
;; `read-tree` plus `checkout-index`, and this is the half the first design
;; could not have restored.
(check 'and-its-content-is-in-the-tree
       (in-world-repo
        (string-append
         "git cat-file -p " (cadr (world-position store world-repo))
         ":b.txt | grep -qx 'brand new'"))
       0)

;; --- mounting one --------------------------------------------------------
;;
;; The position is the durable thing; a mount is disposable and can be made
;; again from it. Which is why the bound is on MOUNTS: recording a world costs
;; a tree in an object database, materialising one costs a checkout, and a
;; session budget denominated in micros cannot express "at most eight of
;; those".

(define mount-root (string-append workspace "-mounts"))
(mkdir mount-root)
(define latest-world (world-position store world-repo))

(check 'a-world-mounts
       (car (world-mount! world-repo latest-world mount-root "one"))
       'mounted)

;; The whole world, not the part `git diff` can see: `b.txt` was never added,
;; and it is here.
(check 'and-the-mount-holds-the-untracked-file-too
       (process-result-exit-code
        (run-argv "sh" '("-c" "grep -qx 'brand new' b.txt")
                  (string-append mount-root "/one") 5000 4096))
       0)
(check 'and-the-tracked-modification
       (process-result-exit-code
        (run-argv "sh" '("-c" "grep -qx 'two' a.txt")
                  (string-append mount-root "/one") 5000 4096))
       0)
;; The mount is a git workspace of the source -- that is what makes it a
;; position-bearing workspace -- and none of the machinery that built it
;; survives into the world. `.nom-mount-index' is gone entirely; the gitdir
;; is machinery too, and git never stages it.
(check 'and-the-mount-is-a-git-workspace
       (process-result-exit-code
        (run-argv "sh" '("-c" "test -d .git && test ! -e .nom-mount-index")
                  (string-append mount-root "/one") 5000 4096))
       0)

;; Capturing a mount names the world it holds. This is the property the
;; whole world arc needed and did not have: an effect in a mount calls
;; `world-position' on that mount, and before the gitdir existed every
;; receipt from a forked cell recorded `(world-unavailable
;; not-a-git-workspace)'. A clean mount must capture back to exactly the
;; position it was made from. research/MOUNT-CAPTURE.md.
(check 'a-mount-captures-back-to-the-world-it-holds
       (world-position store (string-append mount-root "/one"))
       latest-world)

;; One position, two mounts. This is the property a second future needs and
;; the reason a mount is not the world.
(check 'one-world-mounts-twice
       (car (world-mount! world-repo latest-world mount-root "two"))
       'mounted)

(check 'and-not-twice-under-one-name
       (world-mount! world-repo latest-world mount-root "two")
       '(mount-refused already-mounted "two"))

;; A world that was never a position cannot be mounted, which is what
;; recording `world-unavailable` instead of #f is for.
(check 'an-absence-does-not-mount
       (car (world-mount! world-repo '(world-unavailable not-a-git-workspace)
                          mount-root "three"))
       'mount-refused)

;; Every path here is ROOT/NAME, so a name that is not a directory component
;; would put a checkout -- and later an `rm -rf` -- outside the root.
(check 'and-neither-does-a-name-that-escapes-the-root
       (map (lambda (name)
              (cadr (world-mount! world-repo latest-world mount-root name)))
            '(".." "../elsewhere" "a/b" "" "."))
       '(invalid-mount-name invalid-mount-name invalid-mount-name
                            invalid-mount-name invalid-mount-name))

;; A mount that fails after its directory exists must not keep the slot. An
;; unknown tree is the cheap way to reach that path: `read-tree` refuses, and
;; what is left behind has to be nothing.
(check 'a-failed-mount-keeps-no-slot
       (let* ([before (length (directory-list mount-root))]
              [refused
               (world-mount!
                world-repo
                `(world ,(make-string 40 #\b))
                mount-root "doomed")]
              [after (length (directory-list mount-root))])
         (list (car refused) (cadr refused) (= before after)))
       '(mount-refused unknown-tree #t))

;; The bound. Mounts already made count against it, so this fills the rest.
(check 'the-mount-bound-holds
       (let loop ([n 2])
         (if (= n world-mount-limit)
             (world-mount! world-repo latest-world mount-root "over")
             (begin
               (check 'filling-the-mount-root
                      (car (world-mount!
                            world-repo latest-world mount-root
                            (string-append "fill-" (number->string n))))
                      'mounted)
               (loop (+ n 1)))))
       `(mount-refused mount-limit-reached ,world-mount-limit))

;; ...and unmounting releases it, or the bound is a cap nothing can recover
;; from rather than a bound.
(check 'unmounting-releases-the-bound
       (list (car (world-unmount! mount-root "two"))
             (car (world-mount! world-repo latest-world mount-root "after")))
       '(unmounted mounted))

(check 'an-unmount-cannot-name-a-path-outside-the-root
       (car (world-unmount! mount-root "../elsewhere"))
       'unmount-refused)

;; --- a cell runs in its own world ----------------------------------------
;;
;; The failure this is aimed at, named in research/WORLD-AUTHORITY.md before
;; the code existed: a path check that still closes over the session's
;; workspace passes every test in a single-world session and confines nothing
;; in a forked one. So the question is not whether a mount can be made -- that
;; is checked above -- but whether the ONE function that decides where an
;; effect's paths resolve reads the cell.

(define (state-with-cell-tool label world tool tool-args)
  (let* ([work-id (string-append "work:" label)]
         [effect-id (string-append "effect:" label)]
         [proposal
          (make-entity
           'proposal (string-append "proposal:" label) 0 'authorized
           `((scope "scope:root")
             (work ,(string-append "work:" label))
             (provider ,(string-append "prov:" label))
             (tool ,tool)
             (schema (tool-schemas 1 ()))
             (raw-artifact #f)
             (args ,tool-args)
             (execution-binding #f)
             (approval #f)
             (authorization ,(string-append "authorization:" label))
             (effect ,(string-append "effect:" label))
             (rejection #f)
             (outcome #f)))]
         [continuation
          (make-entity
           'workflow-cont (string-append "cont:" label) 0 'pending
           `((attempt ,work-id)
             (on-success (close-request
                          ,(string-append "request:" label) completed))
             (on-failure (close-request
                          ,(string-append "request:" label) failed))
             (on-cancel (close-request
                         ,(string-append "request:" label) cancelled))
             (consumed-branch #f)
             (consumed-by #f)))]
         [work
          (make-entity
           'work-attempt work-id 0 'running
           `((request ,(string-append "request:" label))
             (scope "scope:root")
             (continuation ,(string-append "cont:" label))
             (cell-kind coding)
             (route "route:coding")
             (context-policy context-compiler-v1)
             (allocation 1000)
             (lineage "lineage:main")
             (world ,world)
             (environment "environment:root")
             (waiting-await #f)
             (pending-tools ())
             (artifacts ())
             (terminal-reason #f)))]
         [effect
          (make-entity
           'effect-attempt effect-id 0 'started
           `((scope "scope:root")
             (work ,work-id)
             (proposal ,(string-append "proposal:" label))
             (authorization ,(string-append "authorization:" label))
             (await ,(string-append "await:" label))
             (execution-digest ,(string-append "digest:" label))
             (adapter (provider-adapter "adapter:x" "adapter:x:v1"
                                        "deployment:local"
                                        "configuration:test"))
             (containment path-checked)
             (footprint (footprint (reads ()) (writes ()) (hosts ())
                                   (repositories ())))
             (preconditions (preconditions))
             (start-obligation ,(string-append "obligation:" label))
             (outcome #f)
             (receipt #f)
             (reconciliation #f)))])
    (set! fixture-counter (+ fixture-counter 1))
    (values
     (apply-batch
      initialized
      (materialize-transition
       initialized
       (string-append "fixture:world:" label)
       (make-transition
        `(fixture ,label)
        `((entity-created ,continuation)
          (entity-created ,work)
          (entity-created ,proposal)
          (entity-created ,effect))
        '())))
     effect-id)))

(define (state-with-cell-world label world)
  (state-with-cell-tool
   label world 'read-file '((max-bytes 1024) (path "a.txt"))))

;; A cell with no world of its own resolves where it always did.
(let-values ([(state effect-id) (state-with-cell-world "plain" #f)])
  (check 'a-cell-without-a-world-uses-the-sessions-workspace
         (effect-workspace state (state-entity state 'effect-attempt effect-id))
         workspace))

;; The world a cell names has to be one THIS repository produced -- an oid is
;; only an object where the objects are, and `latest-world` above belongs to
;; `world-repo`. That is the same rule as the authority one arrived at from
;; the other direction: a legal world is one this session's log records making.
(check 'a-world-from-another-repository-does-not-mount
       (car (world-mount! workspace latest-world mount-root "foreign"))
       'mount-refused)

(define session-marker
  (resolve-workspace-target workspace "world-marker.txt"))
(atomic-write-file session-marker (string->utf8 "session world\n"))
(define session-world (world-position store workspace))

;; A cell that names one does not resolve to the session's workspace.
(let-values ([(state effect-id) (state-with-cell-world "forked" session-world)])
  (define resolved
    (effect-workspace state (state-entity state 'effect-attempt effect-id)))
  (check 'a-cell-with-a-world-does-not-resolve-to-the-session
         (string=? resolved workspace)
         #f)
  ;; ...and what it resolves to is a mount OF THAT WORLD, not merely some
  ;; other directory. The marker file is what only this position carries.
  (check 'and-resolves-into-a-mount-of-that-world
         (process-result-exit-code
          (run-argv "sh" '("-c" "grep -qx 'session world' world-marker.txt")
                    resolved 5000 4096))
         0)
  ;; Every effect of one cell lands in the same tree, or a cell's own writes
  ;; would be invisible to its next read.
  (check 'and-the-same-cell-resolves-there-again
         (effect-workspace state (state-entity state 'effect-attempt effect-id))
         resolved)
  ;; Two cells in one world are two mounts. Sharing one would make a fork a
  ;; copy of the caller's future rather than a second one.
  (let-values ([(other other-effect)
                (state-with-cell-world "sibling" session-world)])
    (check 'and-another-cell-in-the-same-world-gets-its-own-mount
           (string=?
            (effect-workspace other
                              (state-entity other 'effect-attempt other-effect))
            resolved)
           #f)))

;; A mutating effect in a world records the world it left. This is the
;; receipt `cell-final-receipt-world' reads and promotion lands; before the
;; mount carried a gitdir it said `(world-unavailable not-a-git-workspace)'
;; for every forked cell. research/MOUNT-CAPTURE.md.
(let-values ([(state effect-id)
              (state-with-cell-tool
               "world-write" session-world 'run-process
               '((program "sh")
                 (argv ("-c" "printf 'from the world\n' > world-written.txt"))
                 (cwd ".")
                 (network #f)
                 (timeout-ms 5000)
                 (output-max 4096)))])
  (let* ([outcome (effect-execution-outcome (execution state effect-id))]
         [world (list-ref (caddr outcome) 7)])
    (check 'a-mutating-effect-in-a-world-records-a-position
           (car world)
           'world)
    ;; ...the position it LEFT, not the base it forked from. Both halves are
    ;; required: an absence also differs from the base, so `equal?' alone
    ;; passes on a mount that recorded nothing.
    (check 'and-it-is-not-the-base-it-forked-from
           (and (eq? (car world) 'world)
                (not (equal? (cadr world) (cadr session-world))))
           #t)
    ;; ...and the position names the write, not merely some tree.
    (check 'and-the-position-names-the-write
           (let ([oid (and (eq? (car world) 'world)
                           (string? (cadr world))
                           (cadr world))])
             (and oid
                  (zero?
                   (process-result-exit-code
                    (run-argv
                     "sh"
                     (list "-c"
                           (string-append
                            "git cat-file -p " oid
                            ":world-written.txt | grep -qx 'from the world'"))
                     workspace 5000 4096)))))
           #t)
    ;; The gitdir is machinery, not part of the world. `git add -A' never
    ;; stages its own gitdir; this pins that a capture cannot start.
    (check 'and-the-gitdir-is-not-in-the-world
           (let ([oid (and (eq? (car world) 'world)
                           (string? (cadr world))
                           (cadr world))])
             (and oid
                  (zero?
                   (process-result-exit-code
                    (run-argv
                     "sh"
                     (list "-c"
                           (string-append
                            "! git cat-file -e " oid ":.git"))
                     workspace 5000 4096)))))
           #t)))

;; `git-status' observes `git-state-digest' before and after; in a mount that
;; used to raise "workspace does not have an observable Git state", and the
;; executor turned a world cell's read into a failed observation.
(let-values ([(state effect-id)
              (state-with-cell-tool
               "world-status" session-world 'git-status
               '((max-bytes 4096)))])
  (check 'git-status-observes-in-a-world
         (cadr (effect-execution-outcome (execution state effect-id)))
         'succeeded))

;; `apply-patch' is the other git-backed effect, and its precondition is the
;; digest of the world it runs in. Resolve the mount first -- the same cell
;; resolves there again -- so the digest and the patch are the mount's own.
(let-values ([(mounting-state mounting-effect)
              (state-with-cell-tool
               "world-patch" session-world 'apply-patch
               '((patch #f) (base-tree #f) (max-bytes 4096)))])
  (define world-patch-path
    (effect-workspace
     mounting-state
     (state-entity mounting-state 'effect-attempt mounting-effect)))
  (define world-patch
    (publish-artifact!
     store
     "text/x-diff"
     (string->utf8
      (string-append
       "diff --git a/world-marker.txt b/world-marker.txt\n"
       "--- a/world-marker.txt\n"
       "+++ b/world-marker.txt\n"
       "@@ -1 +1 @@\n"
       "-session world\n"
       "+world patched\n"))))
  ;; A git-less mount cannot be digested; keeping the raise out of the
  ;; fixture lets the effect's failure be the thing the check reports.
  (define world-patch-base
    (guard [condition (else 'unobservable)]
      (git-state-digest world-patch-path)))
  (let-values ([(state effect-id)
                (state-with-cell-tool
                 "world-patch" session-world 'apply-patch
                 `((patch ,world-patch)
                   (base-tree ,world-patch-base)
                   (max-bytes 4096)))])
    (check 'patch-observes-in-a-world
           (cadr (effect-execution-outcome (execution state effect-id)))
           'succeeded)
    (check 'and-patch-lands-in-the-mount
           (utf8->string
            (read-bounded-file
             (string-append world-patch-path "/world-marker.txt") 100))
           "world patched\n")))

;; A mount can sit inside SOMEBODY ELSE'S repository. `cell-mount-root' is
;; `(session-workspace)-nom-worlds', a sibling of the workspace, so a
;; workspace that is itself inside a repository produces mounts inside that
;; outer repository. Git discovers repositories upward, and before the mount
;; carried its own gitdir, `world-position' on the mount recorded the OUTER
;; repository: its tree (with the mount as a path inside it) and its refs.
;; research/MOUNT-CAPTURE.md section 2, and this is its break-test.
(define outer-root (string-append workspace "-outer"))
(mkdir outer-root)
(define (in-outer argv)
  (process-result-exit-code
   (run-argv "sh" (list "-c" argv) outer-root 20000 65536)))
(check 'outer-repository-created
       (in-outer
        (string-append
         "git init -q -b main . && git config user.email t@nom.local && "
         "git config user.name nom && printf 'outer\\n' > outer.txt && "
         "git add outer.txt && git commit -q -m outer"))
       0)
(define nested-workspace (string-append outer-root "/project"))
(mkdir nested-workspace)
(define (in-nested argv)
  (process-result-exit-code
   (run-argv "sh" (list "-c" argv) nested-workspace 20000 65536)))
(check 'nested-workspace-created
       (in-nested
        (string-append
         "git init -q -b main . && git config user.email t@nom.local && "
         "git config user.name nom && printf 'inner\\n' > inner.txt && "
         "git add inner.txt && git commit -q -m inner"))
       0)
(define nested-world (world-position store nested-workspace))
(define nested-mount-root (string-append nested-workspace "-nom-worlds"))
(mkdir nested-mount-root)
(check 'a-mount-inside-an-outer-repository-is-made
       (car (world-mount!
             nested-workspace nested-world nested-mount-root "nested"))
       'mounted)
(define nested-mount-path (string-append nested-mount-root "/nested"))
(atomic-write-file (string-append nested-mount-path "/written.txt")
                   (string->utf8 "in the world\n"))
(define nested-after (world-position store nested-mount-path))
(check 'a-nested-mount-records-the-inner-repositorys-world
       (list
        (car nested-after)
        (process-result-exit-code
         (run-argv "git" (list "cat-file" "-e" (cadr nested-after))
                   nested-workspace 5000 4096))
        (process-result-exit-code
         (run-argv "git" (list "cat-file" "-e" (cadr nested-after))
                   outer-root 5000 4096)))
       (list 'world 0 1))
;; The tree is the inner repository's: the write and the inner file are in
;; it, and the outer file and the mount path are not.
(check 'and-the-tree-is-the-inner-repositorys-not-the-outers
       (utf8->string
        (process-result-stdout
         (run-argv "git"
                   (list "ls-tree" "-r" "--name-only" (cadr nested-after))
                   nested-workspace 5000 4096)))
       "inner.txt\nwritten.txt\n")
;; ...and the ref lands in the inner repository, not the outer one.
(check 'and-the-ref-lands-in-the-inner-repository
       (list
        (process-result-exit-code
         (run-argv "git"
                   (list "rev-parse" "--verify" "--quiet"
                         (string-append
                          "refs/nom/worlds/" (cadr nested-after)))
                   nested-workspace 5000 4096))
        (process-result-exit-code
         (run-argv "git"
                   (list "rev-parse" "--verify" "--quiet"
                         (string-append
                          "refs/nom/worlds/" (cadr nested-after)))
                   outer-root 5000 4096)))
       '(0 1))
;; Nothing was registered as a worktree of either repository.
(check 'and-nothing-was-registered-as-a-worktree
       (list
        (process-result-exit-code
         (run-argv "sh" '("-c" "test ! -e .git/worktrees")
                   nested-workspace 5000 4096))
        (process-result-exit-code
         (run-argv "sh" '("-c" "test ! -e .git/worktrees")
                   outer-root 5000 4096)))
       '(0 0))

;; --- promoting a world, at the tool layer --------------------------------
;;
;; `world-promotion-merge!' is a base-checked apply, not a merge: a world is
;; a tree with no ancestry, so there is no merge-base to consult, and the
;; rule is that the session's world must still equal the base the cell
;; forked from -- then `diff BASE CELL' applies clean by construction.
;; research/PROMOTE-AUTHORITY.md section 1.
(define promotion-repo (string-append workspace "-promotion"))
(mkdir promotion-repo)
(define (in-promotion argv)
  (process-result-exit-code
   (run-argv "sh" (list "-c" argv) promotion-repo 20000 65536)))
(check 'promotion-repo-created
       (in-promotion
        (string-append
         "git init -q -b main . && git config user.email t@nom.local && "
         "git config user.name nom && printf 'one\\n' > a.txt && "
         "git add a.txt && git commit -q -m seed"))
       0)
(define promotion-base (world-position store promotion-repo))
(in-promotion "printf 'two\\n' > a.txt && printf 'new\\n' > b.txt")
(define promotion-cell (world-position store promotion-repo))

;; The session moved since the cell forked. This is the honest refusal: a
;; fact, not a pile of rejected hunks.
(check 'promotion-refuses-a-session-that-moved
       (world-promotion-merge!
        promotion-repo (cadr promotion-base) (cadr promotion-cell))
       `(promotion-refused session-moved
                           (base ,(cadr promotion-base))
                           (current ,(cadr promotion-cell))))

;; Now the session is back at the base -- the world it would still be
;; sitting in when the principal asks for the merge.
(check 'promotion-session-returned-to-base
       (begin
         (in-promotion "git checkout -q -- a.txt && rm -f b.txt")
         (world-position store promotion-repo))
       promotion-base)

(check 'promotion-lands-when-the-session-has-not-moved
       (world-promotion-merge!
        promotion-repo (cadr promotion-base) (cadr promotion-cell))
       `(promoted ,(cadr promotion-cell)))
(check 'and-the-session-workspace-now-holds-the-cells-world
       (list
        (utf8->string
         (read-bounded-file (string-append promotion-repo "/a.txt") 100))
        (utf8->string
         (read-bounded-file (string-append promotion-repo "/b.txt") 100)))
       '("two\n" "new\n"))

;; Nothing to do is not a failure: the branch's outcome is the world the
;; session already has, and the observation says so.
(check 'promotion-notices-there-is-nothing-to-do
       (world-promotion-merge!
        promotion-repo (cadr promotion-cell) (cadr promotion-cell))
       `(promoted ,(cadr promotion-cell)))

;; A workspace that is not a repository has no world to check against.
(check 'promotion-refuses-an-unobservable-session-world
       (world-promotion-merge!
        not-a-repo (cadr promotion-base) (cadr promotion-cell))
       '(promotion-refused session-world-unobservable))

(check 'promotion-refuses-a-base-that-is-not-a-position
       (world-promotion-merge!
        promotion-repo "not-an-oid" (cadr promotion-cell))
       '(promotion-refused invalid-base "not-an-oid"))
(check 'promotion-refuses-a-cell-tree-that-is-not-a-position
       (world-promotion-merge!
        promotion-repo (cadr promotion-base) "not-an-oid")
       '(promotion-refused invalid-cell-tree "not-an-oid"))

;; A terminal cell will never run another effect, so its mount is a working
;; tree held against the bound by nothing. Releasing it leaves the WORLD
;; alone -- that is what the position being the durable thing buys: the same
;; tree mounts again tomorrow from the same oid.
(let-values ([(state effect-id) (state-with-cell-world "spent" session-world)])
  (define spent-path
    (effect-workspace state (state-entity state 'effect-attempt effect-id)))
  (define running-cell (state-entity state 'work-attempt "work:spent"))
  ;; A cell still running keeps its mount, or a cell would lose its own
  ;; workspace between two of its own effects.
  (check 'a-running-cells-mount-is-not-released
         (list (release-cell-mount! state running-cell)
               (file-exists? spent-path))
         '(#f #t))
  (let ([terminal (entity-change-state running-cell 'completed)])
    (check 'a-terminal-cells-mount-is-released
           (list (and (release-cell-mount! state terminal) #t)
                 (file-exists? spent-path))
           '(#t #f))
    ;; ...and the world it came from is untouched, so it mounts again. Its
    ;; own root, because `mount-root` above is deliberately full.
    (let ([second-root (string-append workspace "-remounts")])
      (mkdir second-root)
      (check 'and-the-world-survives-its-mount
             (car (world-mount! workspace session-world second-root "again"))
             'mounted))))

;; A cell that has nowhere to run has FAILED, and a failure is a thing
;; `execute-effect!` returns. It used to raise: `effect-workspace` was called
;; before the guard, so an unmountable world escaped the executor entirely,
;; and an effect whose executor raises is never observed -- the drive loop
;; then blocks on `unobserved-effects` with no receipt and no reason. That is
;; the same silent shape the world-datum mismatch had, and it is worth one
;; check that it cannot come back.
(let-values ([(state effect-id)
              (state-with-cell-world
               "unmountable" `(world ,(make-string 40 #\c)))])
  (check 'a-cell-whose-world-cannot-be-mounted-fails-rather-than-raising
         (car (effect-execution-outcome (execution state effect-id)))
         'observed))

(define script-path
  (resolve-workspace-target workspace "script.sh"))
(atomic-write-file script-path (string->utf8 "#!/bin/sh\nexit 0\n") #o755)
(define replacement
  (publish-artifact!
   store "text/plain" (string->utf8 "#!/bin/sh\nprintf replaced\n")))
(define script-before (file-condition script-path))
(define write-args
  `((path "script.sh")
    (content ,replacement)
    (expected ,script-before)
    (max-bytes 1024)))
(let-values
    ([(prepared-state prepared-id)
      (tool-state
       'write-precondition
       'write-file
       write-args
       `(preconditions (before "script.sh" ,script-before))
       'prepared)])
  (check 'write-precondition-evidence
         (tool-precondition-evidence
          prepared-state prepared-id)
         `(checked
           (preconditions
            (before "script.sh" ,script-before)))))
(let-values
    ([(state effect-id)
      (tool-state
       'write
       'write-file
       write-args
       `(preconditions (before "script.sh" ,script-before))
       'started)])
  (let ([outcome
         (effect-execution-outcome
          (execution state effect-id))])
    (check 'write-observed (cadr outcome) 'succeeded)
    ;; What a write did to permissions must be on the record, not invisible:
    ;; the receipt names the mode the write installed.
    (check 'write-receipt-names-the-mode
           (assq 'mode (list-ref (caddr outcome) 5))
           '(mode #o755))
    ;; The receipt names the world this write left behind -- a real position,
    ;; because `git-init` above made this workspace a repository.
    (check 'a-write-receipt-names-the-world-it-left
           (let ([world (list-ref (caddr outcome) 7)])
             (list (car world) (string-length (cadr world))))
           '(world 40))
    ;; ...and it is THIS write's world, not one observed before it: the file
    ;; the write installed is in the tree the receipt names.
    (check 'and-it-is-the-world-after-the-write
           (process-result-exit-code
            (run-argv
             "sh"
             (list "-c"
                   (string-append
                    "git cat-file -p "
                    (cadr (list-ref (caddr outcome) 7))
                    ":script.sh | grep -q 'printf replaced'"))
             workspace 5000 4096))
           0)
    (check 'write-mode-preserved
           (process-result-exit-code
            (run-argv "test" '("-x" "script.sh")
                      workspace 5000 1024))
           0)))

(let-values
    ([(state effect-id)
      (tool-state
       'write-stale
       'write-file
       `((path "script.sh")
         (content ,replacement)
         (expected (absent))
         (max-bytes 1024))
       '(preconditions (before "script.sh" (absent)))
       'started)])
  (check 'stale-write-rejected
         (cadr
          (effect-execution-outcome
           (execution state effect-id)))
         'failed))

(define patch-path
  (resolve-workspace-target workspace "patch.txt"))
(atomic-write-file patch-path (string->utf8 "old\n"))
(define patch
  (publish-artifact!
   store
   "text/x-diff"
   (string->utf8
    (string-append
     "diff --git a/patch.txt b/patch.txt\n"
     "--- a/patch.txt\n"
     "+++ b/patch.txt\n"
     "@@ -1 +1 @@\n"
     "-old\n"
     "+new\n"))))
(define base-git-state (git-state-digest workspace))
(let-values
    ([(prepared-state prepared-id)
      (tool-state
       'patch-precondition
       'apply-patch
       `((patch ,patch)
         (base-tree ,base-git-state)
         (max-bytes 4096))
       `(preconditions (git-tree ,base-git-state))
       'prepared)])
  (check 'patch-precondition-evidence
         (car
          (tool-precondition-evidence
           prepared-state prepared-id))
         'checked))
(let-values
    ([(state effect-id)
      (tool-state
       'patch
       'apply-patch
       `((patch ,patch)
         (base-tree ,base-git-state)
         (max-bytes 4096))
       `(preconditions (git-tree ,base-git-state))
       'started)])
  (check 'patch-observed
         (cadr
          (effect-execution-outcome
           (execution state effect-id)))
         'succeeded)
  (check 'patch-applied
         (utf8->string
          (read-bounded-file patch-path 100))
         "new\n"))

(let-values
    ([(state effect-id)
      (tool-state
       'process
       'run-process
       '((program "printf")
         (argv ("%s" "safe argv"))
         (cwd ".")
         (timeout-ms 5000)
         (output-max 4096)
         (network #f))
       '(preconditions)
       'started)])
  (check 'process-observed
         (cadr
          (effect-execution-outcome
           (execution state effect-id)))
         'succeeded))

(let-values
    ([(state effect-id)
      (tool-state
       'status
       'git-status
       '((max-bytes 4096))
       '(preconditions)
       'started)])
  (check 'git-status-observed
         (cadr
          (effect-execution-outcome
           (execution state effect-id)))
         'succeeded))

(let-values
    ([(state effect-id)
      (tool-state
       'cancelled
       'run-process
       '((program "sh")
         (argv ("-c" "touch SHOULD_NOT_EXIST"))
         (cwd ".")
         (timeout-ms 5000)
         (output-max 4096)
         (network #f))
       '(preconditions)
       'started)])
  (check 'cancel-before-action
         (list-head
          (effect-execution-outcome
           (execution state effect-id (lambda () #t)))
          2)
         '(observed failed))
  (check 'cancel-prevented-action
         (file-exists?
          (string-append workspace "/SHOULD_NOT_EXIST"))
         #f))

(let-values
    ([(state effect-id)
      (tool-state
       'write-indeterminate
       'write-file
       `((path "missing/target.txt")
         (content ,replacement)
         (expected (absent))
         (max-bytes 1024))
       '(preconditions
         (before "missing/target.txt" (absent)))
       'started)])
  (check 'mutation-exception-is-indeterminate
         (car
          (effect-execution-outcome
           (execution state effect-id)))
         'indeterminate))

(define reconcile-path
  (resolve-workspace-target workspace "reconcile.txt"))
(define reconcile-content
  (publish-artifact!
   store "text/plain" (string->utf8 "desired\n")))
(atomic-write-file reconcile-path (string->utf8 "desired\n"))
(let-values
    ([(state effect-id)
      (tool-state
       'reconcile
       'write-file
       `((path "reconcile.txt")
         (content ,reconcile-content)
         (expected (absent))
         (max-bytes 1024))
       '(preconditions
         (before "reconcile.txt" (absent)))
       'in-doubt)])
  (let ([candidate
         (reconcile-effect-candidate!
          store state effect-id)])
    (check 'write-reconciliation-class
           (reconciliation-candidate-classification candidate)
           'succeeded)))

(store-verify! store)
(close-store! store)

(printf "PASS tools: ~d checks\n" checks)
