#!r6rs
;; (nom policy) is imported only to assert against the real path validator that
;; an unrepresentable listing name cannot be echoed back as a tool argument.
(import (chezscheme) (nom base) (nom platform) (nom policy))

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'platform-tests "check failed" name actual 'expected expected)))

(define (contains-subsequence? haystack needle)
  (let ([limit (- (bytevector-length haystack)
                  (bytevector-length needle))])
    (let scan ([offset 0])
      (and (<= offset limit)
           (or (let match ([index 0])
                 (or (= index (bytevector-length needle))
                     (and (= (bytevector-u8-ref haystack (+ offset index))
                             (bytevector-u8-ref needle index))
                          (match (+ index 1)))))
               (scan (+ offset 1)))))))

(define arguments (command-line))
(define root (cadr arguments))
(mkdir root)
(define workspace (canonical-directory root))

(define payload (string->utf8 "hello"))
(define target (resolve-workspace-target workspace "hello.txt"))
(atomic-write-file target payload)

(check 'read
       (utf8->string
        (read-bounded-file
         (resolve-workspace-existing workspace "hello.txt")
         10))
       "hello")
(check 'condition
       (file-condition target)
       `(sha256 ,(sha256-hex payload)))
(check 'fd-relative-read
       (utf8->string
        (read-workspace-file workspace "hello.txt" 10))
       "hello")
(check 'fd-relative-condition
       (workspace-file-condition workspace "hello.txt")
       `(sha256 ,(sha256-hex payload)))
(define replaced (string->utf8 "world"))
(check 'fd-relative-atomic-write
       (with-workspace-lease
        workspace
        (lambda ()
          (atomic-write-workspace-file
           workspace
           "hello.txt"
           replaced
           `(sha256 ,(sha256-hex payload)))))
       `(sha256 ,(sha256-hex replaced)))
(check 'fd-relative-write-visible
       (utf8->string
        (read-workspace-file workspace "hello.txt" 10))
       "world")
(check 'listing
       (list-workspace-entries workspace "." 10)
       '((entry "hello.txt" file)))


;; A write preserves the permission bits and strips the special bits: editing
;; a script does not silently break it, a restricted file stays restricted,
;; and no write carries setuid, setgid, or sticky onto its result. The mode
;; is read through the same
;; parent descriptor that authorized the write, rather than by running stat(1)
;; on the resolved path as a string, which re-resolves every component from the
;; filesystem root after containment has already decided.
(define script (string-append workspace "/script.sh"))
(atomic-write-file script (string->utf8 "old"))
(chmod script #o4755)
(with-workspace-lease
 workspace
 (lambda ()
   (atomic-write-workspace-file
    workspace
    "script.sh"
    (string->utf8 "new")
    `(sha256 ,(sha256-hex (string->utf8 "old"))))))
(check 'executable-bit-preserved
       (bitwise-and (get-mode script) #o100)
       #o100)
(check 'setuid-bit-not-copied
       (bitwise-and (get-mode script) #o7000)
       0)
(check 'preserved-mode-is-canonical (get-mode script) #o755)

(define plain (string-append workspace "/plain.txt"))
(atomic-write-file plain (string->utf8 "old"))
(chmod plain #o600)
(with-workspace-lease
 workspace
 (lambda ()
   (atomic-write-workspace-file
    workspace
    "plain.txt"
    (string->utf8 "new")
    `(sha256 ,(sha256-hex (string->utf8 "old"))))))
;; The confidentiality half of mode preservation. This used to expect #o644:
;; every non-executable file was widened to world-readable, so an operator who
;; had restricted a file to 0600 and approved a write of its *content* got a
;; permission change nothing had asked for and nothing recorded.
(check 'a-restricted-write-stays-restricted
       (get-mode plain)
       #o600)

(check 'new-file-is-not-executable
       (begin
         (with-workspace-lease
          workspace
          (lambda ()
            (atomic-write-workspace-file
             workspace "fresh.txt" (string->utf8 "x") '(absent))))
         (get-mode (string-append workspace "/fresh.txt")))
       #o644)

(define injection-marker
  (string-append workspace "/SHOULD_NOT_EXIST"))
(define result
  (run-argv
   "printf"
   (list "%s" (string-append "'; touch " injection-marker "; '"))
   workspace
   2000
   4096))
(check 'process-status (process-result-status result) 'exited)
(check 'process-code (process-result-exit-code result) 0)
(check 'argv-not-shell
       (file-exists? injection-marker)
       #f)

(putenv "NOM_API_KEY" "must-not-cross-process-boundary")
(putenv "OPENAI_API_KEY" "also-must-not-cross-process-boundary")
(putenv "AWS_SECRET_ACCESS_KEY" "nor-this-secret")
(define isolated
  (run-argv
   "sh"
   '("-c"
     "test -z \"${NOM_API_KEY-}\" && test -z \"${OPENAI_API_KEY-}\" && test -z \"${AWS_SECRET_ACCESS_KEY-}\" && printf isolated")
   workspace
   2000
   4096))
(check 'process-environment-isolated
       (utf8->string (process-result-stdout isolated))
       "isolated")

;; One approved `run-process` can write to `~/.local/bin`, which is on the
;; search path of every later automatic command. With the per-user directories
;; searched first, that single approval became standing execution under
;; auto-approved `git-status`; the system locations must win.
(define shadow-home (string-append root "-home"))
(define shadow-bin (string-append shadow-home "/.local/bin"))
(mkdir shadow-home)
(mkdir (string-append shadow-home "/.local"))
(mkdir shadow-bin)
(atomic-write-file
 (string-append shadow-bin "/git")
 (string->utf8 "#!/bin/sh\nprintf shadowed\n"))
(system (string-append "chmod 755 " shadow-bin "/git"))
(define real-home (getenv "HOME"))
(putenv "HOME" shadow-home)
(define shadowed
  (run-argv "git" '("--version") workspace 10000 4096))
(putenv "HOME" (if (string? real-home) real-home "/"))
(check 'shadowing-git-is-not-executed
       (contains-subsequence?
        (process-result-stdout shadowed)
        (string->utf8 "shadowed"))
       #f)
(check 'the-real-git-ran-instead
       (contains-subsequence?
        (process-result-stdout shadowed)
        (string->utf8 "git version"))
       #t)

(define anchored-directory (string-append workspace "/anchored"))
(mkdir anchored-directory)
(atomic-write-file
 (string-append anchored-directory "/identity")
 (string->utf8 "opened-directory"))
(define anchored-result
  (with-workspace-directory
   workspace
   "anchored"
   (lambda (authority)
     (rename-file
      anchored-directory
      (string-append workspace "/anchored-moved"))
     (mkdir anchored-directory)
     (atomic-write-file
      (string-append anchored-directory "/identity")
      (string->utf8 "replacement-directory"))
     (run-argv
      "sh"
      '("-c" "cat identity")
      authority
      2000
      4096))))
(check 'process-directory-is-fd-anchored
       (utf8->string (process-result-stdout anchored-result))
       "opened-directory")

(define bounded
  (run-argv "sh" '("-c" "printf 123456789") workspace 2000 4))
(check 'output-bound (bytevector-length (process-result-stdout bounded)) 4)
(check 'output-truncated (process-result-truncated? bounded) #t)

(define timed
  (run-argv "sh" '("-c" "sleep 5") workspace 50 1024))
(check 'timeout (process-result-status timed) 'timed-out)

;; A child that exits inside the final poll tick is reaped cleanly a few
;; milliseconds after the deadline the parent slept across, with both pipes at
;; EOF and every byte captured. That is a clean exit within its bound, and the
;; receipt must carry its real status -- the final timeout test is open pipes,
;; not the clock, which used to flag exactly this shape as timed out with the
;; exit status discarded (observed 20/20 before the fix). Twenty attempts and
;; one required success keep this stable under load: a slow machine can push
;; some children past the 45 ms bound into a genuine timeout, but not all
;; twenty, and before the fix not one of twenty ever reported `exited`.
(define final-tick-exits
  (let loop ([n 0] [statuses '()])
    (if (= n 20)
        statuses
        (loop (+ n 1)
              (cons
               (let ([result
                      (run-argv "sh" '("-c" "sleep 0.04; exit 7")
                                workspace 45 1024)])
                 (list (process-result-status result)
                       (process-result-exit-code result)))
               statuses)))))
(check 'a-final-tick-exit-is-not-a-timeout
       (and (member '(exited 7) final-tick-exits) #t)
       #t)
;; A timed-out entry may now legitimately carry a real exit code: a child
;; that exits just as the parent intervenes really did exit, and the status
;; really was cut short. What must never appear is an exit code that is
;; neither 7 nor absent -- that would be an invented number.
(check 'and-no-receipt-invents-a-status
       (for-all
        (lambda (entry)
          (or (equal? entry '(exited 7))
              (equal? entry '(timed-out #f))
              (equal? entry '(timed-out 7))))
        final-tick-exits)
       #t)

;; --- orthogonal outcomes ---------------------------------------------------
;;
;; A run can be cut short AND have exited cleanly. `status`, `exit-code` and
;; `signal` answer three different questions and must not be collapsed into
;; one another's branches.
;;
;; This pair used to be indistinguishable. Both reported
;; `(timed-out #f 15)`: the real wait-status discarded, the exit code
;; dropped, and SIGTERM asserted whether or not it was the signal that
;; killed the process. `process-summary` writes these fields into a durable
;; receipt, so the harness was recording a signal nobody observed.

;; Traps SIGTERM, tidies up, exits 0 inside the termination grace window.
;; Cut short, and exited zero. Both facts are true and both are reported.
(define trapped-exit
  (run-argv "sh" '("-c" "trap 'exit 0' TERM; sleep 30")
            workspace 300 4096))
(check 'a-trapped-termination-is-cut-short
       (process-result-status trapped-exit) 'timed-out)
(check 'and-still-reports-the-exit-it-really-had
       (process-result-exit-code trapped-exit) 0)
(check 'and-claims-no-signal-it-did-not-receive
       (process-result-signal trapped-exit) #f)

;; Ignores SIGTERM, so the escalation to SIGKILL is what ends it. Cut short,
;; killed by 9 -- not by the 15 the old code asserted for every timeout.
(define killed-run
  (run-argv "sh" '("-c" "trap '' TERM; sleep 30")
            workspace 300 4096))
(check 'an-ignored-termination-is-also-cut-short
       (process-result-status killed-run) 'timed-out)
(check 'and-reports-the-signal-that-actually-killed-it
       (process-result-signal killed-run) 9)
(check 'and-invents-no-exit-code-for-a-signalled-process
       (process-result-exit-code killed-run) #f)

;; What a process prints on its way out is the line that explains the
;; shutdown, and it used to be the line that got dropped. The settle loop
;; that drains after the child is reaped ran only until the deadline --
;; already in the past on every timeout -- so the body never executed
;; there. The terminate loop drains too, but it calls waitpid first, so a
;; child that prints and exits promptly is reaped before the next drain and
;; its bytes stay in the pipe. The receipt then carried exit code 0 and no
;; output at all.
(define shutdown-output
  (run-argv "sh" '("-c" "trap 'echo stopping; exit 0' TERM; sleep 30")
            workspace 300 4096))
(check 'output-written-during-shutdown-survives
       (utf8->string (process-result-stdout shutdown-output))
       "stopping\n")
(check 'and-the-exit-it-reported-is-still-there
       (process-result-exit-code shutdown-output) 0)

;; The grace must not become a way for an escaped descendant to extend the
;; run: output written well after the child is gone is not part of it.
(check 'output-from-an-escaped-descendant-is-not-waited-for
       (let ([escaped
              (run-argv
               "sh"
               '("-c" "(setsid sh -c 'sleep 2; echo late') & sleep 30")
               workspace 300 4096)])
         (and
          (let* ([text (utf8->string (process-result-stdout escaped))]
                 [needle "late"]
                 [n (string-length text)]
                 [m (string-length needle)])
            (let loop ([i 0])
              (cond
               [(> (+ i m) n) #f]
               [(string=? (substring text i (+ i m)) needle) #t]
               [else (loop (+ i 1))])))
          #t))
       #f)

;; The whole point: the two are no longer the same receipt.
(check 'the-two-timeouts-are-distinguishable
       (equal?
        (list (process-result-exit-code trapped-exit)
              (process-result-signal trapped-exit))
        (list (process-result-exit-code killed-run)
              (process-result-signal killed-run)))
       #f)

;; A descendant that leaves the spawned process group survives the group kill
;; and holds the inherited pipes open. The run still overran its authorized
;; bound, so the receipt must say so rather than reporting the direct child's
;; clean exit.
(define escaped
  (run-argv "sh" '("-c" "setsid sleep 2") workspace 200 1024))
(check 'group-escape-still-times-out
       (process-result-status escaped)
       'timed-out)

;; The adapter holds the workspace lease and the effect lock for as long as it
;; is inside a run, so an escaped descendant must not be able to decide how
;; long that is. The bound here is the authorized 300 ms, generously padded;
;; the escapee outlives it by two orders of magnitude, and a reader that waits
;; for end-of-file rather than for the deadline fails this by ~30 seconds.
(define escaped-start (real-time))
(define long-escape
  (run-argv "sh" '("-c" "setsid sleep 30") workspace 300 1024))
(check 'long-group-escape-times-out
       (process-result-status long-escape)
       'timed-out)
(check 'long-group-escape-returns-at-the-bound
       (< (- (real-time) escaped-start) 5000)
       #t)
(check 'long-group-escape-duration-is-reported-honestly
       (< (process-result-duration-ms long-escape) 5000)
       #t)

;; stdin is written from the same loop that reads stdout. A child that fills a
;; pipe buffer before reading its input deadlocks any adapter that writes the
;; payload up front and only then starts reading.
(define fed
  (run-argv
   "sh"
   '("-c" "printf 'x%.0s' $(seq 1 200000); cat")
   workspace
   10000
   262144
   (string->utf8 "payload\n")))
(check 'stdin-payload-reaches-the-child
       (process-result-status fed)
       'exited)
(check 'stdin-payload-is-echoed-after-the-output
       (contains-subsequence?
        (process-result-stdout fed)
        (string->utf8 "payload"))
       #t)
(check 'large-output-is-not-truncated-by-the-feeder
       (>= (bytevector-length (process-result-stdout fed)) 200000)
       #t)

(define cancellation-polls 0)
(define cancelled
  (run-argv/cancellable
   "sh"
   '("-c" "sleep 5")
   workspace
   10000
   1024
   (lambda ()
     (set! cancellation-polls (+ cancellation-polls 1))
     (> cancellation-polls 5))))
(check 'process-cancellation
       (process-result-status cancelled)
       'cancelled)

(define outside
  (string-append root "-outside"))
(mkdir outside)
(define link (string-append workspace "/escape"))
(system (string-append "ln -s -- " outside " " link))
(define (rejects? thunk)
  (guard [condition (else #t)]
    (thunk)
    #f))
(check 'symlink-escape
       (rejects?
        (lambda ()
          (resolve-workspace-existing workspace "escape")))
       #t)
(check 'fd-relative-symlink-read-rejected
       (rejects?
        (lambda ()
          (read-workspace-file workspace "escape" 10)))
       #t)
(check 'fd-relative-symlink-write-rejected
       (rejects?
        (lambda ()
          (atomic-write-workspace-file
           workspace
           "escape/owned"
           (string->utf8 "no")
           '(absent))))
       #t)

;; Defense in depth for the same boundary as the policy-layer refusal: the
;; adapter itself must not traverse into the git directory even if a proposal
;; reached it.
(check 'git-directory-read-rejected
       (rejects?
        (lambda () (read-workspace-file workspace ".git/config" 4096)))
       #t)
(check 'git-directory-write-rejected
       (rejects?
        (lambda ()
          (atomic-write-workspace-file
           workspace
           ".git/hooks/pre-commit"
           (string->utf8 "no")
           '(absent))))
       #t)

(define crowded (string-append workspace "/crowded"))
(mkdir crowded)
(do ([index 0 (+ index 1)])
    ((= index 20))
  (atomic-write-file
   (string-append crowded "/f" (number->string index))
   #vu8()))
(check 'streamed-listing-bound
       (rejects?
        (lambda ()
          (list-workspace-entries workspace "crowded" 1)))
       #t)

;; A filename is bytes and need not be valid UTF-8. `utf8->string` substitutes
;; U+FFFD rather than refusing, so the listing used to report `bad\xff` as
;; `bad<fffd>` -- a path that resolves to nothing, or, where a genuine
;; `bad<fffd>` also exists, to the wrong file and its kind. Neither name nor
;; kind may be invented. The reported form carries the real bytes and is one
;; `workspace-path?` refuses, so it cannot be echoed back as a tool argument.
(define unnameable (string-append workspace "/unnameable"))
(mkdir unnameable)
(check 'unnameable-fixture
       (process-result-exit-code
        (run-argv
         "sh"
         (list "-c" "printf 'x' > \"$(printf 'nom\\377')\"")
         unnameable 5000 4096))
       0)
(check 'unrepresentable-name-is-reported-as-such
       (list-workspace-entries workspace "unnameable" 10)
       '((entry "unnameable/:unrepresentable:6e6f6dff" unrepresentable)))
(check 'and-cannot-be-echoed-back-as-a-path
       (workspace-path? "unnameable/:unrepresentable:6e6f6dff")
       #f)

(printf "PASS platform: ~d checks\n" checks)
