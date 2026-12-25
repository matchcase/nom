#!r6rs
;; Oracle registry substitutability: three oracle types driving identical
;; reducer paths. Proves A2 -- the oracle is swappable because every adapter
;; type exercises the same state machine.
;;
;; Three oracle types:
;;   model   -- callback adapter simulating model reasoning
;;   fixture -- callback adapter returning canned text
;;   human   -- callback adapter whose body comes from a file, the shape a
;;              blocking human oracle wears when driven from a script
;;
;; Each runs the same task in its own session. Assertions verify that all
;; three produce structurally identical protocol outcomes.
(import (chezscheme)
        (matchable)
        (nom context)
        (nom domain)
        (nom policy)
        (nom provider)
        (nom reducer)
        (nom runtime)
        (nom store))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'oracle-registry-tests "check failed" label actual 'expected expected)))

;; Scratch root comes from argv, like every other suite the Makefile drives;
;; a fixed path would collide across concurrent runs and leak state between
;; them.
(define arguments (command-line))
(define root (cadr arguments))

;; Defensive cleanup for an existing tree: symbolic links are deleted as
;; links, never traversed, so the walk cannot escape the root. Chez's
;; delete-directory refuses non-empty trees silently, which is why the
;; recursion is explicit.
(define (clear-tree! path)
  (for-each
   (lambda (entry)
     (let ([child (string-append path "/" entry)])
       (cond
        ((file-symbolic-link? child) (delete-file child))
        ((file-directory? child)
         (clear-tree! child)
         (delete-directory child))
        (else (delete-file child)))))
   (directory-list path)))

(when (file-exists? root) (clear-tree! root))
(mkdir root)

(define stimulus-text "Report your status.")
(define init-text "Trusted init.")

;; --- helpers ---------------------------------------------------------------

(define (needs-recovery? state)
  (or (exists (lambda (p) (eq? (entity-state p) 'started))
              (state-entities state 'provider-attempt))
      (exists (lambda (e) (eq? (entity-state e) 'started))
              (state-entities state 'effect-attempt))))

(define (work-terminal? state)
  (match (state-entities state 'work-request)
    [() #t]
    [(req . _) (memq (entity-state req) '(completed failed cancelled))]))

;; Drive until the work request is terminal or fail loudly with the blockers;
;; a silent timeout would leave every downstream assertion reading stale
;; state and failing somewhere far from the cause.
(define (drive-to-completion! runtime)
  (when (needs-recovery? (runtime-state runtime))
    (runtime-recover! runtime))
  (let loop ([n 60])
    (unless (or (zero? n) (work-terminal? (runtime-state runtime)))
      (runtime-drive-until-blocked! runtime 200)
      (runtime-wait! runtime 500)
      (loop (- n 1))))
  (unless (work-terminal? (runtime-state runtime))
    (error 'oracle-registry-tests
           "drive did not terminate"
           (runtime-blockers runtime))))

;; Builds a complete session with ONE oracle adapter bound to its route.
(define (build-session name adapter)
  (define workspace (string-append root "/ws-" name))
  (define store
    (create-store (string-append root "/" name ".sqlite3")
                  (string-append "session:" name)))
  (define context-policy
    (make-context-policy "context:reg" 131072 1 8
                         (make-fold-limits 100000 10000 62432)))
  (define route
    (make-route
     (string-append "route:" name) 'coding
     (provider-adapter-id adapter)
     (provider-adapter-identity adapter)
     "endpoint:test" "model:test" "nom-canonical-v1"
     context-policy '(read-file git-status) 4096
     '(pricing 0 0 0 0 0) '(never) 1
     'selection-summarized))
  (define runtime
    (make-runtime store (list adapter)
                  (make-default-verifier) (lambda () 1000)))
  (mkdir workspace)
  (runtime-submit!
   runtime "input:init"
   `(initialize ,workspace
                ,(runtime-publish-text! runtime init-text)
                ,(make-default-policy)
                (,route)
                ,(make-budget (string-append "budget:" name) 10000000 'usd-micros)
                "lineage:main" "scope:root"))
  (runtime-submit!
   runtime "input:msg"
   `(send-message "scope:root"
                  ,(string-append "message:" name)
                  ,(runtime-publish-text! runtime stimulus-text)
                  ,(string-append "request:" name)
                  ,(string-append "work:" name)
                  ,(string-append "cont:" name)
                  ,(string-append "prov:" name)
                  coding (verification-contract none)
                  100000000 50000000 10))
  (drive-to-completion! runtime)
  runtime)

(define (kinds-touched runtime)
  (filter (lambda (kind) (pair? (state-entities (runtime-state runtime) kind)))
          '(provider-attempt work-attempt workflow-cont)))

(define (produced-answer? runtime)
  (exists (lambda (m) (eq? (entity-field m 'role) 'assistant))
          (state-entities (runtime-state runtime) 'message)))

;;; --- three oracle types ----------------------------------------------------

;; One skeleton, three bodies: what varies between model, fixture and human
;; is where the answer text comes from, nothing else.
(define (make-answer-adapter id usage-tag body-thunk)
  (make-callback-provider-adapter
   id (string-append id ":v1") "deployment:test" #f #f
   (lambda (store state provider req-bytes cancel?)
     (make-provider-execution
      (entity-field provider 'adapter)
      `(terminal
        (completed
         (answer ,(derived-id 'message (entity-id provider))
                 ,(publish-artifact! store "text/plain; charset=utf-8"
                                     (string->utf8 (body-thunk)))
                 ()))
        (usage 100 0 0 50 0 1 (,usage-tag)))))))

(define model-adapter (make-answer-adapter "provider:model" 'model
                                           (lambda () "Model analysis.")))
(define fixture-adapter (make-answer-adapter "provider:fixture" 'fixture
                                             (lambda () "Fixture done.")))

;; Human input arrives through a file here; production wires the same thunk
;; to stdin/stdout around a blocking read.
(define human-response-path (string-append root "/human-input.txt"))
(call-with-output-file human-response-path
  (lambda (p) (put-string p "Human reviewed and approved.")))

(define human-adapter
  (make-answer-adapter "provider:human" 'human-oracle
                       (lambda ()
                         (call-with-input-file human-response-path get-string-all))))

;;; --- run all three ---------------------------------------------------------

(define rt-model (build-session "model" model-adapter))
(define rt-fixture (build-session "fixture" fixture-adapter))
(define rt-human (build-session "human" human-adapter))

;;; --- assertions ------------------------------------------------------------

(for-each
 (lambda (runtime label)
   (match (state-entities (runtime-state runtime) 'work-request)
     [()
      (check (string->symbol (string-append label "-has-request"))
             'empty 'nonempty)]
     [(req . _)
      (check (string->symbol (string-append label "-completes"))
             (entity-state req) 'completed)]))
 (list rt-model rt-fixture rt-human)
 (list "model" "fixture" "human"))

(check 'same-kinds-model-fixture
       (kinds-touched rt-model) (kinds-touched rt-fixture))
(check 'same-kinds-model-human
       (kinds-touched rt-model) (kinds-touched rt-human))

(check 'protocol-shape-is-complete
       (kinds-touched rt-model)
       '(provider-attempt work-attempt workflow-cont))

(for-each
 (lambda (runtime label)
   (check (string->symbol (string-append label "-produced-answer"))
          (produced-answer? runtime) #t))
 (list rt-model rt-fixture rt-human)
 (list "model" "fixture" "human"))

(printf "PASS oracle-registry: ~d checks~n" checks)
