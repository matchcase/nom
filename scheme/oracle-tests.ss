#! /usr/bin/env chez --program
;; The decision-cache oracle: A2's first inheritance. Because the provider
;; was a subsystem rather than an effect, an identical compiled request was
;; re-paid on the wire every time; this suite pins the adapter that serves
;; such requests from the record instead, with zero-cost usage evidence
;; citing the attempt whose decision it reuses.
(import (chezscheme)
        (nom base)
        (nom artifact)
        (nom domain)
        (nom oracle)
        (nom reducer)
        (nom provider))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'oracle-tests "check failed" label actual 'expected expected)))

(define cache-adapter
  (make-decision-cache-adapter
   "oracle:decision-cache"
   "oracle:decision-cache:v1"
   "deployment:local" #f #f))
(check 'adapter-identity-names-the-oracle
       (provider-adapter-id cache-adapter)
       "oracle:decision-cache")

;; -- fixtures: two attempts over one compiled request ----------------------
;;
;; Built through the ordinary entity-created path so the schema sees exactly
;; what a real session would have recorded.

(define request-ref
  (make-artifact-ref
   (sha256-hex (string->utf8 "compiled request"))
   (bytevector-length (string->utf8 "compiled request"))
   "text/plain"))
(define response-ref
  (make-artifact-ref
   (sha256-hex (string->utf8 "the model's answer"))
   (bytevector-length (string->utf8 "the model's answer"))
   "text/plain"))

(define (provider-entity id state . overrides)
  ;; Overrides replace their base entry rather than duplicating the field.
  (let* ([base
          (list '(scope "scope:root")
                '(consumer-kind work-turn)
                '(consumer-id "work:w")
                '(route "route:coding")
                (list 'adapter
                      '(provider-adapter
                        "provider:callback"
                        "provider:callback:v1"
                        "deployment:local"
                        "configuration:test"))
                '(model "model:test")
                (list 'request-artifact request-ref)
                '(context-head #f)
                '(prefix-key #f)
                '(reservation #f)
                '(next #f)
                '(outcome #f)
                '(usage #f)
                '(start-obligation #f)
                '(terminal-event #f))]
         [fields
          (fold-left
           (lambda (acc override)
             (cons
              override
              (filter
               (lambda (entry)
                 (not (eq? (car entry) (car override))))
               acc)))
           base
           overrides)])
    (make-entity 'provider-attempt id 0 state fields)))

(define prior
  (provider-entity
   "provider:prior" 'completed
   `(outcome (completed (answer "message:original" ,response-ref ())))))
(define current
  (provider-entity "provider:current" 'started))

(define (state-seeding . entities)
  (let ([empty (make-empty-state "session:oracle")])
    (apply-batch
     empty
     (materialize-transition
      empty
      "input:seed"
      (make-transition
       '(seeded)
       (map (lambda (e) `(entity-created ,e)) entities)
       '())))))

(define seeded-state (state-seeding prior current))

;; -- serving ----------------------------------------------------------------

(define served (serve-decision seeded-state current))
(define served-response (cadr (cadr served)))
(check 'a-hit-completes-from-the-record
       (car served) 'terminal)
(check 'and-the-outcome-is-completed
       (caadr served) 'completed)
(check 'the-answer-derives-its-message-id-from-the-current-attempt
       (cadr served-response)
       (derived-id 'message "provider:current"))
(check 'but-reuses-the-content-artifact
       (caddr served-response)
       response-ref)
(define served-usage (caddr served))
(check 'usage-is-zero-and-cites-its-origin
       (list-ref served-usage 7)
       '(decision-cache "provider:prior"))

;; -- exclusions and misses ---------------------------------------------------

;; An attempt cannot serve itself: the exclusion is by identity.
(define alone-state (state-seeding current))
(check 'an-attempt-cannot-serve-itself
       (serve-decision alone-state current)
       `(terminal
         (failed (decision-cache-miss))
         unknown))

;; A failed prior attempt decided nothing.
(define failed-prior
  (provider-entity
   "provider:failed" 'completed
   '(outcome (failed (adapter-error "boom")))))
(check 'a-failed-decision-is-not-served
       (serve-decision (state-seeding failed-prior current) current)
       `(terminal
         (failed (decision-cache-miss))
         unknown))

;; Same compiled bytes from a DIFFERENT adapter identity do not serve:
;; byte-equality implies interchangeability only within one identity, and
;; the receipt would otherwise lie about who answered.
(define foreign-adapter-prior
  (provider-entity
   "provider:foreign" 'completed
   (list 'adapter
         '(provider-adapter
           "provider:elsewhere" "provider:elsewhere:v1"
           "deployment:local" "configuration:test"))
   `(outcome
     (completed (answer "message:original" ,response-ref ())))))
(check 'a-cross-identity-hit-is-not-served
       (serve-decision (state-seeding foreign-adapter-prior current) current)
       `(terminal
         (failed (decision-cache-miss))
         unknown))

;; Different compiled bytes are a different decision.;; Different compiled bytes are a different decision.
(define other-request
  (provider-entity
   "provider:other" 'started
   `(request-artifact
     ,(make-artifact-ref
       (sha256-hex (string->utf8 "different request"))
       17
       "text/plain"))))
(check 'a-different-request-is-not-served
       (serve-decision (state-seeding prior other-request) other-request)
       `(terminal
         (failed (decision-cache-miss))
         unknown))

(printf "PASS oracle: ~d checks\n" checks)
