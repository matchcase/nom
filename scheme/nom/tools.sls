(library (nom tools)
  (export tool-precondition-evidence
          execute-effect!
          make-effect-execution
          effect-execution?
          effect-execution-identity
          effect-execution-outcome
          reconcile-effect-candidate!
          reconciliation-candidate?
          reconciliation-candidate-classification
          reconciliation-candidate-receipt
          git-state-digest
          world-position
          world-mount!
          world-unmount!
          world-mount-limit
          world-promotion-merge!
          session-workspace
          effect-workspace
          cell-mount-root
          release-cell-mount!)
  (import (chezscheme)
          (nom artifact)
          (nom base)
          (nom domain)
          (nom platform)
          (nom policy)
          (nom store))

  (define-record-type effect-execution
    (fields identity outcome))

  (define-record-type reconciliation-candidate
    (fields classification receipt))

  (define current-effect-cancellation?
    (make-parameter (lambda () #f)))

  (define (effect-cancelled?)
    (guard
        [condition (else #t)]
      ((current-effect-cancellation?))))

  (define (arg args name)
    (let ([entry (assq name args)])
      (ensure 'nom/tools entry "missing normalized tool argument" name)
      (cadr entry)))

  (define (session-workspace state)
    (let ([session
           (state-entity state 'session (state-session-id state))])
      (ensure 'nom/tools session "session is not initialized")
      (canonical-directory (entity-field session 'workspace))))

  ;; Where an effect's paths are resolved and confined. ONE function, because
  ;; the note that called for this said the failure mode plainly: a path check
  ;; that still closes over the session's workspace passes every test in a
  ;; single-world session and confines nothing in a forked one. Everything
  ;; that needed a workspace read `(session-workspace state)` directly, so the
  ;; seam had to become nameable before it could be moved.
  ;;
  ;; A cell whose world is #f -- every cell today -- gets the session's
  ;; workspace, unchanged. A cell that names a world gets a mount of it, made
  ;; on first use and named for the cell, so the cell's effects all land in
  ;; the same tree and two cells never share one.
  ;; research/WORLD-AUTHORITY.md §4.
  (define (cell-mount-root state)
    (string-append (session-workspace state) "-nom-worlds"))

  (define (effect-workspace state effect)
    (let* ([work (state-entity state 'work-attempt
                               (entity-field effect 'work))]
           [world (and work (entity-field work 'world))])
      (if (not world)
          (session-workspace state)
          (let* ([session (session-workspace state)]
                 [root (cell-mount-root state)]
                 [name (mount-name-for (entity-id work))]
                 [path (string-append root "/" name)])
            (unless (file-exists? root) (mkdir root))
            (if (file-exists? path)
                path
                (let ([mounted (world-mount! session world root name)])
                  (ensure 'effect-workspace
                          (eq? (car mounted) 'mounted)
                          "cell's world could not be mounted"
                          (entity-id work)
                          mounted)
                  (cadr mounted)))))))

  ;; A terminal cell will never run another effect, so its mount is nothing but
  ;; a slot held against the bound. Returns the name released, or #f when there
  ;; was nothing to release -- which is what lets a caller use it as a drive
  ;; step that makes progress exactly when it does something.
  ;;
  ;; The world it was mounted from is untouched. That is the whole point of the
  ;; position being the durable thing: reclaiming a mount costs nothing, and
  ;; the same tree can be mounted again tomorrow from the same oid.
  (define (release-cell-mount! state work)
    (and (entity-field work 'world)
         (memq (entity-state work) '(completed failed cancelled))
         (let* ([root (cell-mount-root state)]
                [name (mount-name-for (entity-id work))])
           (and (file-exists? (string-append root "/" name))
                (eq? (car (world-unmount! root name)) 'unmounted)
                name))))

  ;; A work id is `work:<hex>` or anything else a principal chose, and
  ;; `mount-name?` accepts one directory component of a narrow alphabet. The
  ;; digest keeps the mapping total and injective without letting an id decide
  ;; where a checkout lands.
  (define (mount-name-for work-id)
    (string-append
     "cell-"
     (substring (domain-hash 'nom.mount-name.v1 work-id '()) 0 32)))

  (define (effect-and-proposal state effect-id expected-state)
    (let* ([effect (state-entity state 'effect-attempt effect-id)]
           [proposal
            (and effect
                 (state-entity
                  state 'proposal (entity-field effect 'proposal)))])
      (ensure 'nom/tools effect "unknown effect" effect-id)
      (ensure 'nom/tools
              (eq? (entity-state effect) expected-state)
              "effect is in the wrong state"
              effect-id
              (entity-state effect)
              expected-state)
      (ensure 'nom/tools proposal "effect proposal is unavailable" effect-id)
      (values effect proposal)))

  (define (process-success? result)
    (and (eq? (process-result-status result) 'exited)
         (= (process-result-exit-code result) 0)))

  (define (process-summary result)
    `(process
      (status ,(process-result-status result))
      (exit-code ,(process-result-exit-code result))
      (signal ,(process-result-signal result))
      (truncated ,(process-result-truncated? result))
      (duration-ms ,(process-result-duration-ms result))))

  (define (stable-process-observation result)
    `(process
      (status ,(process-result-status result))
      (exit-code ,(process-result-exit-code result))
      (signal ,(process-result-signal result))
      (truncated ,(process-result-truncated? result))))

  (define (run-git workspace argv maximum . maybe-input)
    (apply run-git/environment workspace '() argv maximum maybe-input))

  ;; ENVIRONMENT is extra `NAME=VALUE` assignments, prepended to the hardened
  ;; ones. `GIT_INDEX_FILE` is the only caller so far and the reason this
  ;; exists: a world is staged against a private index, never the user's.
  (define (run-git/environment workspace environment argv maximum
                               . maybe-input)
    (let ([hardened-argv
           (append
            environment
            '("GIT_OPTIONAL_LOCKS=0"
              "GIT_CONFIG_NOSYSTEM=1"
              "GIT_CONFIG_GLOBAL=/dev/null"
              "GIT_EXTERNAL_DIFF="
              "GIT_TERMINAL_PROMPT=0"
              "GIT_PAGER=cat"
              "git"
              "-c" "core.fsmonitor=false"
              "-c" "core.untrackedCache=false"
              "-c" "core.attributesFile=/dev/null"
              "-c" "diff.external=")
            argv)])
      (with-workspace-directory
       workspace
       "."
       (lambda (cwd)
         (apply
          run-argv/cancellable
          "env"
          hardened-argv
          cwd
          30000
          maximum
          (current-effect-cancellation?)
          maybe-input)))))

  (define (byte-range bytes start end)
    (let ([result (make-bytevector (- end start))])
      (bytevector-copy! bytes start result 0 (- end start))
      result))

  ;; A filename is bytes, and nothing requires those bytes to be valid UTF-8.
  ;; `utf8->string` does not refuse an invalid sequence -- it substitutes
  ;; U+FFFD -- so two distinct paths can decode to one string. That is not
  ;; cosmetic here, because the decoded name is handed straight back to
  ;; `git hash-object --stdin-paths`: a workspace holding both `bad\xff` and a
  ;; genuine `bad�` hashes the second file twice and never observes the
  ;; first, so that file's content can change without changing the git-state
  ;; digest that apply-patch consumes as an exact statement of the tree.
  ;; Measured, not argued: the digest was byte-identical across a rewrite of
  ;; the hidden file. Require the decode to reproduce the original bytes and
  ;; refuse the observation otherwise, which is the treatment newline-bearing
  ;; paths already get in untracked-content-state. A workspace whose names do
  ;; not survive the round trip loses git-status rather than getting a digest
  ;; that does not mean what it says -- and it lost git-status already whenever
  ;; no such twin existed, because hash-object cannot open the substituted name.
  (define (decode-git-path raw)
    (let ([text (utf8->string raw)])
      (ensure 'git-state
              (bytevector=? (string->utf8 text) raw)
              "Git returned a path that is not valid UTF-8"
              (bytevector->hex raw))
      (ensure 'git-state
              (workspace-path? text)
              "Git returned an invalid workspace path"
              text)
      text))

  (define (nul-separated-paths bytes)
    (let ([limit (bytevector-length bytes)])
      (let loop ([start 0] [index 0] [result '()])
        (cond
         [(= index limit)
          (if (= start index)
              (reverse result)
              (error 'git-state
                     "NUL-separated Git path list is truncated"))]
         [(zero? (bytevector-u8-ref bytes index))
          (loop (+ index 1)
                (+ index 1)
                (cons (decode-git-path (byte-range bytes start index)) result))]
         [else (loop start (+ index 1) result)]))))

  (define (newline-separated-lines bytes)
    (let ([text (utf8->string bytes)])
      (let loop ([start 0] [index 0] [result '()])
        (cond
         [(= index (string-length text))
          (reverse
           (if (= start index)
               result
               (cons (substring text start index) result)))]
         [(char=? (string-ref text index) #\newline)
          (loop
           (+ index 1)
           (+ index 1)
           (cons (substring text start index) result))]
         [else (loop start (+ index 1) result)]))))

  (define (required-git-observation workspace argv maximum . maybe-input)
    (let ([result
           (apply
            run-git workspace argv maximum maybe-input)])
      (ensure 'git-state
              (and
               (process-success? result)
               (not (process-result-truncated? result)))
              "Git precondition observation failed or exceeded its bound"
              argv
              (process-summary result))
      result))

  (define (untracked-content-state workspace maximum)
    (let* ([listing
            (required-git-observation
             workspace
             '("ls-files" "-z" "--others" "--exclude-standard")
             maximum)]
           [paths
            (nul-separated-paths
             (process-result-stdout listing))])
      (ensure 'git-state
              (<= (length paths) 10000)
              "untracked file count exceeds Git-state bound"
              (length paths))
      (for-each
       (lambda (path)
         (ensure 'git-state
                 (not
                  (exists
                   (lambda (character)
                     (or
                      (char=? character #\return)
                      (char=? character #\newline)))
                   (string->list path)))
                 "newline-bearing Git paths cannot enter the hash batch"
                 path))
       paths)
      (if (null? paths)
          '()
          (let* ([input
                  (string->utf8
                   (apply
                    string-append
                    (map
                     (lambda (path)
                       (string-append path "\n"))
                     paths)))]
                 [hashes
                  (required-git-observation
                   workspace
                   '("hash-object" "--no-filters" "--stdin-paths")
                   (* 65 (length paths))
                   input)]
                 [lines
                  (filter
                   (lambda (line)
                     (positive? (string-length line)))
                   (newline-separated-lines
                    (process-result-stdout hashes)))])
            (ensure 'git-state
                    (= (length lines) (length paths))
                    "Git hash batch returned the wrong result count"
                    (length paths)
                    (length lines))
            (map
             (lambda (path hash)
               (ensure 'git-state
                       (and
                        (memv (string-length hash) '(40 64))
                        (for-all
                         (lambda (character)
                           (or
                            (char<=? #\0 character #\9)
                            (char<=? #\a character #\f)))
                         (string->list hash)))
                       "Git returned an invalid object hash"
                       hash)
               `(,path ,hash))
             paths
             lines)))))

  (define (git-state workspace maximum)
    (let* ([head
            (run-git
             workspace
             '("rev-parse" "--verify" "HEAD^{tree}")
             maximum)]
           [status
            (run-git
             workspace
             '("status" "--porcelain=v1" "-z" "--untracked-files=all")
             maximum)]
           [index-diff
            (required-git-observation
             workspace
             '("diff" "--cached" "--binary" "--full-index"
               "--no-ext-diff" "--no-textconv" "--")
             maximum)]
           [worktree-diff
            (required-git-observation
             workspace
             '("diff" "--binary" "--full-index"
               "--no-ext-diff" "--no-textconv" "--")
             maximum)])
      (ensure 'git-state
              (and
               (not (process-result-truncated? head))
               (not (process-result-truncated? status)))
              "Git precondition observation exceeded its bound")
      (ensure 'git-state
              (process-success? status)
              "workspace does not have an observable Git state"
              (process-summary status))
      `(git-state
        2
        ,(stable-process-observation head)
        ,(sha256-hex (process-result-stdout head))
        ,(sha256-hex (process-result-stderr head))
        ,(stable-process-observation status)
        ,(sha256-hex (process-result-stdout status))
        ,(sha256-hex (process-result-stderr status))
        (index-diff
         ,(sha256-hex (process-result-stdout index-diff))
         ,(sha256-hex (process-result-stderr index-diff)))
        (worktree-diff
         ,(sha256-hex (process-result-stdout worktree-diff))
         ,(sha256-hex (process-result-stderr worktree-diff)))
        (untracked
         ,(untracked-content-state workspace maximum)))))

  ;; A world POSITION, as distinct from the fingerprint above.
  ;;
  ;; `git-state' hashes every part it observes -- the tree oid included -- so
  ;; it can prove the world has not moved and cannot rebuild it or even name
  ;; the tree it saw. That is right for a precondition and useless for a
  ;; second future: you cannot mount a digest. See
  ;; research/WORLD-AUTHORITY.md.
  ;;
  ;; A world is ONE tree oid. `git add -A` against a private index stages
  ;; tracked modifications and untracked files alike, writing every blob into
  ;; the object database, and `write-tree` names the result. Mounting it is
  ;; `read-tree` plus `checkout-index --prefix`.
  ;;
  ;; The first version of this recorded the oid of `HEAD^{tree}` beside the
  ;; two diffs, which is what `git-state` observes. It cannot rebuild a world:
  ;; `git diff` does not report untracked files, and `hash-object` without
  ;; `-w` names their content without storing it. Nearly every file an agent
  ;; creates is untracked until something adds it, so those positions could
  ;; restore modifications to files that already existed and nothing else --
  ;; a position that was not one, under a field claiming it was.
  ;;
  ;; What it costs, stated because it is a side effect on somebody's
  ;; repository: the blobs and trees land in their object database, and a ref
  ;; under `refs/nom/worlds/` keeps `git gc` from reaping them. Objects and a
  ;; private ref namespace, never a commit and never a branch -- the
  ;; distinction being that nothing here appears in their history.
  ;;
  ;; The index/worktree split does not survive. `add -A` collapses staged and
  ;; unstaged into one tree, so a world remembers what the files say and not
  ;; what was staged. `git-state-digest` still separates them for
  ;; preconditions, which is where the distinction is load-bearing.
  (define world-index-bytes 65536)

  ;; A private index, inside the git directory so `add -A` cannot see it, and
  ;; named for the process so two noms on one workspace cannot collide.
  (define (world-index-path workspace)
    (let ([git-dir
           (run-git workspace '("rev-parse" "--absolute-git-dir")
                    world-index-bytes)])
      (and (process-success? git-dir)
           (not (process-result-truncated? git-dir))
           (string-append
            (string-trim-newline
             (utf8->text (process-result-stdout git-dir)))
            "/nom-world-index-"
            (number->string (getpid*))))))

  (define (world-position store workspace)
    (guard
        [condition
         (else
          `(world-unavailable
            observation-failed
            ,(if (message-condition? condition)
                 (condition-message condition)
                 "unknown")))]
      (let ([index (world-index-path workspace)])
        (if (not index)
            '(world-unavailable not-a-git-workspace)
            (let* ([environment (list (string-append "GIT_INDEX_FILE=" index))]
                   [staged
                    (run-git/environment
                     workspace environment
                     '("add" "-A" "--") world-index-bytes)]
                   [tree
                    (and (process-success? staged)
                         (run-git/environment
                          workspace environment
                          '("write-tree") world-index-bytes))])
              (cond
               [(not (and tree (process-success? tree)))
                '(world-unavailable cannot-write-tree)]
               [(process-result-truncated? tree)
                `(world-unavailable exceeds-observation-bound
                                    ,world-index-bytes)]
               [else
                (let* ([oid
                        (string-trim-newline
                         (utf8->text (process-result-stdout tree)))]
                       ;; Unreferenced trees are gc bait. The ref is what
                       ;; makes a recorded world still be there tomorrow.
                       [kept
                        (run-git
                         workspace
                         (list "update-ref"
                               (string-append "refs/nom/worlds/" oid)
                               oid)
                         world-index-bytes)])
                  (if (process-success? kept)
                      `(world ,oid)
                      '(world-unavailable cannot-retain-tree)))]))))))

  ;; --- mounting a world ---------------------------------------------------
  ;;
  ;; `dynamic-wind` is not the fork primitive: it is what materialises a
  ;; position and tears it down, and it belongs beneath the fork with the
  ;; process runner. This is that materialisation. research/THREE-FORKS.md.
  ;;
  ;; A mount is disposable by construction -- the position is the durable
  ;; thing, and a mount can be thrown away and made again from it. That is why
  ;; the bound below is a bound on MOUNTS and not on worlds: recording a world
  ;; costs a tree in an object database, and materialising one costs a
  ;; checkout.
  ;;
  ;; A context fork costs a row. A world fork costs a working tree, and the
  ;; session budget is denominated in micros and cannot express "at most eight
  ;; of those". So the limit lives here, with the thing it limits.
  (define world-mount-limit 8)

  (define world-mount-bytes 65536)

  ;; A mount name is a directory component and is never allowed to be anything
  ;; else. Every path this module builds is `ROOT/NAME`, so a name carrying a
  ;; separator or a parent reference would place a checkout -- and later an
  ;; `rm -rf` -- outside the root the caller nominated.
  (define (mount-name? value)
    (and (string? value)
         (positive? (string-length value))
         (<= (string-length value) 64)
         (not (string=? value "."))
         (not (string=? value ".."))
         (for-all
          (lambda (character)
            (or (char<=? #\a character #\z)
                (char<=? #\A character #\Z)
                (char<=? #\0 character #\9)
                (memv character '(#\- #\_))))
          (string->list value))))

  (define (mount-entries root)
    (guard [condition (else #f)]
      (filter
       (lambda (name)
         (not (or (string=? name ".") (string=? name ".."))))
       (map
        (lambda (entry) (if (pair? entry) (car entry) entry))
        (directory-list root)))))

  ;; Tear one down. Bounded to a direct child of ROOT whose name passes
  ;; `mount-name?`, because the alternative is a recursive delete taking a
  ;; path from somewhere else.
  (define (world-unmount! root name)
    (if (not (mount-name? name))
        `(unmount-refused invalid-mount-name ,name)
        (let* ([path (string-append root "/" name)]
               [removed
                (run-argv "rm" (list "-rf" "--" path)
                          root 30000 world-mount-bytes)])
          (if (process-success? removed)
              `(unmounted ,name)
              `(unmount-refused remove-failed ,name)))))

  ;; The source repository's common git directory, or #f when the source is
  ;; not a repository. `--git-common-dir` is absolute from a linked worktree
  ;; and relative from the main one, so a relative answer is joined to SOURCE
  ;; rather than to wherever this process happens to be.
  (define (source-common-directory source)
    (let ([common
           (run-git source '("rev-parse" "--git-common-dir")
                    world-mount-bytes)])
      (and
       (process-success? common)
       (not (process-result-truncated? common))
       (let ([directory
              (string-trim-newline
               (utf8->text (process-result-stdout common)))])
         (if (and (positive? (string-length directory))
                  (char=? (string-ref directory 0) #\/))
             directory
             (string-append source "/" directory))))))

  ;; Materialise WORLD from SOURCE at ROOT/NAME as a git workspace of the
  ;; source, without registering a worktree: a gitdir inside the mount with
  ;; the source's common directory and the base tree for HEAD. That is what
  ;; makes a mount a POSITION-BEARING workspace -- `world-position', and so
  ;; every mutating effect that records one, reads the workspace it ran in.
  ;; research/MOUNT-CAPTURE.md.
  ;;
  ;; The layout is the one git itself gives a linked worktree -- `commondir'
  ;; is how objects and refs are shared -- minus the registration under
  ;; `.git/worktrees': no branch, nothing for the source repository to
  ;; remember, and `rm -rf' still takes the whole mount back.
  ;;
  ;; `HEAD' is the base TREE oid, not a commit: a world has no ancestry, and
  ;; `git status'/`diff' and `git-state-digest' only compare the seeded index
  ;; to it. Commands that need a commit fail, honestly, rather than
  ;; inventing a history the world does not have.
  (define (world-mount! source world root name)
    (cond
     [(not (and (list? world)
                (= (length world) 2)
                (eq? (car world) 'world)))
      ;; A world that was never a position cannot be mounted, and saying so
      ;; is the point of recording `world-unavailable` rather than #f.
      `(mount-refused not-a-position ,world)]
     [(not (mount-name? name)) `(mount-refused invalid-mount-name ,name)]
     [else
      (let ([entries (mount-entries root)])
        (cond
         [(not entries) `(mount-refused mount-root-unreadable ,root)]
         [(member name entries) `(mount-refused already-mounted ,name)]
         [(>= (length entries) world-mount-limit)
          `(mount-refused mount-limit-reached ,world-mount-limit)]
         [else
          ;; Every failure past the `mkdir` removes the directory again.
          ;; Without this a mount that failed to check out -- an unknown
          ;; tree, a full disk -- leaves an empty directory that counts
          ;; against the bound for the rest of the session, and eight of
          ;; those close the door on a bound nothing has actually used.
          (let* ([path (string-append root "/" name)]
                 [failed
                  (lambda (reason)
                    (world-unmount! root name)
                    reason)])
            (guard
                [condition
                 (else
                  (failed
                   `(mount-refused
                     mount-failed
                     ,(if (message-condition? condition)
                          (condition-message condition)
                          "unknown"))))]
              (mkdir path)
              (let* ([git-directory (string-append path "/.git")]
                     [common (source-common-directory source)])
                (if (not common)
                    (failed '(mount-refused not-a-git-workspace))
                    (begin
                      (mkdir git-directory)
                      (atomic-write-file
                       (string-append git-directory "/commondir")
                       (string->utf8 (string-append common "\n")))
                      (atomic-write-file
                       (string-append git-directory "/HEAD")
                       (string->utf8
                        (string-append (cadr world) "\n")))
                      (let* ([read
                              (run-git
                               path
                               (list "read-tree" (cadr world))
                               world-mount-bytes)]
                             [checked-out
                              (and
                               (process-success? read)
                               (run-git
                                path
                                '("checkout-index" "-a")
                                world-mount-bytes))])
                        (cond
                         [(not (process-success? read))
                          (failed
                           `(mount-refused
                             unknown-tree
                             ,(cadr world)))]
                         [(not (and checked-out
                                    (process-success? checked-out)))
                          (failed
                           `(mount-refused
                             checkout-failed
                             ,(cadr world)))]
                         ;; `read-tree' seeded MOUNT/.git/index, so
                         ;; `status' is born clean. The per-pid capture
                         ;; index `world-position' writes lands in this
                         ;; same gitdir and is removed with it.
                         [else `(mounted ,path)])))))))]))]))

  ;; --- promoting a world ---------------------------------------------------
  ;;
  ;; Promotion is a base-checked apply, not a merge: a world is a write-tree
  ;; snapshot with no ancestry, so there is no merge-base a three-way merge
  ;; could consult, and a two-way endpoint diff would land the session's own
  ;; drift as a revert. The rule is the one research/PROMOTE-AUTHORITY.md §1
  ;; states: require the session's current world to still equal the base the
  ;; cell forked from, and the diff BASE -> CELL then applies clean by
  ;; construction. If the session has moved the answer is a refusal, not a
  ;; conflict.
  ;;
  ;; Everything here reads the two trees from the object database and applies
  ;; to the worktree -- never a mount, which release-one-mount! may already
  ;; have removed, and never a new mount slot, which the bound of eight
  ;; cannot spare. `git diff BASE CELL` needs no checkout.
  (define world-promotion-bytes 1048576)

  ;; Read the session workspace's current world, refusing rather than
  ;; returning a non-position: a world the record cannot name is not a base a
  ;; promotion may be checked against.
  (define (promotion-base-current workspace)
    (match-tagged-list
     (world-position #f workspace)
     [(world oid) oid]
     [else #f]))

  ;; Merge CELL-TREE into the session workspace, provided the session's world
  ;; is still BASE. Returns one of:
  ;;   (promoted WORLD)                -- applied; WORLD is the position the
  ;;                                      workspace now records.
  ;;   (promotion-refused REASON ...)  -- nothing was written.
  (define (world-promotion-merge! workspace base cell-tree)
    (cond
     [(not (world-oid? base))
      `(promotion-refused invalid-base ,base)]
     [(not (world-oid? cell-tree))
      `(promotion-refused invalid-cell-tree ,cell-tree)]
     [else
      (let ([current (promotion-base-current workspace)])
        (cond
         [(not current)
          '(promotion-refused session-world-unobservable)]
         [(not (string=? current base))
          ;; The session moved since the cell forked. This is the honest
          ;; refusal: a fact, not a pile of rejected hunks.
          `(promotion-refused session-moved
                              (base ,base)
                              (current ,current))]
         [(string=? base cell-tree)
          ;; Nothing to do, and saying so is not a failure: the branch's
          ;; outcome is the world the session already has.
          `(promoted ,base)]
         [else
          ;; `git diff TREE TREE' reads both trees from the object
          ;; database, and `git apply' writes the worktree alone. There is
          ;; no scratch index: `apply --index' wants a stat cache that a
          ;; `read-tree'-seeded index does not have, and promotion restores
          ;; file contents, not the staged/unstaged split
          ;; (research/PROMOTE-AUTHORITY.md section 5, constraint 5). The
          ;; next `world-position' capture is what records the result.
          (let* ([diff
                  (run-git
                   workspace
                   (list "diff" "--binary" "--full-index"
                         "--no-ext-diff" "--no-textconv"
                         base cell-tree)
                   world-promotion-bytes)]
                 [applied
                  (and (process-success? diff)
                       (not (process-result-truncated? diff))
                       (run-git
                        workspace
                        '("apply" "--whitespace=nowarn" "-")
                        world-promotion-bytes
                        (process-result-stdout diff)))])
            (cond
             [(not (process-success? diff))
              `(promotion-refused diff-failed ,cell-tree)]
             [(process-result-truncated? diff)
              `(promotion-refused
                exceeds-observation-bound
                ,world-promotion-bytes)]
             [(not (and applied (process-success? applied)))
              `(promotion-refused
                apply-failed
                ,(string-trim-newline
                  (utf8->text
                   (process-result-stderr
                    (or applied diff)))))]
             [else
              (let ([after (promotion-base-current workspace)])
                (if after
                    `(promoted ,after)
                    '(promotion-refused result-unobservable)))]))]))]))

  (define (string-trim-newline text)
    (let loop ([end (string-length text)])
      (if (and (positive? end)
               (memv (string-ref text (- end 1)) '(#\newline #\return)))
          (loop (- end 1))
          (substring text 0 end))))

  (define (git-state-digest workspace)
    (domain-hash
     'nom.git-state.v2
     (git-state workspace (* 16 1024 1024))))

  (define (actual-preconditions workspace proposal)
    (let ([tool (entity-field proposal 'tool)]
          [args (entity-field proposal 'args)])
      (case tool
        [(write-file)
         (let ([relative (arg args 'path)])
           `(preconditions
             (before
              ,relative
              ,(workspace-file-condition workspace relative))))]
        [(apply-patch)
         `(preconditions (git-tree ,(git-state-digest workspace)))]
        [else '(preconditions)])))

  (define (tool-precondition-evidence state effect-id)
    (let-values
        ([(effect proposal)
          (effect-and-proposal state effect-id 'prepared)])
      (let* ([workspace (effect-workspace state effect)]
             [expected (entity-field effect 'preconditions)])
        (with-workspace-lease
         workspace
         (lambda ()
           (let ([actual
                  (actual-preconditions workspace proposal)])
             (if (equal? actual expected)
                 `(checked ,expected)
                 `(failed ,actual))))))))

  (define (publish-datum! store mime datum)
    (publish-artifact!
     store mime (canonical-bytes datum)))

  (define (bytevectors-append values)
    (let* ([length
            (apply + 0 (map bytevector-length values))]
           [result (make-bytevector length)])
      (let loop ([rest values] [offset 0])
        (if (null? rest)
            result
            (let ([bytes (car rest)])
              (bytevector-copy!
               bytes 0 result offset (bytevector-length bytes))
              (loop
               (cdr rest)
               (+ offset (bytevector-length bytes))))))))

  (define (publish-process-output! store result)
    (let ([bytes
           (bytevectors-append
            (list
             (string->utf8
              (string-append
               "NOM-PROCESS-OUTPUT/1\n"
               (canonical-string (process-summary result))
               "\n-- STDOUT --\n"))
             (process-result-stdout result)
             (string->utf8 "\n-- STDERR --\n")
             (process-result-stderr result)))])
      (publish-artifact!
       store
       "application/vnd.nom.process-output"
       bytes
       (bytevector-length bytes))))

  (define (receipt! store effect proposal status output before after usage
                    classification details world)
    (publish-datum!
     store
     "application/vnd.nom.effect-receipt"
     `(effect-receipt
       2
       (effect ,(entity-id effect))
       (execution-digest ,(entity-field effect 'execution-digest))
       (tool ,(entity-field proposal 'tool))
       (schema ,(entity-field proposal 'schema))
       (args ,(entity-field proposal 'args))
       (declared-footprint ,(entity-field effect 'footprint))
       (containment ,(entity-field effect 'containment))
       (status ,status)
       (output ,output)
       (before ,before)
       (after ,after)
       (usage ,usage)
       (classification ,classification)
       (world ,world)
       (details ,details))))

  ;; WORLD is the position this effect left the workspace in, or #f for an
  ;; effect that did not touch it. Every call site states one rather than
  ;; defaulting, so which effects record a world is readable here rather than
  ;; inferred from a footprint somewhere else.
  (define (receipt-data receipt output before after usage classification
                        world)
    `(receipt
      ,receipt ,output ,before ,after ,usage ,classification ,world))

  (define (read-file! store workspace effect proposal)
    (let* ([args (entity-field proposal 'args)]
           [relative (arg args 'path)]
           [maximum (arg args 'max-bytes)]
           [condition (workspace-file-condition workspace relative)]
           [bytes (read-workspace-file workspace relative maximum)]
           [output
            (publish-artifact!
             store "application/octet-stream" bytes maximum)]
           [before `((path ,relative ,condition))]
           [after before]
           [receipt
            (receipt!
             store effect proposal 'succeeded output before after
             `((bytes ,(bytevector-length bytes)))
             'read-only
             '(bounded-read) #f)])
      `(observed
        succeeded
        ,(receipt-data
          receipt output before after
          `((bytes ,(bytevector-length bytes)))
          'read-only #f))))

  (define (list-files! store workspace effect proposal)
    (let* ([args (entity-field proposal 'args)]
           [root (arg args 'root)]
           [maximum (arg args 'max-entries)]
           [entries (list-workspace-entries workspace root maximum)]
           [output
            (publish-datum!
             store
             "application/vnd.nom.file-list"
             `(file-list 1 ,root ,entries))]
           [receipt
            (receipt!
             store effect proposal 'succeeded output '() '()
             `((entries ,(length entries)))
             'read-only
             '(bounded-listing) #f)])
      `(observed
        succeeded
        ,(receipt-data
          receipt output '() '()
          `((entries ,(length entries)))
          'read-only #f))))

  ;; Literal, not regular expressions. Chez has no regex engine, and adding one
  ;; behind a model-supplied pattern would put unbounded backtracking on the
  ;; other side of an untrusted string -- the ordinary way a read-only tool
  ;; becomes a denial of service. A literal scan is linear in the file, has no
  ;; pathological input, and covers the case that dominates in practice: find
  ;; the identifier. A regular-expression variant can be added later behind its
  ;; own bound; it should not be added by relaxing this one.
  ;;
  ;; Without this tool the model has to reach a repository through
  ;; `run-process`, which is `opaque` containment -- the least constrained
  ;; adapter here -- for what is the most ordinary read-only operation there is.
  ;; Four mebibytes, not the quarter that shipped first. A live run against
  ;; this repository silently skipped `reducer.sls` at 278 KB and answered "not
  ;; defined anywhere" about a constant defined in it -- confidently, because
  ;; nothing in the result said a file had been missed. The bound still exists,
  ;; but see `skipped` below: the reporting matters more than the number.
  (define search-file-bytes 4194304)
  (define search-reported-skips 64)
  (define search-line-characters 512)
  (define search-scanned-entries 4096)

  (define (substring-at? text index needle)
    (let ([span (string-length needle)])
      (and (<= (+ index span) (string-length text))
           (let loop ([offset 0])
             (or (= offset span)
                 (and (char=? (string-ref text (+ index offset))
                              (string-ref needle offset))
                      (loop (+ offset 1))))))))

  (define (line-contains? text needle)
    (let ([limit (- (string-length text) (string-length needle))])
      (let loop ([index 0])
        (and (<= index limit)
             (or (substring-at? text index needle)
                 (loop (+ index 1)))))))

  (define (clip-line text)
    (if (<= (string-length text) search-line-characters)
        text
        (substring text 0 search-line-characters)))

  ;; A file that is oversized, not regular, or not text is not an error here --
  ;; it is a file with no matches. Failing the whole search on the first such
  ;; file would make the tool useless in any repository that contains one.
  (define (searchable-text workspace relative)
    (guard [condition (else #f)]
      (utf8->text (read-workspace-file workspace relative search-file-bytes))))

  (define (file-matches workspace relative pattern limit)
    (let ([text (searchable-text workspace relative)])
      (if (not text)
          #f
          (let ([span (string-length text)])
            (let loop ([index 0] [start 0] [line 1] [found '()] [count 0])
              (define (record body rest-index next-start next-line)
                (if (line-contains? body pattern)
                    (loop rest-index next-start next-line
                          (cons `(match ,relative ,line ,(clip-line body))
                                found)
                          (+ count 1))
                    (loop rest-index next-start next-line found count)))
              (cond
               [(= count limit) (reverse found)]
               [(= index span)
                (if (= index start)
                    (reverse found)
                    (reverse
                     (let ([body (substring text start index)])
                       (if (line-contains? body pattern)
                           (cons `(match ,relative ,line ,(clip-line body))
                                 found)
                           found))))]
               [(char=? (string-ref text index) #\newline)
                (record (substring text start index)
                        (+ index 1) (+ index 1) (+ line 1))]
               [else (loop (+ index 1) start line found count)]))))))

  (define (search-files! store workspace effect proposal)
    (let* ([args (entity-field proposal 'args)]
           [pattern (arg args 'pattern)]
           [root (arg args 'root)]
           [maximum (arg args 'max-matches)]
           [entries
            (list-workspace-entries workspace root search-scanned-entries)]
           ;; The skip *list* is a bounded sample (`search-reported-skips`);
           ;; the skip *count* is exact and tracked beside it. Reporting the
           ;; sample's length as the count durably recorded "64" for a search
           ;; that could not read 500 files -- `partial` still fired, so
           ;; absence was not falsely licensed, but the number was wrong.
           [scan
            (let walk ([rest entries] [found '()] [count 0]
                       [skipped '()] [skip-count 0])
              (if (or (null? rest) (= count maximum))
                  (list (reverse found) (reverse skipped) skip-count)
                  (let ([entry (car rest)])
                    (if (not (eq? (caddr entry) 'file))
                        (walk (cdr rest) found count skipped skip-count)
                        (let ([hits
                               (file-matches
                                workspace (cadr entry) pattern
                                (- maximum count))])
                          (if (not hits)
                              ;; Unsearchable, not empty. The distinction is
                              ;; the whole point: a search that quietly omits
                              ;; a file reports absence it did not establish.
                              (walk (cdr rest) found count
                                    (if (< (length skipped)
                                           search-reported-skips)
                                        (cons (cadr entry) skipped)
                                        skipped)
                                    (+ skip-count 1))
                              (walk
                               (cdr rest)
                               (fold-left
                                (lambda (accumulator hit)
                                  (cons hit accumulator))
                                found
                                hits)
                               (+ count (length hits))
                               skipped
                               skip-count)))))))]
           [matches (car scan)]
           [skipped (cadr scan)]
           [skip-count (caddr scan)]
           ;; Three outcomes, not two. `truncated` means there are more matches
           ;; than were returned; `partial` means some files could not be read
           ;; at all, so an empty result is not evidence of absence. Only
           ;; `complete` licenses "it is not there".
           [completeness
            (cond
             [(= (length matches) maximum) 'truncated]
             [(pair? skipped) 'partial]
             [else 'complete])]
           [output
            (publish-datum!
             store
             "application/vnd.nom.search-result"
             `(search-result
               1 ,pattern ,root ,completeness ,matches
               (unsearchable ,skipped)))]
           [receipt
            (receipt!
             store effect proposal 'succeeded output '() '()
             `((matches ,(length matches))
               (completeness ,completeness)
               (unsearchable ,skip-count))
             'read-only
             '(bounded-search) #f)])
      `(observed
        succeeded
        ,(receipt-data
          receipt output '() '()
          `((matches ,(length matches))
            (completeness ,completeness)
            (unsearchable ,skip-count))
          'read-only #f))))

  (define (write-file! store workspace effect proposal)
    (let* ([args (entity-field proposal 'args)]
           [relative (arg args 'path)]
           [content (arg args 'content)]
           [expected (arg args 'expected)]
           [maximum (arg args 'max-bytes)]
           [before-condition
            (workspace-file-condition workspace relative)]
           [before `((path ,relative ,before-condition))])
      (if (not (equal? before-condition expected))
          (let ([receipt
                 (receipt!
                  store effect proposal 'failed #f before before '()
                  'precondition-rejected
                  `(expected ,expected) #f)])
            `(observed
              failed
              ,(receipt-data
                receipt #f before before '()
                'precondition-rejected #f)))
          (let* ([bytes (read-artifact store content)]
                 [_size-check
                  (ensure 'write-file!
                          (<= (bytevector-length bytes) maximum)
                          "content exceeds authorized write bound")]
                 ;; Read before the write and passed to it explicitly, so the
                 ;; mode this write installs is the mode the receipt names.
                 [mode (workspace-file-mode workspace relative)]
                 [after-condition
                  (atomic-write-workspace-file
                   workspace
                   relative
                   bytes
                   expected
                   mode)]
                 [after `((path ,relative ,after-condition))]
                 ;; Observed after the write and before the receipt, so the
                 ;; position the receipt names is the one this effect left.
                 [world (world-position store workspace)]
                 [output
                  (publish-datum!
                   store
                   "application/vnd.nom.write-result"
                   `(write-result
                     1
                     ,relative
                     ,before-condition
                     ,after-condition
                     ,(bytevector-length bytes)))]
                 [receipt
                  (receipt!
                   store effect proposal 'succeeded output before after
                   `((bytes ,(bytevector-length bytes))
                     (mode ,mode))
                   'optimistic-hash-reconcilable
                   '(fd-relative
                     atomic-replace
                     fsync
                     renameat
                     directory-fsync
                     nom-workspace-lease
                     external-writers-uncoordinated)
                   world)])
            `(observed
              succeeded
              ,(receipt-data
                receipt output before after
                `((bytes ,(bytevector-length bytes))
                  (mode ,mode))
                'optimistic-hash-reconcilable world))))))

  ;; WORLD as in `receipt-data': the position this effect left the workspace
  ;; in, or #f when it left it untouched. `git apply --check' failing is the
  ;; second case -- nothing was attempted -- and paying three git invocations
  ;; to observe an unchanged world on the failure path is the kind of cost
  ;; that belongs to nobody.
  (define (process-outcome! store effect proposal result before after
                            classification world)
    (let* ([output (publish-process-output! store result)]
           [status
            (if (process-success? result) 'succeeded 'failed)]
           [usage
            `((duration-ms ,(process-result-duration-ms result))
              (truncated ,(process-result-truncated? result)))]
           [receipt
            (receipt!
             store effect proposal status output before after usage
             classification
             (process-summary result) world)])
      `(observed
        ,status
        ,(receipt-data
          receipt output before after usage classification world))))

  (define (apply-patch! store workspace effect proposal)
    (let* ([args (entity-field proposal 'args)]
           [patch-ref (arg args 'patch)]
           [base (arg args 'base-tree)]
           [maximum (arg args 'max-bytes)]
           [patch (read-artifact store patch-ref)]
           [_bound
            (ensure 'apply-patch!
                    (<= (bytevector-length patch) maximum)
                    "patch exceeds authorized bound")]
           [before-digest (git-state-digest workspace)]
           [before `((git-state ,before-digest))])
      (if (not (string=? before-digest base))
          (let ([receipt
                 (receipt!
                  store effect proposal 'failed #f before before '()
                  'precondition-rejected
                  `(expected-git-state ,base) #f)])
            `(observed
              failed
              ,(receipt-data
                receipt #f before before '()
                'precondition-rejected #f)))
          (let ([check
                 (run-git
                  workspace
                  '("apply" "--check" "--whitespace=nowarn" "-")
                  maximum
                  patch)])
            (if (not (process-success? check))
                (process-outcome!
                 store effect proposal check before before
                 'check-rejected #f)
                (let* ([applied
                        (run-git
                         workspace
                         '("apply" "--whitespace=nowarn" "-")
                         maximum
                         patch)]
                       [after
                        `((git-state
                           ,(git-state-digest workspace)))])
                  (process-outcome!
                   store effect proposal applied before after
                   'git-observed
                   (world-position store workspace))))))))

  (define (run-process! store workspace effect proposal)
    (let* ([args (entity-field proposal 'args)]
           [result
            (with-workspace-directory
             workspace
             (arg args 'cwd)
             (lambda (cwd)
               (run-argv/cancellable
                (arg args 'program)
                (arg args 'argv)
                cwd
                (arg args 'timeout-ms)
                (arg args 'output-max)
                (current-effect-cancellation?))))])
      ;; `run-process' declares write-fs and is the tool most likely to have
      ;; changed the workspace in a way nothing else observed, so it records a
      ;; position whatever its exit code -- a process that failed halfway
      ;; still left a world behind, and that is exactly the world worth being
      ;; able to name.
      (process-outcome!
       store effect proposal result '() '() 'opaque-process
       (world-position store workspace))))

  (define (git-status! store workspace effect proposal)
    (let* ([args (entity-field proposal 'args)]
           [maximum (arg args 'max-bytes)]
           [before-digest (git-state-digest workspace)]
           [result
            (run-git
             workspace
             '("status" "--short" "--branch" "--untracked-files=all")
             maximum)]
           [after-digest (git-state-digest workspace)])
      (process-outcome!
       store
       effect
       proposal
       result
       `((git-state ,before-digest))
       `((git-state ,after-digest))
       'read-only #f)))

  (define (failed-observation! store effect proposal condition)
    (let* ([message
            (if (condition? condition)
                (condition-message condition)
                "unknown adapter failure")]
           [receipt
            (receipt!
             store effect proposal 'failed #f '() '() '()
             'adapter-failure
             `(message ,message) #f)])
      `(observed
        failed
        ,(receipt-data
          receipt #f '() '() '() 'adapter-failure #f))))

  (define (cancelled-observation! store effect proposal)
    (let ([receipt
           (receipt!
            store effect proposal 'failed #f '() '() '()
            'cancelled-before-action
            '(live-cancellation-token) #f)])
      `(observed
        failed
        ,(receipt-data
          receipt #f '() '() '() 'cancelled-before-action #f))))

  (define (execute-effect! store state effect-id . maybe-cancellation)
    (ensure 'execute-effect!
            (or (null? maybe-cancellation)
                (and
                 (null? (cdr maybe-cancellation))
                 (procedure? (car maybe-cancellation))))
            "expected at most one cancellation check")
    (parameterize
        ([current-effect-cancellation?
          (if (null? maybe-cancellation)
              (lambda () #f)
              (car maybe-cancellation))])
      (let-values
          ([(effect proposal)
            (effect-and-proposal state effect-id 'started)])
        ;; The workspace is resolved INSIDE the guard, not before it. A cell
        ;; whose world cannot be mounted -- an unknown tree, the mount bound
        ;; reached, a full disk -- used to raise out of here entirely, and an
        ;; effect whose executor raises is never observed: the drive loop then
        ;; blocks on `unobserved-effects` with no receipt and no reason,
        ;; which is exactly how the world-shape mismatch presented itself two
        ;; commits ago. A cell that has nowhere to run has failed, and a
        ;; failure is a thing this function returns.
        (let* ([tool (entity-field proposal 'tool)]
               [identity (entity-field effect 'adapter)]
               [outcome
                (guard
                    [condition
                     (else
                      (if (memq tool '(write-file apply-patch run-process))
                          `(indeterminate
                            (adapter-error
                             ,(if (message-condition? condition)
                                  (condition-message condition)
                                  "world could not be resolved")))
                          (failed-observation!
                           store effect proposal condition)))]
                  (execute-in-world
                   store state effect proposal tool))])
          (make-effect-execution identity outcome)))))

  (define (execute-in-world store state effect proposal tool)
    (let ([workspace (effect-workspace state effect)])
      (with-workspace-lease
       workspace
       (lambda ()
         (guard
             [condition
              (else
               (if (memq
                    tool
                    '(write-file apply-patch run-process))
                   `(indeterminate
                     (adapter-error
                      ,(condition-message condition)))
                   (failed-observation!
                    store effect proposal condition)))]
           (if (effect-cancelled?)
               (cancelled-observation!
                store effect proposal)
               (case tool
                 [(read-file)
                  (read-file!
                   store workspace effect proposal)]
                 [(list-files)
                  (list-files!
                   store workspace effect proposal)]
                 [(search-files)
                  (search-files!
                   store workspace effect proposal)]
                 [(write-file)
                  (write-file!
                   store workspace effect proposal)]
                 [(apply-patch)
                  (apply-patch!
                   store workspace effect proposal)]
                 [(run-process)
                  (run-process!
                   store workspace effect proposal)]
                 [(git-status)
                  (git-status!
                   store workspace effect proposal)]
                 [else
                  (error 'execute-effect!
                         "unimplemented built-in tool"
                         tool)])))))))

  (define (reconciliation-receipt! store effect proposal classification
                                   output before after details)
    (let ([receipt
           (receipt!
            store effect proposal classification output before after '()
            'hash-reconciled details #f)])
      (receipt-data
       receipt output before after '() 'hash-reconciled #f)))

  (define (reconcile-write! store workspace effect proposal)
    (let* ([args (entity-field proposal 'args)]
           [relative (arg args 'path)]
           [content (arg args 'content)]
           [expected (arg args 'expected)]
           [actual (workspace-file-condition workspace relative)]
           [desired `(sha256 ,(artifact-ref-digest content))]
           [before `((path ,relative ,expected))]
           [after `((path ,relative ,actual))])
      (cond
       [(equal? actual desired)
        (let* ([output
                (publish-datum!
                 store
                 "application/vnd.nom.write-result"
                 `(write-reconciled 1 ,relative ,actual))]
               [receipt
                (reconciliation-receipt!
                 store effect proposal 'succeeded output before after
                 '(desired-hash-present))])
          (make-reconciliation-candidate 'succeeded receipt))]
       [(equal? actual expected)
        (let ([receipt
               (reconciliation-receipt!
                store effect proposal 'failed #f before after
                '(precondition-still-present))])
          (make-reconciliation-candidate 'failed receipt))]
       [else #f])))

  (define (reconcile-effect-candidate! store state effect-id)
    (let-values
        ([(effect proposal)
          (effect-and-proposal state effect-id 'in-doubt)])
      (let ([workspace (session-workspace state)])
        (case (entity-field proposal 'tool)
          [(write-file)
           (reconcile-write! store workspace effect proposal)]
          [else #f]))))
  )
