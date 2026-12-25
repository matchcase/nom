#! /usr/bin/env chez --program
(import (chezscheme) (nom base) (nom domain))

(define checks 0)

(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'domain-tests "check failed" label actual 'expected expected)))

(define (fs . values)
  values)

(define session
  (make-entity
   'session "session:test" 0 'active
   (fs
    '(workspace "workspace:test")
    '(init-artifact "artifact:init")
    '(lineage "lineage:main")
    '(policy "policy:default")
    '(budget "budget:session")
    '(route-revision 1))))

(define scope
  (make-entity
   'scope "scope:root" 0 'active
   (fs
    '(session "session:test")
    '(parent #f)
    '(reason #f))))

(check 'entity-is-internal-record (canonical-datum? session) #f)
(check
 'entity-wire-round-trip
 (entity->datum (datum->entity (entity->datum session)))
 (entity->datum session))

(define continuation
  (make-entity
   'workflow-cont "continuation:one" 0 'pending
   (fs
    '(attempt "work:one")
    '(on-success (verify "request:one"))
    '(on-failure (close "request:one" failed))
    '(on-cancel (close "request:one" cancelled))
    '(consumed-branch #f)
    '(consumed-by #f))))

(define work
  (make-entity
   'work-attempt "work:one" 0 'running
   (fs
    '(request "request:one")
    '(scope "scope:root")
    '(continuation "continuation:one")
    '(cell-kind coding)
    '(route "route:coding")
    '(context-policy "context:default")
    '(allocation (tokens 1000 cost-micros 100))
    '(lineage "lineage:main")
    '(world #f)
    '(environment "environment:root")
    '(waiting-await #f)
    '(pending-tools ())
    '(artifacts ())
    '(terminal-reason #f))))

(define state0 (make-empty-state "session:test"))
(define transition
  (make-transition
   '(accepted "command:one")
   `((entity-created ,session)
     (entity-created ,scope)
     (entity-created ,continuation)
     (entity-created ,work))
   (list
    (make-obligation-spec
     3
     'compile-provider-request
     '(work "work:one")))))
(define batch1
  (materialize-transition state0 "command:one" transition))
(define state1 (apply-batch state0 batch1))

(define first-event (car (batch-events batch1)))
(check 'event-is-internal-record (canonical-datum? first-event) #f)
(check
 'event-wire-round-trip
 (event->datum (datum->event (event->datum first-event)))
 (event->datum first-event))

(check 'head (state-head-sequence state1) 5)
(check 'ready-count (length (ready-obligations state1)) 1)
(check 'work-state
       (entity-state (state-entity state1 'work-attempt "work:one"))
       'running)

(define serialized (canonical-string (batch->datum batch1)))
(define replayed
  (replay-batches
   "session:test"
   (list (datum->batch (read-canonical serialized)))))

(check 'replay (canonical-state replayed) (canonical-state state1))

(define obligation (car (ready-obligations state1)))
(define consumed-transition
  (make-transition
   '(delivered)
   `((obligation-consumed ,(obligation-id obligation)))
   '()))
(define state2
  (apply-batch
   state1
   (materialize-transition
    state1
    "delivery:one"
    consumed-transition)))

(check 'consumed
       (obligation-state
        (state-obligation state2 (obligation-id obligation)))
       'consumed)

(define cancelled-work
  (entity-change-state
   work
   'cancelled
   'terminal-reason
   'scope-cancelled))
(check 'entity-revision (entity-revision cancelled-work) 1)

(guard
    [condition
     (else
      (set! checks (+ checks 1)))]
  (apply-batch state1 batch1)
  (error 'domain-tests "duplicate batch was accepted"))

;; A3 step 3 added `selection` to the closed route schema. A route datum
;; serialized before that step carries no such field; it must decode with the
;; pre-step default backfilled rather than being rejected by the closed schema.
(define pre-selection-route-datum
  '(entity
    route
    "route:pre-selection"
    0
    active
    ((adapter
      (provider-adapter
       "provider:fake" "provider:fake:v1" "deployment:local"
       "configuration:test"))
     (api-format "nom-canonical-v1")
     (context-policy
      (context-policy "context:default" 32768 1 2
                      (fold-limits 19000 10000 3000)))
     (endpoint-scope "endpoint:test")
     (model "model:test")
     (output-limit 4096)
     (pricing (pricing 1000000 100000 1250000 2000000 10))
     (provider "provider:fake")
     (split-policy (never))
     (superseded-by #f)
     (tools (read-file))
     (version 1)
     (work-kind coding))))
(check 'route-datum-backfills-selection
       (entity-field (datum->entity pre-selection-route-datum) 'selection)
       'selection-summarized)

(printf "PASS domain: ~d checks\n" checks)
