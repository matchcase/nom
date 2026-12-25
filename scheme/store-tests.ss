#! /usr/bin/env chez --program
(import (chezscheme)
        (nom base)
        (nom domain)
        (nom sqlite)
        (nom store))

(define checks 0)

(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'store-tests "check failed" label actual 'expected expected)))

(define arguments (cdr (command-line)))
(define path
  (if (null? arguments)
      (error 'store-tests "expected temporary database path")
      (car arguments)))

(define session-id "session:store-test")
(define store (create-store path session-id))
(define artifact
  (publish-artifact!
   store
   "text/plain; charset=utf-8"
   (string->utf8 "durable hello")))

(check 'artifact-exists (artifact-exists? store artifact) #t)
(check 'artifact-round-trip
       (utf8->string (read-artifact store artifact))
       "durable hello")

(define competing-writer-rejected?
  (guard
      [condition (else #t)]
    (let ([competing (open-store path session-id)])
      (close-store! competing)
      #f)))
(check 'exclusive-session-writer
       competing-writer-rejected?
       #t)

;; Rejected is not enough: it has to say what happened. A writer holds the
;; store under `locking_mode = EXCLUSIVE` with no busy timeout, so a read-only
;; `nom status` run during a drive fails here too -- and it used to fail with
;; the raw `SQLite operation failed ("PRAGMA journal_mode = WAL" 5 5 "database
;; is locked")`, while the write path answered the same contention with "session
;; is held by another nom writer". The check above passes for either message,
;; which is exactly why the leak survived.
(check 'contention-names-the-remedy
       (guard
           [condition
            (else
             (and (message-condition? condition)
                  (condition-message condition)))]
         (let ([competing (open-store path session-id)])
           (close-store! competing)
           'admitted))
       "store is held by another nom process; read it through nom serve")

(define future-path (string-append path ".future"))
(define future-database (sqlite-open future-path))
(sqlite-execute! future-database "PRAGMA user_version = 999")
(sqlite-close! future-database)
(check
 'future-schema-rejected
 (guard
     [condition (else #t)]
   (let ([future-store (open-store future-path session-id)])
     (close-store! future-store)
     #f))
 #t)

(define session
  (make-entity
   'session session-id 0 'active
   `((workspace "workspace:test")
     (init-artifact ,artifact)
     (lineage "lineage:main")
     (policy "policy:default")
     (budget "budget:session")
     (route-revision 1))))

(define (initialize state payload)
  (make-transition
   '(accepted initialized)
   `((entity-created ,session)
     (fact initialized ,payload))
   (list
    (make-obligation-spec
     0
     'close-scope
     '(scope "scope:none" test)))))

(define first
  (store-submit!
   store
   "input:init"
   '(principal "principal:local")
   1
   '(initialize)
   initialize))

(check 'accepted (submission-status first) 'accepted)
(check 'head (state-head-sequence (store-state store)) 3)
(check 'ready (length (ready-obligations (store-state store))) 1)

(define duplicate
  (store-submit!
   store
   "input:init"
   '(principal "principal:local")
   1
   '(initialize)
   (lambda (state payload)
     (error 'store-tests "duplicate called reducer"))))

(check 'duplicate (submission-status duplicate) 'duplicate)

(define conflict
  (store-submit!
   store
   "input:init"
   '(principal "principal:other")
   1
   '(initialize)
   initialize))

(check 'conflict
       (submission-status conflict)
       'idempotency-conflict)

(define before
  (store-submit/fault!
   store
   "input:before"
   '(principal "principal:local")
   1
   '(before)
   initialize
   'before-commit))

(check 'before-fault
       (submission-status before)
       'crashed-before-commit)
(check 'before-no-binding
       (store-input-binding store "input:before")
       #f)

(define after
  (store-submit/fault!
   store
   "input:after"
   '(principal "principal:local")
   1
   '(after)
   (lambda (state payload)
     (make-transition
      '(accepted after)
      `((fact after ,payload))
      '()))
   'after-commit))

(check 'after-fault
       (submission-status after)
       'crashed-after-commit)
(check 'after-binding
       (and (store-input-binding store "input:after") #t)
       #t)

(check 'verify (store-verify! store) #t)
(define canonical-before-close (canonical-state (store-state store)))
(close-store! store)

(define reopened (open-store path session-id))
(check 'reopen
       (canonical-state (store-state reopened))
       canonical-before-close)

(check 'rebuild (store-rebuild-outbox! reopened) #t)
(close-store! reopened)

(define (copy-test-database source destination)
  (let ([input
         (open-file-input-port
          source (file-options) 'block #f)]
        [output
         (open-file-output-port
          destination (file-options no-fail) 'block #f)])
    (dynamic-wind
        (lambda () (void))
        (lambda ()
          (let ([bytes (get-bytevector-all input)])
            (unless (eof-object? bytes)
              (put-bytevector output bytes))))
        (lambda ()
          (close-port input)
          (close-port output)))))

(define (corruption-rejected label suffix sql parameters)
  (let ([corrupt-path (string-append path suffix)])
    (copy-test-database path corrupt-path)
    (let ([database (sqlite-open corrupt-path)])
      (sqlite-execute! database sql parameters)
      (sqlite-close! database))
    (check
     label
     (guard
         [condition (else #t)]
       (let ([corrupt-store
              (open-store corrupt-path session-id)])
         (close-store! corrupt-store)
         #f))
     #t)))

(corruption-rejected
 'event-id-column-corruption-rejected
 ".event-id"
 "UPDATE nom_events SET event_id = ? WHERE sequence = 1"
 '("event:tampered"))
(corruption-rejected
 'event-digest-column-corruption-rejected
 ".event-digest"
 "UPDATE nom_events SET digest = ? WHERE sequence = 1"
 '("0000000000000000000000000000000000000000000000000000000000000000"))
(corruption-rejected
 'event-batch-column-corruption-rejected
 ".event-batch"
 "UPDATE nom_events SET batch_id = ? WHERE sequence = 1"
 '("session:store-test:b999"))
(corruption-rejected
 'input-digest-corruption-rejected
 ".input-digest"
 "UPDATE nom_inputs SET input_digest = ? WHERE input_id = ?"
 '("0000000000000000000000000000000000000000000000000000000000000000"
   "input:init"))
(corruption-rejected
 'input-payload-corruption-rejected
 ".input-payload"
 "UPDATE nom_inputs SET payload = ? WHERE input_id = ?"
 '("(tampered)" "input:init"))
(corruption-rejected
 'batch-result-corruption-rejected
 ".batch-result"
 "UPDATE nom_batches SET result = ? WHERE input_id = ?"
 '("(tampered)" "input:init"))
(corruption-rejected
 'oversized-event-datum-rejected-before-replay
 ".oversized-event"
 "UPDATE nom_events SET datum = ? WHERE sequence = 1"
 (list (make-string (+ (* 1024 1024) 1) #\x)))

(define corrupt-database (sqlite-open path))
(sqlite-execute!
 corrupt-database
 "UPDATE nom_artifacts SET bytes = ? WHERE digest = ?"
 (list
  (string->utf8 "corrupt hello")
  (artifact-ref-digest artifact)))
(sqlite-close! corrupt-database)
(check
 'referenced-artifact-corruption-rejected
 (guard
     [condition (else #t)]
   (let ([corrupt-store (open-store path session-id)])
     (close-store! corrupt-store)
     #f))
 #t)

(printf "PASS store: ~d checks\n" checks)
