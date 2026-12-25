#!r6rs
;; Human-as-oracle, end to end: a route whose provider is the
;; make-human-oracle-adapter drives real work requests through string
;; ports. Three scenarios pin the organ:
;;
;;   plain text -- an answer that completes the work normally
;;   /tool      -- a tool proposal whose receipt flows like any effect's
;;   malformed  -- a /tool line the uniform gate refuses; the corrective
;;                 turn re-prompts, and a later line completes the work
;;
;; The reducer never learns who answered; receipts cite the adapter.
(import (chezscheme)
        (matchable)
        (nom base)
        (nom context)
        (nom domain)
        (nom human-oracle)
        (nom policy)
        (nom provider)
        (nom reducer)
        (nom runtime)
        (nom store))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'human-oracle-tests "check failed" label actual 'expected expected)))

(define arguments (command-line))
(define root (cadr arguments))

(define (clear-tree! path)
  (for-each
   (lambda (entry)
     (let ([child (string-append path "/" entry)])
       (cond
        ((file-symbolic-link? child) (delete-file child))
        ((file-directory? child)
         (clear-tree! child) (delete-directory child))
        (else (delete-file child)))))
   (directory-list path)))

(when (file-exists? root) (clear-tree! root))
(mkdir root)

(define (human-adapter-for script)
  (make-human-oracle-adapter
   "provider:human" "provider:human:v1" "deployment:local" #f #f
   script (open-output-string)))

(define (script-port . lines)
  (open-string-input-port
   (apply string-append
          (let loop ([rest lines] [acc '()])
            (if (null? rest)
                (reverse acc)
                (loop (cdr rest) (cons "\n" (cons (car rest) acc))))))))

(define (work-state runtime)
  (match (state-entities (runtime-state runtime) 'work-request)
    [(req . _) req]
    [else #f]))

(define (build-session name script . maybe-policy)
  (define session-adapter (human-adapter-for script))
  (define workspace (string-append root "/ws-" name))
  (define store
    (create-store (string-append root "/" name ".sqlite3")
                  (string-append "session:" name)))
  (define context-policy
    (make-context-policy "context:ho" 131072 1 8
                         (make-fold-limits 100000 10000 62432)))
  (define route
    (make-route
     "route:coding" 'coding
     "provider:human"
     (provider-adapter-identity session-adapter)
     "endpoint:test" "model:human" "nom-canonical-v1"
     context-policy '(read-file git-status) 4096
     '(pricing 0 0 0 0 0) '(never) 1
     'selection-summarized))
  (define runtime
    (make-runtime store
                  (list session-adapter)
                  (make-default-verifier)
                  (lambda () 1000)))
  (mkdir workspace)
  (call-with-port
      (open-file-output-port
       (string-append workspace "/seed.txt")
       (file-options no-fail) 'block (native-transcoder))
    (lambda (p) (put-string p "human-oracle evidence\n")))
  (runtime-submit!
   runtime "input:init"
   `(initialize ,workspace
                ,(runtime-publish-text! runtime "Trusted init.")
                ,(if (null? maybe-policy) (make-default-policy) (car maybe-policy))
                (,route)
                ,(make-budget (string-append "budget:" name) 10000000 'usd-micros)
                "lineage:main" "scope:root"))
  (runtime-submit!
   runtime "input:msg"
   `(send-message "scope:root"
                  ,(string-append "message:" name)
                  ,(runtime-publish-text! runtime "Report your status.")
                  ,(string-append "request:" name)
                  ,(string-append "work:" name)
                  ,(string-append "cont:" name)
                  ,(string-append "prov:" name)
                  coding (verification-contract none)
                  100000000 50000000 10))
  ;; House drive pattern (cf. provider-http-tests drive-to-terminal):
  ;; alternate drive and bounded waits until the work request is terminal,
  ;; failing loudly with blockers rather than guessing at phase flags.
  (let loop ([attempts 120])
    (let ([req (work-state runtime)])
      (if (and req
               (memq (entity-state req) '(completed failed cancelled)))
          (void)
          (begin
            (unless (positive? attempts)
              (error 'human-oracle-tests
                     (string-append name ": drive did not terminate")
                     (runtime-blockers runtime)))
            (runtime-drive-until-blocked! runtime 200)
            (runtime-wait! runtime 100)
            (loop (- attempts 1))))))
  runtime)
(define (work-terminal? runtime)
  (let ([req (work-state runtime)])
    (and req (memq (entity-state req) '(completed failed cancelled)))))

;;; --- scenario 1: a plain line is an answer ---------------------------------

(define rt-answer
  (build-session "answer" (script-port "All done from the human side.")))

(let ((rev (reverse (map event-payload
                         (state-events (runtime-state rt-answer))))))
  (for-each
   (lambda (p)
     (when (memq (car p) '(provider-terminal provider-response-malformed
                                             provider-response-corrected work-completed
                                             work-failed finish-work))
       (printf "EVT ~s~n" p)))
   rev))

(check 'every-provider-attempt-was-the-human-oracle
       (for-all
        (lambda (p)
          (match-tagged-list (entity-field p 'adapter)
                             [(provider-adapter id implementation deployment configuration)
                              (and (string=? id "provider:human")
                                   (string=? implementation "provider:human:v1"))]
                             [else #f]))
        (state-entities (runtime-state rt-answer) 'provider-attempt))
       #t)

;;; --- scenario 2: /tool proposes; the receipt flows like any effect's -------

(define rt-tool
  (build-session
   "tool"
   (script-port
    "/tool read-file {\"path\": \"seed.txt\", \"max-bytes\": 64}"
    "The seed file says: human-oracle evidence")))

(check 'a-tool-line-completes-after-the-effect
       (entity-state (work-state rt-tool)) 'completed)

(check 'an-effect-ran-and-produced-a-receipt
       (> (length
           (filter
            (lambda (e) (eq? (entity-state e) 'observed))
            (state-entities (runtime-state rt-tool) 'effect-attempt)))
          0)
       #t)

(check 'the-tool-result-node-cites-an-effect-author
       (exists
        (lambda (node)
          (match-tagged-list (entity-field node 'author)
                             [(effect-attempt id) #t]
                             [else #f]))
        (filter
         (lambda (node)
           (eq? (entity-field node 'segment-kind) 'tool-result))
         (state-entities (runtime-state rt-tool) 'context-node)))
       #t)

;;; --- scenario 3: malformed /tool meets the uniform gate --------------------

(define rt-gate
  (build-session
   "gate"
   (script-port
    "/tool no-such-tool {\"x\": 1}"
    "/tool read-file {\"path\": \"missing.txt\", \"max-bytes\": 8}"
    "Fine, we are done anyway.")))

(check 'gate-refusals-still-let-the-work-complete
       (entity-state (work-state rt-gate)) 'completed)

;; Two refusals happened before the answer: unknown tool by the gate, then a
;; failed read by error mending. The correction attempts exist as ordinary
;; provider-attempts, which is the whole claim: a human's bad line is handled
;; exactly like a model's.
(check 'correction-attempts-were-planned-for-refused-lines
       (> (length
           (state-entities (runtime-state rt-gate) 'provider-attempt))
          2)
       #t)

(define (string-contains? haystack needle)
  (let ([hn (string-length haystack)] [nn (string-length needle)])
    (let loop ([i 0])
      (cond
       [(> (+ i nn) hn) #f]
       [(string=? (substring haystack i (+ i nn)) needle) #t]
       [else (loop (+ i 1))]))))

;;; --- organ 1c: policy oracle declarations gate routes ----------------------

(define declared-policy
  (make-policy "policy:declared" 1
               (entity-field (make-default-policy) 'rules)
               (append
                (entity-field (make-default-policy) 'adapters)
                (list '(oracle "provider:human" human "provider:human:v1"
                               "deployment:local")))
               '(approval-defaults)))

(define rt-declared
  (build-session "declared"
                 (script-port "Declared oracle answers.")
                 declared-policy))
(check 'a-declared-oracle-initializes-and-completes
       (entity-state (work-state rt-declared)) 'completed)

(define undeclared-policy
  (make-policy "policy:undeclared" 1
               (entity-field (make-default-policy) 'rules)
               (append
                (entity-field (make-default-policy) 'adapters)
                (list '(oracle "provider:stranger" cache "c:v1" "deployment:local")))
               '(approval-defaults)))

(define undeclared-submission
  (let* ((adapter (human-adapter-for (script-port "x")))
         (ctx (make-context-policy "context:u" 131072 1 8
                                   (make-fold-limits 100000 10000 62432)))
         (store (create-store
                 (string-append root "/undeclared.sqlite3")
                 "session:undeclared"))
         (rt (make-runtime store (list adapter)
                           (make-default-verifier) (lambda () 1000)))
         (workspace (string-append root "/ws-undeclared")))
    (mkdir workspace)
    (runtime-submit!
     rt "input:init"
     `(initialize ,workspace
                  ,(runtime-publish-text! rt "init")
                  ,undeclared-policy
                  (,(make-route
                     "route:coding" 'coding
                     "provider:human"
                     (provider-adapter-identity adapter)
                     "endpoint:test" "model:human" "nom-canonical-v1"
                     ctx '(read-file) 4096
                     '(pricing 0 0 0 0 0) '(never) 1
                     'selection-summarized))
                  ,(make-budget "budget:undeclared" 10000000 'usd-micros)
                  "lineage:main" "scope:root"))))

(check 'an-undeclared-route-provider-is-refused-at-init
       (submission-status undeclared-submission) 'rejected)

(check 'the-refusal-names-the-missing-declaration
       (string-contains?
        (caddr (submission-result undeclared-submission))
        "no policy oracle declaration")
       #t)

(printf "PASS human-oracle: ~d checks~n" checks)
