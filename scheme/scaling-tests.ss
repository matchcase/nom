#!r6rs
(import (chezscheme)
        (nom base)
        (nom client)
        (nom context)
        (nom domain)
        (nom runtime)
        (nom store)
        (nom trajectory))

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'scaling-tests "check failed" name actual 'expected expected)))

(define (monotonic-ms)
  (let ([now (current-time 'time-monotonic)])
    (+ (* (time-second now) 1000)
       (quotient (time-nanosecond now) 1000000))))

(define-record-type scale-batch
  (fields start count))

(define (decode-scale-batch value)
  (match-tagged-list
   value
   [(insert-batch start count)
    (and
     (integer? start)
     (>= start 0)
     (integer? count)
     (positive? count)
     (make-scale-batch start count))]
   [else #f]))

(define arguments (command-line))
(define path (cadr arguments))
(define session-id "session:scaling")
(define total-entities 10000)
(define batch-size 250)

(define store (create-store path session-id))
(define shared-artifact
  (publish-artifact!
   store
   "text/plain; charset=utf-8"
   (string->utf8 "shared scaling payload")))

(define (scale-message ordinal)
  (make-entity
   'message
   (string-append "message:scale:" (number->string ordinal))
   0
   'committed
   `((scope "scope:scale")
     (role assistant)
     (channel development)
     (artifact ,shared-artifact)
     (context-node #f)
     (reply-to #f))))

;; One reducer over any entity maker: the fat stores below differ from this
;; one only in what they put in each event.
(define (batch-inserter entity-for)
  (lambda (state payload)
    (let ([batch (decode-scale-batch payload)])
      (ensure 'scaling-tests batch "invalid scaling batch" payload)
      (let ([start (scale-batch-start batch)]
            [count (scale-batch-count batch)])
        (make-transition
         `(inserted ,start ,count)
         (let loop ([offset 0] [events '()])
           (if (= offset count)
               (reverse events)
               (loop
                (+ offset 1)
                (cons
                 `(entity-created ,(entity-for (+ start offset)))
                 events))))
         '())))))

(define insert-batch (batch-inserter scale-message))

(define append-start (monotonic-ms))
(let loop ([start 0] [batch 0])
  (when (< start total-entities)
    (let* ([count (min batch-size (- total-entities start))]
           [submission
            (store-submit!
             store
             (string-append
              "input:scale:"
              (number->string batch))
             '(principal "principal:scale")
             1
             `(insert-batch ,start ,count)
             insert-batch)])
      (ensure 'scaling-tests
              (eq? (submission-status submission) 'accepted)
              "scaling batch was not accepted"
              start
              (submission-status submission))
      (loop (+ start count) (+ batch 1)))))
(define append-duration (- (monotonic-ms) append-start))

(check 'event-count
       (state-head-sequence (store-state store))
       total-entities)
(check 'entity-count
       (length (state-entities (store-state store) 'message))
       total-entities)
(check 'first-lookup
       (entity-id
        (state-entity
         (store-state store)
         'message
         "message:scale:0"))
       "message:scale:0")
(check 'middle-lookup
       (entity-id
        (state-entity
         (store-state store)
         'message
         "message:scale:5000"))
       "message:scale:5000")
(check 'last-lookup
       (entity-id
        (state-entity
         (store-state store)
         'message
         "message:scale:9999"))
       "message:scale:9999")
(check 'integrity-at-scale (store-verify! store) #t)

;; A client snapshot has to remain decodable no matter how long the session
;; ran. Every growing projection was serialized whole into one response bounded
;; by `canonical-byte-limit`, so crossing that bound did not degrade the view --
;; it made every later snapshot fail, permanently and identically, and a working
;; session became one no client could open. 10,000 events is where that
;; happened; it is where the bound is checked.
(define scale-runtime
  (make-runtime store '() (make-default-verifier) (lambda () 1000)))
(define scale-development (client-development scale-runtime))
(define scale-window (cadr (list-ref scale-development 2)))
(define scale-kept (length (list-ref scale-development 3)))

(check 'development-is-bounded
       (< (bytevector-length (canonical-bytes scale-development))
          (* 1024 1024))
       #t)
;; The bound has to have engaged, or the check above proves only that 10,000
;; entries happen to fit.
(check 'development-dropped-the-earliest
       (> (caddr (list-ref scale-development 2)) 0)
       #t)
(check 'development-window-counts-the-whole-section
       (+ scale-window (caddr (list-ref scale-development 2)))
       total-entities)
(check 'development-window-matches-what-was-sent
       scale-kept
       scale-window)
;; Truncation keeps the newest entries: an operator reads the end of a session,
;; and a decision is made on what just happened.
(check 'development-kept-the-newest
       (list-ref (car (reverse (list-ref scale-development 3))) 1)
       total-entities)

(define scale-snapshot (client-snapshot scale-runtime))
(check 'snapshot-is-bounded
       (< (bytevector-length (canonical-bytes scale-snapshot))
          (* 1024 1024))
       #t)

;; The event projection is the same class and was the one that got missed.
;; It mapped EVERY event in the store into one datum, so past the canonical
;; bounds `canonical-string' refused to render it and the CLI printed the
;; whole projection escaped inside `(error noncanonical-cli-result ...)`.
;; Observed on a 1114-event delegating run: 1,012,335 bytes against a 1 MiB
;; limit. The store was intact and every individual event was canonical --
;; only the unbounded wrapper was not.
(define scale-events (client-events scale-runtime 0))
(check 'events-are-canonical
       (canonical-datum? scale-events)
       #t)
(check 'events-are-bounded
       (< (bytevector-length (canonical-bytes scale-events))
          (* 1024 1024))
       #t)
;; ...and the bound must have ENGAGED, or the two checks above prove only
;; that 10,000 events happen to fit. A full page reports the cursor to
;; resume from; the last page reports #f.
(define (events-page datum)
  ;; Named for the same reason as `events-more' below.
  (list-ref datum 3))

(define (events-more datum)
  ;; `(events 1 CURSOR (...) (more X))`. Hand-counting index 4 into that is
  ;; the positional read this session added named readers to `context-spec`
  ;; and `fold-limits` to stop; one more field in the datum and the check
  ;; would silently read the wrong thing. Named once, here, until the client
  ;; exports a reader for it.
  (cadr (assq 'more (cdddr datum))))

(check 'events-page-and-report-their-cursor
       (let ([more (events-more scale-events)])
         (and (integer? more) (positive? more)))
       #t)
;; Paging reaches the end rather than looping: resuming from the reported
;; cursor eventually yields a page that says there is no more.
(check 'paging-terminates
       (let loop ([cursor 0] [pages 0])
         (cond
          [(> pages 200) #f]
          [else
           (let ([more
                  (events-more (client-events scale-runtime cursor))])
             (if more (loop more (+ pages 1)) #t))]))
       #t)

;; The count is not the bound that binds. Above, 256 tiny events fit a page
;; with room to spare and the count cap is what stopped it -- which is why the
;; count cap looked sufficient for a year. It is not: a page of 256 events
;; each carrying a provider report is past the canonical limit, and the
;; projection then renders as the escaped error string described above. Same
;; store shape, fat events.
(define byte-heavy-report (make-string 8192 #\x))
;; The other half of the budget, and the reason a byte budget alone is not
;; one. A list of small integers costs about two nodes a byte, so a page of
;; these is inside the byte limit and past the node limit -- the shape a
;; provider report takes when it is token ids or logprobs rather than prose.
(define node-heavy-report
  (let loop ([n 0] [acc '()])
    (if (= n 4096) acc (loop (+ n 1) (cons 1 acc)))))

(define (fat-usage-of report)
  (lambda (ordinal)
    (make-entity
     'usage
     (string-append "usage:fat:" (number->string ordinal))
     0
     'recorded
     `((provider-attempt "provider:fat")
       (prefix-key #f)
       (input-tokens 1)
       (cache-read-tokens 0)
       (cache-write-tokens 0)
       (output-tokens 1)
       (cost-micros 0)
       (latency-ms 1)
       (provider-report ,report)))))

(define (fat-store-of suffix report)
  (let ([store (create-store (string-append path suffix) "session:fat")]
        [insert (batch-inserter (fat-usage-of report))])
    (let loop ([start 0] [batch 0])
      (when (< start 300)
        (let ([submission
               (store-submit!
                store
                (string-append "input:fat:" (number->string batch))
                '(principal "principal:scale")
                1
                `(insert-batch ,start 50)
                insert)])
          (ensure 'scaling-tests
                  (eq? (submission-status submission) 'accepted)
                  "fat batch was not accepted"
                  start
                  (submission-status submission))
          (loop (+ start 50) (+ batch 1)))))
    store))

(define (fat-page-checks label store)
  (define (named suffix)
    (string->symbol (string-append label "-" suffix)))
  (let* ([runtime
          (make-runtime store '() (make-default-verifier) (lambda () 1000))]
         [events (client-events runtime 0)])
    (check (named "page-is-still-canonical")
           (canonical-datum? events)
           #t)
    ;; The size bound ENGAGED: fewer events came back than the count cap
    ;; would have allowed, and the page still reports where to resume.
    (check (named "page-stops-short-of-the-count-cap")
           (let ([kept (length (events-page events))])
             (and (positive? kept) (< kept client-events-window)))
           #t)
    (check (named "page-reports-its-cursor")
           (integer? (events-more events))
           #t)
    (check (named "paging-reaches-every-event")
           (let loop ([cursor 0] [seen 0] [pages 0])
             (cond
              [(> pages 400) #f]
              [else
               (let* ([page (client-events runtime cursor)]
                      [seen-now (+ seen (length (events-page page)))]
                      [more (events-more page)])
                 (if more
                     (loop more seen-now (+ pages 1))
                     (= seen-now
                        (state-head-sequence (store-state store)))))]))
           #t)))

;; `client-context` grows the same four ways and never shrinks: a frame's path
;; gains a node per turn, the frame listing a row per cell -- `fork` adds one
;; per invocation -- and pins and folds accumulate with the session. It was the
;; events defect in the sibling function, and unbounded it ends the same way:
;; past the canonical bound `nom context` prints the whole report escaped
;; inside an error string.
(define deep-lineage "lineage:deep")
(define (deep-node ordinal parent)
  (make-entity
   'context-node
   (string-append "node:deep:" (number->string ordinal))
   0
   'committed
   `((lineage ,deep-lineage)
     (parent ,parent)
     (segment-kind user-message)
     (artifact ,shared-artifact)
     (author (principal "principal:scale"))
     (trust user)
     (roles (user))
     (provenance ())
     (token-estimate 6)
     (source ((protocol-closed #t))))))

;; Nodes chained onto the frame's head, one compare-and-swap per node --
;; which is what `apply-event` validates a step at a time.
(define (insert-nodes state payload)
  (let ([batch (decode-scale-batch payload)])
    (ensure 'scaling-tests batch "invalid scaling batch" payload)
    (let ([start (scale-batch-start batch)]
          [count (scale-batch-count batch)])
      (make-transition
       `(inserted ,start ,count)
       (let loop ([offset 0]
                  [parent (state-context-head state deep-lineage)]
                  [events '()])
         (if (= offset count)
             (reverse events)
             (let ([node (deep-node (+ start offset) parent)])
               (loop
                (+ offset 1)
                (entity-id node)
                (cons
                 `(context-head-changed
                   ,deep-lineage ,parent ,(entity-id node))
                 (cons `(entity-created ,node) events))))))
       '()))))

;; `client-context` reports `(context uninitialized)` without a session, so
;; the store gets one. Only its `lineage` is read here; the rest satisfies the
;; closed schema.
(define (insert-session state payload)
  (make-transition
   '(session-created)
   `((entity-created
      ,(make-entity
        'session "session:deep" 0 'active
        `((workspace "/deep")
          (init-artifact ,shared-artifact)
          (lineage ,deep-lineage)
          (policy "policy:deep")
          (budget "budget:deep")
          (route-revision 1)))))
   '()))

(define deep-store
  (let ([store (create-store (string-append path ".deep") "session:deep")])
    ;; The nodes cite an artifact, and an event may not reference one this
    ;; store has never seen.
    (publish-artifact!
     store
     "text/plain; charset=utf-8"
     (string->utf8 "shared scaling payload"))
    (ensure 'scaling-tests
            (eq?
             (submission-status
              (store-submit!
               store "input:deep-session"
               '(principal "principal:scale") 1
               '(create-session) insert-session))
             'accepted)
            "deep session was not accepted")
    (let loop ([start 0] [batch 0])
      (when (< start 4000)
        (let ([submission
               (store-submit!
                store
                (string-append "input:deep:" (number->string batch))
                '(principal "principal:scale")
                1
                `(insert-batch ,start 200)
                insert-nodes)])
          (ensure 'scaling-tests
                  (eq? (submission-status submission) 'accepted)
                  "deep batch was not accepted"
                  start
                  (submission-status submission))
          (loop (+ start 200) (+ batch 1)))))
    store))
(define deep-runtime
  (make-runtime deep-store '() (make-default-verifier) (lambda () 1000)))
(define deep-context (client-context deep-runtime deep-lineage))
(define (context-section datum key)
  (let ([entry (assq key (cddr datum))])
    (list (cadr entry) (caddr entry))))

(check 'the-deep-frame-really-is-deep
       (length (context-path (store-state deep-store) deep-lineage
                             (state-context-head
                              (store-state deep-store) deep-lineage)))
       4000)
(check 'a-context-report-is-canonical
       (canonical-datum? deep-context)
       #t)
;; ...and the bound ENGAGED, or the check above proves only that 4,000 nodes
;; happen to fit.
(check 'a-deep-frames-path-is-bounded
       (let* ([section (context-section deep-context 'path)]
              [window (car section)]
              [kept (cadr section)])
         (list (= (cadr window) (length kept))
               (positive? (caddr window))
               (< (length kept) 4000)))
       '(#t #t #t))
;; Truncation keeps the newest nodes: an operator reads the end of a frame,
;; and a fork point is usually counted back from it.
(check 'and-keeps-the-newest
       (cadr (car (reverse (cadr (context-section deep-context 'path)))))
       "node:deep:3999")

;; The case a budget cannot fix: ONE event too large for any page. A
;; `provider-report' is bounded by `canonical-datum?' and by nothing tighter,
;; so a single event may legally cost nearly the whole budget -- and
;; `bounded-head' keeps one entry unconditionally, because a page of nothing
;; stalls the cursor. So the oversized event came back whole and put the page
;; over the limit: the same unrenderable projection, in the one shape the
;; count cap and the byte budget both let through.
(define enormous-store
  (let ([store (create-store (string-append path ".enormous") "session:big")]
        [report (make-string 1000000 #\x)])
    (let ([submission
           (store-submit!
            store
            "input:enormous"
            '(principal "principal:scale")
            1
            '(insert-batch 0 1)
            (batch-inserter (fat-usage-of report)))])
      (ensure 'scaling-tests
              (eq? (submission-status submission) 'accepted)
              "the store refused the enormous event -- this test needs an
               event that is legal and unpageable"
              (submission-status submission)))
    store))
(define enormous-runtime
  (make-runtime
   enormous-store '() (make-default-verifier) (lambda () 1000)))
(define enormous-events (client-events enormous-runtime 0))

;; Canonicity alone is not the check. At this size the oversized event and
;; the page wrapper together still land under `canonical-byte-limit', so the
;; page renders either way; the window where returning it whole actually
;; breaks the projection is a few hundred bytes wide at the very top of the
;; legal range, and a check aimed at it would be pinned to arithmetic that
;; moves. The property that holds at every size is the one the elision
;; enforces: no entry on a page costs more than a page.
(check 'no-entry-on-a-page-costs-more-than-a-page
       (for-all
        (lambda (entry)
          (let-values ([(nodes bytes) (canonical-cost entry)])
            (and nodes (<= bytes events-page-bound))))
        (events-page enormous-events))
       #t)
(check 'and-the-page-is-canonical
       (canonical-datum? enormous-events)
       #t)
;; Rendered as its own absence rather than dropped: a reader is told the
;; sequence to go look up and the size that disqualified it.
(check 'and-the-event-is-reported-rather-than-vanished
       (map car (events-page enormous-events))
       '(event-elided))
(check 'and-the-elision-names-the-sequence-it-stands-for
       (cadr (car (events-page enormous-events)))
       1)
;; And the cursor still advances, which is what a page of nothing would have
;; cost: paging past an unpageable event must terminate.
(check 'and-paging-past-it-terminates
       (events-more enormous-events)
       #f)

(fat-page-checks "byte-heavy" (fat-store-of ".fat-bytes" byte-heavy-report))
(fat-page-checks "node-heavy" (fat-store-of ".fat-nodes" node-heavy-report))


;; The outcome projection at session scale. `walk-events` was an association
;; list scanned linearly on every event, which is O(E^2): measured at
;; 1/4/13/47 ms over 250/500/1000/2000 nodes, a clean quadruple per doubling,
;; extrapolating past a second here. A projection that stops being readable on
;; long sessions is useless precisely where the outcome model is needed, so the
;; bound below is deliberately far under what the quadratic shape reaches and
;; far over what the balanced-tree walk costs.
(define trajectory-start (monotonic-ms))
(define scale-trajectory (trajectory-of (store-state store)))
(define trajectory-duration (- (monotonic-ms) trajectory-start))
(check 'trajectory-covers-every-message
       (length (trajectory-steps scale-trajectory))
       total-entities)
(check 'trajectory-is-in-causal-order
       (let loop ([rest (trajectory-steps scale-trajectory)] [previous 0])
         (cond
          [(null? rest) #t]
          [(<= (step-sequence (car rest)) previous) #f]
          [else (loop (cdr rest) (step-sequence (car rest)))]))
       #t)
(check 'trajectory-projection-is-not-quadratic
       (< trajectory-duration 400)
       #t)
;; The projection has to survive `emit` at this size, which is the whole reason
;; a page is bounded. Before the page bound, a datum this size crossed
;; `canonical-node-limit` and the CLI printed an error with the entire
;; projection escaped inside one string. Checking canonicality only on a
;; forty-step session pinned the property exactly where it holds trivially.
(check 'trajectory-page-is-canonical-at-scale
       (canonical-datum? (trajectory->datum scale-trajectory))
       #t)
(check 'trajectory-page-is-bounded-at-scale
       (< (bytevector-length
           (canonical-bytes (trajectory->datum scale-trajectory)))
          canonical-byte-limit)
       #t)
;; ...and it is genuinely a page rather than the whole session, so the bound is
;; doing work rather than happening to fit.
(check 'trajectory-pages-at-scale
       (let ([window (list-ref (trajectory->datum scale-trajectory) 4)])
         (and (< (caddr window) total-entities)
              (integer? (list-ref window 4))))
       #t)

(close-store! store)

(define replay-start (monotonic-ms))
(define reopened (open-store path session-id))
(define replay-duration (- (monotonic-ms) replay-start))
(check 'replay-event-count
       (state-head-sequence (store-state reopened))
       total-entities)
(check 'replay-entity-count
       (length (state-entities (store-state reopened) 'message))
       total-entities)
(check 'replay-last-lookup
       (entity-id
        (state-entity
         (store-state reopened)
         'message
         "message:scale:9999"))
       "message:scale:9999")
(close-store! reopened)

(printf
 "PASS scaling: ~d checks, ~d entities, append ~d ms, replay ~d ms, trajectory ~d ms\n"
 checks
 total-entities
 append-duration
 replay-duration
 trajectory-duration)
