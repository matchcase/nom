#!r6rs
;; The ignition switch. One fast, offline, scripted pass over the organ
;; groups, answering one question: does this part of the car run?
;;
;;   protocol       init -> send -> drive -> effect -> answer -> verify pass
;;   authority      write-file proposal granted; its authorization consumed
;;   refusal        a response the adapter refuses ends in honest failure
;;   failed-effect  a failing effect does not kill the session
;;   cache          decision-cache mode fails honestly as a typed miss
;;
;; Two of these groups were named for mechanisms they do not exercise, which
;; is worse than not having them: `gate' never reached the uniform gate (the
;; scripted adapter refuses during decode, before the reducer sees anything)
;; and `mending-cascade' touched neither error mending nor cascade
;; invalidation. They are renamed for what they actually drive. The
;; mechanisms themselves are pinned where they can be observed:
;;
;;   uniform gate           reducer-tests (validate-oracle-response, 6 checks)
;;   error mending          context-tests (drop-error-chains over real
;;                          effect-attempts in three outcome states)
;;   cascade invalidation   context-tests (provenance-stale? over real
;;                          provider-attempts)
;;   human oracle, registry, fold-tool, cli vocabulary
;;                          the sibling suites `make smoke' also runs
;;
;; Everything here uses scripted providers in temp dirs -- no network, no
;; keys -- and finishes in about one second of wall time. Assertions end in
;; error, so any organ failure fails CI loudly.
(import
 (chezscheme)
 (nom artifact)
 (nom base)
 (nom client)
 (nom context)
 (nom domain)
 (nom oracle)
 (nom policy)
 (nom provider)
 (nom runtime)
 (nom store))

(define checks 0)
(define organs '())

(define (organ! name thunk)
  (thunk)
  (set! organs (cons name organs)))

(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'smoke "check failed" label actual 'expected expected)))

(define arguments (command-line))
(unless (= (length arguments) 2)
  (error 'smoke "usage: smoke <scratch-root>" arguments))
(define root (cadr arguments))

(define (clear-tree! path)
  (for-each
   (lambda (entry)
     (let ((child (string-append path "/" entry)))
       (cond
        ((file-symbolic-link? child) (delete-file child))
        ((file-directory? child)
         (clear-tree! child)
         (delete-directory child))
        (else (delete-file child)))))
   (directory-list path)))

(if (file-directory? root)
    (clear-tree! root)
    (when (file-exists? root) (delete-file root)))
(unless (file-directory? root) (mkdir root))

;; Drive-loop tuning, named because the two numbers have different units:
;; DRIVE-STEPS caps work units per drive call; POLL-WAIT-MS bounds the wait
;; between cycles. Eighty cycles far exceeds what these scripted sessions
;; need (measured: about one second total).
(define max-drive-cycles 80)
(define drive-steps-per-cycle 200)
(define poll-wait-ms 50)

(define context-policy
  (make-context-policy "context:smoke" 131072 1 8
                       (make-fold-limits 100000 10000 62432)))

(define (scripted-adapter entries)
  (make-scripted-provider-adapter "provider:scripted" entries))


;; Publish the smoke write payload, then build the write-file entry pair
;; that cites it. One function so the entries thunk stays a single call
;; with mending-shaped parens.
(define (publish-then-entries store)
  (let ((content-ref
         (publish-artifact! store "text/plain"
                            (string->utf8 "smoke writes bytes"))))
    (list
     (list 'tool 'write-file
           (list (list 'path "out.txt")
                 (list 'content content-ref)
                 (list 'expected '(absent))
                 (list 'max-bytes 64)))
     (list 'answer "wrote"))))
;; Drive RUNTIME until its REQUEST-ID work request reaches a terminal state,
;; granting every waiting approval each cycle (autonomous policy). The
;; grant/drive interleave lives here and nowhere else.
(define (drive-with-grants! runtime request-id who)
  (let loop ((n max-drive-cycles))
    (for-each
     (lambda (approval)
       (when (eq? (entity-state approval) 'waiting)
         (client-grant!
          runtime
          (string-append "input:g-" (entity-id approval))
          (entity-id approval)
          (entity-field approval 'execution-digest))))
     (state-entities (runtime-state runtime) 'approval))
    (let ((req (state-entity (runtime-state runtime) 'work-request
                             request-id)))
      (unless (and req
                   (memq (entity-state req) '(completed failed cancelled)))
        (when (zero? n)
          (error 'smoke
                 (string-append who ": did not terminate")
                 (runtime-blockers runtime)))
        (runtime-drive-until-blocked! runtime drive-steps-per-cycle)
        (runtime-wait! runtime poll-wait-ms)
        (loop (- n 1))))))

;; A complete scripted session against its own scratch world. ENTRY-THUNK
;; receives the freshly created store so entries can publish artifacts
;; first (write-file content must cite published refs); pass a plain list
;; when nothing needs publishing. Returns the driven runtime; the caller
;; closes nothing -- process exit reaps it, matching every other suite.
(define (run-session! name entry-thunk tools)
  (let* ((world (string-append root "/ws-" name))
         (store
          (create-store (string-append root "/" name ".sqlite3")
                        (string-append "session:" name)))
         (entries
          (if (procedure? entry-thunk) (entry-thunk store) entry-thunk))
         (adapter (scripted-adapter entries))
         (route
          (make-route "route:coding" 'coding
                      "provider:scripted"
                      (provider-adapter-identity adapter)
                      "endpoint:test" "model:scripted"
                      "nom-canonical-v1"
                      context-policy tools 4096
                      '(pricing 0 0 0 0 0) '(never) 1
                      'selection-summarized))
         (rt
          (make-runtime store (list adapter)
                        (make-default-verifier) (lambda () 1000))))
    (mkdir world)
    (runtime-submit!
     rt "input:init"
     `(initialize ,world
                  ,(runtime-publish-text! rt "Trusted init.")
                  ,(make-default-policy)
                  (,route)
                  ,(make-budget
                    (string-append "budget:" name) 10000000 'usd-micros)
                  "lineage:main" "scope:root"))
    (runtime-submit!
     rt "input:msg"
     `(send-message "scope:root"
                    ,(string-append "message:" name)
                    ,(runtime-publish-text! rt "Do the task.")
                    ,(string-append "request:" name)
                    ,(string-append "work:" name)
                    ,(string-append "cont:" name)
                    ,(string-append "prov:" name)
                    coding
                    (verification-contract none)
                    100000000 50000000 10))
    (drive-with-grants! rt (string-append "request:" name) name)
    rt))

(define protocol-entries
  (list
   (list 'tool 'read-file
         (list (list 'path "INSTRUCTION.txt")
               (list 'max-bytes 4096)))
   (list 'answer "read it")))

;; --- protocol: the full arc on one scripted turn ----------------------------

(organ!
 'protocol
 (lambda ()
   (let ((rt
          (run-session! "protocol" protocol-entries
                        '(read-file list-files git-status))))
     (check 'smoke-protocol-completes
            (entity-state
             (state-entity (runtime-state rt) 'work-request
                           "request:protocol"))
            'completed)
     (check 'smoke-protocol-effect-ran
            (exists
             (lambda (e) (eq? (entity-state e) 'observed))
             (state-entities (runtime-state rt) 'effect-attempt))
            #t))))

;; --- authority: write-file granted, its authorization consumed --------------

(organ!
 'authority
 (lambda ()
   ;; write-file's content must be a PUBLISHED artifact -- the store
   ;; refuses proposals citing unpublished refs -- so the entries thunk
   ;; publishes into the fresh store before building them.
   (let ((rt
          (run-session!
           "authority"
           (lambda (store)
             (publish-then-entries store))
           '(read-file list-files write-file git-status))))
     (check 'smoke-authority-granted-and-consumed
            (and (exists
                  (lambda (a) (eq? (entity-state a) 'granted))
                  (state-entities (runtime-state rt) 'approval))
                 (exists
                  (lambda (a) (eq? (entity-state a) 'consumed))
                  (state-entities (runtime-state rt) 'authorization)))
            #t))))

;; --- refusal: an unusable response ends in an honest terminal failure ------

(organ!
 'refusal
 (lambda ()
   ;; This read-file entry omits the required max-bytes. The scripted
   ;; adapter validates and refuses it while decoding, so the ATTEMPT
   ;; fails; with no further entries the work ends `failed' rather than
   ;; hanging, which is the property worth smoke-testing. It does NOT
   ;; reach `validate-oracle-response' -- nothing gets as far as the
   ;; reducer -- so this is not a test of the uniform gate; see the header.
   (let ((rt
          (run-session!
           "gate"
           (list (list 'tool 'read-file
                       (list (list 'path "x"))))
           '(read-file list-files git-status))))
     (check 'smoke-refusal-fails-honestly
            (entity-state
             (state-entity (runtime-state rt) 'work-request
                           "request:gate"))
            'failed))))

;; --- failed-effect: a failing effect does not kill the session -------------

(organ!
 'failed-effect
 (lambda ()
   ;; `run-process false' exits nonzero, so the effect settles with a
   ;; failed outcome and the model answers anyway. What this pins is that
   ;; the session survives and completes -- not that the failed receipt is
   ;; dropped from later prompts, which is error mending and which this
   ;; check cannot see: it stayed green with the predicate replaced by #f.
   ;; That property is pinned in context-tests instead.
   (let ((rt
          (run-session!
           "mend"
           (list (list 'tool 'run-process
                       (list (list 'program "false")
                             (list 'argv (list "false"))
                             (list 'cwd ".")
                             (list 'network #f)
                             (list 'timeout-ms 1000)
                             (list 'output-max 1024)))
                 (list 'answer "recovered anyway"))
           '(read-file list-files run-process git-status))))
     (check 'smoke-failed-effect-still-completes
            (entity-state
             (state-entity (runtime-state rt) 'work-request
                           "request:mend"))
            'completed))))

;; --- cache: a decision-cache route fails honestly on a cold session ---------

(organ!
 'cache
 (lambda ()
   (let* ((store
           (create-store (string-append root "/cache.sqlite3")
                         "session:cache"))
          (adapter
           (make-decision-cache-adapter "provider:cache"
                                        "provider:decision-cache:v1"
                                        "deployment:local" #f #f))
          (route
           (make-route "route:coding" 'coding
                       "provider:cache"
                       (provider-adapter-identity adapter)
                       "endpoint:test" "model:cache"
                       "nom-canonical-v1"
                       context-policy '(read-file) 4096
                       '(pricing 0 0 0 0 0) '(never) 1
                       'selection-summarized))
          (rt
           (make-runtime store (list adapter)
                         (make-default-verifier) (lambda () 1000))))
     (mkdir (string-append root "/ws-cache"))
     (runtime-submit!
      rt "input:init"
      `(initialize ,(string-append root "/ws-cache")
                   ,(runtime-publish-text! rt "init")
                   ,(make-default-policy)
                   (,route)
                   ,(make-budget "budget:cache" 10000000 'usd-micros)
                   "lineage:main" "scope:root"))
     (runtime-submit!
      rt "input:msg"
      `(send-message "scope:root"
                     "message:cache"
                     ,(runtime-publish-text! rt "Do the task.")
                     "request:cache" "work:cache" "cont:cache"
                     "prov:cache"
                     coding (verification-contract none)
                     100000000 50000000 10))
     (drive-with-grants! rt "request:cache" "cache")
     (check 'smoke-cache-miss-fails-honestly
            (entity-state
             (state-entity (runtime-state rt) 'work-request
                           "request:cache"))
            'failed))))

(printf "SMOKE organs passed: ~s (~d checks)~n" (reverse organs) checks)
