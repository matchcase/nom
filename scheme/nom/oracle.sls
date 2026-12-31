(library (nom oracle)
  (export make-decision-cache-adapter
          lookup-cached-decision
          serve-decision)
  (import (chezscheme)
          (nom base)
          (nom artifact)
          (nom domain)
          (nom provider)
          (nom reducer))

  ;; Decision-cache oracle adapter. Because the provider is modeled as a
  ;; subsystem rather than an effect, it never inherited caching by request
  ;; digest -- every decision re-pays its wire cost even when an identical
  ;; compiled request was already answered inside this store. This oracle
  ;; is the missing adapter: a route may name it as its provider, and then
  ;; a prepared attempt whose exact compiled-request artifact was answered
  ;; before completes from the record instead of the wire.
  ;;
  ;; The substitution is an adapter choice, which is the point. Nothing in
  ;; the state machine changes; the receipt names the oracle through the
  ;; adapter identity, and the usage record names what was served through
  ;; its provider-report tag -- zero tokens, zero cost, because nothing was
  ;; billed and pretending otherwise would be the ledger lying.
  ;;
  ;; Where hits come from: identical full-request bytes recur whenever a
  ;; session is re-driven from a stored prefix -- retries after failure,
  ;; counterfactual replay, batch runs sharing a stimulus. Live sessions
  ;; move their context head every turn, so recurrence there is rare;
  ;; this slice carries the mechanism the replay organ will exercise.

  ;; The prior completed attempt whose compiled request equals this one, or
  ;; #f. Only decisions whose outcome can be served without inventing
  ;; identity qualify: answers and tool calls have their ids re-derived
  ;; from the current attempt (the reducer derives entity ids from these
  ;; payloads, so replaying the original's ids would collide); fold
  ;; candidates carry no ids and replay verbatim. Batch tools and questions
  ;; stay uncached in v1. Shapes are matched exactly at this boundary --
  ;; outcomes are durable replay data, and a malformed record must be
  ;; refused, never crashed into.
  ;; Field positions the rebuild does not need are still bound, because
  ;; match-tagged-list has no wildcard; each gets a descriptive throwaway.
  (define (servable-response? response)
    (match-tagged-list response
                       [(answer ignored-id ignored-artifact ignored-attachments) #t]
                       [(tool ignored-id ignored-name ignored-ordinal ignored-raw ignored-args) #t]
                       [(fold-candidate ignored-summary ignored-estimate) #t]
                       [else #f]))

  (define (rebuild-response response current-provider-id)
    (match-tagged-list response
                       [(answer _ artifact attachments)
                        `(answer
                          ,(derived-id 'message current-provider-id)
                          ,artifact
                          ,attachments)]
                       [(tool _ tool-name ordinal raw arguments)
                        `(tool
                          ,(derived-id 'proposal current-provider-id)
                          ,tool-name
                          ,ordinal
                          ,raw
                          ,arguments)]
                       [else response]))

  (define (completed-decision outcome)
    (match-tagged-list outcome
                       [(completed response)
                        (and (servable-response? response) response)]
                       [else #f]))

  (define (lookup-cached-decision state provider)
    (let ([request-artifact (entity-field provider 'request-artifact)])
      (let loop ([attempts (state-entities state 'provider-attempt)]
                 [found #f])
        (cond
         [(null? attempts) found]
         [else
          (let* ([candidate (car attempts)]
                 [same-request
                  (and
                   (not (string=?
                         (entity-id candidate)
                         (entity-id provider)))
                   ;; Byte-equality of compiled requests implies
                   ;; interchangeability only within one adapter
                   ;; identity: the identity binds implementation,
                   ;; deployment and configuration, which is what the
                   ;; receipt cites. Cross-identity serving would make
                   ;; a receipt lie about who answered.
                   (equal?
                    (entity-field candidate 'adapter)
                    (entity-field provider 'adapter))
                   (eq? (entity-state candidate) 'completed)
                   (equal?
                    (entity-field candidate 'request-artifact)
                    request-artifact)
                   (let ([outcome
                          (entity-field candidate 'outcome)])
                     (let ([response (completed-decision outcome)])
                       (and response
                            (cons candidate response)))))])
            (loop
             (cdr attempts)
             (or same-request found)))]))))

  ;; The oracle's whole decision, pure and testable: a terminal execution
  ;; action naming what served this attempt -- the record, or nothing. A miss
  ;; is a failed attempt whose usage is `unknown', matching every other
  ;; adapter failure: the reservation closes as unsettled exposure rather
  ;; than settling at zero through a usage record for work that never ran.
  (define (serve-decision state provider)
    (let ([hit (lookup-cached-decision state provider)])
      (if (not hit)
          `(terminal
            (failed (decision-cache-miss))
            unknown)
          (let* ([prior (car hit)]
                 [origin (entity-id prior)]
                 [response
                  (rebuild-response (cdr hit) (entity-id provider))])
            `(terminal
              (completed ,response)
              (usage
               0 0 0 0 0 0
               (decision-cache ,origin)))))))

  (define (make-decision-cache-adapter id implementation deployment
                                       tenant region)
    (validate-adapter-registration
     'make-decision-cache-adapter id implementation deployment
     tenant region)
    (make-provider-adapter
     id implementation deployment tenant region
     (configuration-id 'decision-cache `(,tenant ,region))
     'decision-cache
     '()
     (lambda (store state provider request-bytes cancellation?)
       (if (cancellation?)
           (make-provider-execution
            (entity-field provider 'adapter)
            '(terminal
              (cancelled before-oracle-invocation)
              unknown))
           (make-provider-execution
            (entity-field provider 'adapter)
            (serve-decision state provider))))))
  )
