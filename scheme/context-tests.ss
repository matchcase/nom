#! /usr/bin/env chez --program
(import (chezscheme)
        (nom base)
        (nom artifact)
        (nom domain)
        (nom context)
        (nom policy))

(define checks 0)
(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'context-tests "check failed" label actual 'expected expected)))

(define (ref text)
  (make-artifact-ref
   (sha256-hex (string->utf8 text))
   (bytevector-length (string->utf8 text))
   "text/plain"))

(define (append-node state input-id node)
  (apply-batch
   state
   (materialize-transition
    state
    input-id
    (make-transition
     '(appended)
     (append-context-payloads
      state
      "lineage:main"
      node)
     '()))))

(define state0 (make-empty-state "session:context"))
(define node1
  (make-context-node
   "lineage:main" #f 'user-message (ref "one")
   '(principal "user:one") 'user '(user) '() 20
   '((protocol-closed #t)
     (closure-certificate (root))
     (batch "batch:one"))))
(define state1 (append-node state0 "input:one" node1))
(define node2
  (make-context-node
   "lineage:main" (entity-id node1) 'assistant-message (ref "two")
   '(provider-attempt "provider:one") 'model '(assistant) '() 20
   '((protocol-closed #t)
     (closure-certificate (root))
     (batch "batch:two"))))
(define state2 (append-node state1 "input:two" node2))
(define node3
  (make-context-node
   "lineage:main" (entity-id node2) 'user-message (ref "three")
   '(principal "user:one") 'user '(user) '() 20
   '((protocol-closed #t)
     (closure-certificate (root))
     (batch "batch:three"))))
(define state3 (append-node state2 "input:three" node3))

(check 'path
       (map entity-id
            (context-path
             state3
             "lineage:main"
             (state-context-head state3 "lineage:main")))
       (list (entity-id node1) (entity-id node2) (entity-id node3)))

(define limits (make-fold-limits 10000 1000 10000))
(define policy
  (make-context-policy "context:test" 1000 1 2 limits))
(check 'policy? (context-policy? policy) #t)
(check 'usable-input (context-policy-usable-input policy 100) 900)
(check 'fold-trigger (context-policy-fold-trigger policy 100) 450)
(define source
  (select-fold-source
   state3 "lineage:main"
   (state-context-head state3 "lineage:main")
   50 limits))
(check 'source? (fold-source? source) #t)
(check 'source-nodes (length (fold-source-nodes source)) 3)
(check 'source-node-order
       (fold-source-nodes source)
       (list (entity-id node1) (entity-id node2) (entity-id node3)))

;; A fold source is bounded by what the prompt will carry, not by the artifact
;; the node happens to cite. These three nodes are 3, 3 and 5 bytes of artifact
;; and 20 bytes of estimate each, so a 40-byte source bound admits two of them.
;; Sizing by the artifact would admit all three and hand the fold a source
;; five times the bound it was given.
(define tight-limits (make-fold-limits 40 1000 10000))
(define tight-source
  (select-fold-source
   state3 "lineage:main"
   (state-context-head state3 "lineage:main")
   50 tight-limits))
(check 'a-source-is-bounded-by-what-it-will-render
       (length (fold-source-nodes tight-source))
       2)

;; And bounded by that alone. There was a node count beside the byte bound,
;; and it cut the source at a fixed number of nodes however small they were --
;; which silently made the fold's two bounds a partition of the path's node
;; count as well as of its bytes. A partition needs its halves to sum past the
;; whole, bytes were sized so they did, and node counts were not sized at all:
;; the shipped pair was 32 and 16, and the first live session to build a
;; 71-node path could not fold again for the rest of its life. Two hundred
;; nodes of twenty bytes are four thousand bytes, well inside a ten-thousand
;; byte source bound, and nothing else may stop them being folded.
(define many-state
  (let loop ([state state3]
             [parent (state-context-head state3 "lineage:main")]
             [index 0])
    (if (= index 200)
        state
        (let ([node
               (make-context-node
                "lineage:main" parent 'assistant-message (ref "small")
                '(provider-attempt "provider:one") 'model '(assistant)
                '() 20
                `((protocol-closed #t)
                  (closure-certificate (root))
                  (batch ,(string-append "batch:small-"
                                         (number->string index)))))])
          (loop
           (append-node
            state
            (string-append "input:small-" (number->string index))
            node)
           (entity-id node)
           (+ index 1))))))
(check 'the-path-is-long-in-nodes-and-short-in-bytes
       (let ([path
              (context-path
               many-state "lineage:main"
               (state-context-head many-state "lineage:main"))])
         (list (length path) (apply + (map (lambda (node)
                                             (entity-field node 'token-estimate))
                                           path))))
       '(203 4060))
(check 'a-source-is-not-bounded-by-how-many-nodes-carry-those-bytes
       (length
        (fold-source-nodes
         (select-fold-source
          many-state "lineage:main"
          (state-context-head many-state "lineage:main")
          50 limits)))
       203)

;; The other half of that partition is gone with the thing it bounded. A fold
;; selected before those two hundred nodes arrived used to have to rebase every
;; one of them onto its summary, and their bytes -- not their number -- decided
;; whether that was affordable. A count bound here refused every fold of a live
;; session whose tail ran to 41 nodes and 93 kilobytes against bounds of 16
;; nodes and 152 kilobytes.
;;
;; Since step 5(c) activation appends instead of rebasing, so there is no tail
;; to be too large for anything. Both of these are valid now, and the second
;; one is the check that says so: a source whose tail overruns the old
;; tail-reserve allowance by 800 bytes is folded rather than refused.
(check 'a-tail-does-not-refuse-a-fold-by-how-many-nodes-carry-its-bytes
       (car (validate-fold-source many-state source))
       'valid)

(define narrow-source
  (select-fold-source
   state3 "lineage:main"
   (state-context-head state3 "lineage:main")
   50 (make-fold-limits 10000 1000 3999)))
(check 'a-tail-past-the-old-rebase-allowance-no-longer-refuses-it-either
       (car (validate-fold-source many-state narrow-source))
       'valid)
;; What bounds the tail now is that it is still there to be covered: uncovered
;; material counts toward pressure and the next fold takes it. The window
;; arithmetic `tail-reserve-bytes` feeds -- a summary plus the tail it must leave
;; room for, against the usable window -- moved to route admission, where
;; `policy-tests` checks it.

;; The remaining refusals, each pinned to its own clause so a regression in one
;; cannot hide behind another. The clauses run in a fixed order -- stale,
;; not-protocol-closed, digest, covered pins -- and each test disturbs exactly
;; one input of an otherwise valid source.
(define (with-source-field position value . maybe-source)
  (let ([base (if (null? maybe-source) source (car maybe-source))])
    (let loop ([rest base] [index 0])
      (if (= index position)
          (cons value (cdr rest))
          (cons (car rest) (loop (cdr rest) (+ index 1)))))))
(check 'a-tampered-source-digest-refuses-it
       (validate-fold-source
        many-state
        (with-source-field 7 "tampered"))
       '(invalid source-digest))
(check 'a-stale-covered-pin-digest-refuses-it
       (validate-fold-source
        many-state
        (with-source-field 8 "tampered"))
       '(invalid covered-pins-stale))

(define open-node
  (make-context-node
   "lineage:main" (entity-id node3) 'assistant-message (ref "open")
   '(provider-attempt "provider:one") 'model '(assistant) '() 20
   '((protocol-closed #f)
     (batch "batch:open"))))
(define open-state (append-node state3 "input:open" open-node))
;; The source is extended over the open node by hand -- selection only ever
;; runs through closed boundaries, which is exactly why validation must still
;; refuse this shape if something else ever produces it.
(define open-tail-source
  (let ([nodes
         (append
          (fold-source-nodes source)
          (list (entity-id open-node)))])
    (with-source-field
     6
     (entity-id open-node)
     (with-source-field 4 nodes))))
(check 'an-open-tail-refuses-the-fold
       (validate-fold-source open-state open-tail-source)
       '(invalid source-not-protocol-closed))

;; The third bound of the same family, and the one that could least be met.
;; Pins were capped at a count too, and a source over the cap was refused
;; `covered-pin-bound`. A pin targeting `(global)` is covered by every source
;; whatever it selects, so above the cap the answer was the same for every
;; possible fold and the session simply stopped folding -- not a bound the fold
;; could work within, a switch that turned it off. Two hundred global pins, well
;; past the shipped cap of 128, and a fold is still selected.
(define pinned-state
  (let loop ([state state3] [index 0])
    (if (= index 200)
        state
        (loop
         (apply-batch
          state
          (materialize-transition
           state
           (string-append "input:pin-" (number->string index))
           (make-transition
            '(pinned)
            (list
             `(entity-created
               ,(make-entity
                 'pin
                 (string-append "pin:" (number->string index))
                 0
                 'active
                 `((scope "scope:context")
                   (target (global))
                   (value-artifact ,(ref "pinned"))
                   (policy-revision 1)
                   (superseded-by #f)))))
            '())))
         (+ index 1)))))
(check 'every-one-of-those-pins-is-covered-by-any-source
       (length
        (filter
         (lambda (pin) (eq? (entity-state pin) 'active))
         (state-entities pinned-state 'pin)))
       200)
(check 'a-fold-is-not-refused-for-how-many-pins-it-carries
       (fold-source?
        (select-fold-source
         pinned-state "lineage:main"
         (state-context-head pinned-state "lineage:main")
         50 limits))
       #t)

(define activation
  (activate-fold
   state3
   source
   (ref "summary")
   "provider:fold"
   (artifact-ref-length (ref "summary"))))
(check 'activation-tag (car activation) 'activated)

;; Capturing a source before a fresh descendant arrives is what used to
;; exercise exact-path validation and ordered rebasing. Since step 5(c) it
;; exercises the opposite: nothing is rebased, the descendant stays where it
;; is, and the summary is appended at the head behind it.
(define tail-node
  (make-context-node
   "lineage:main" (entity-id node3) 'user-message (ref "four")
   '(principal "user:one") 'user '(user) '() 20
   '((protocol-closed #t)
     (closure-certificate (root))
     (batch "batch:four"))))
(define state-with-tail
  (append-node state3 "input:four" tail-node))
(define tail-activation
  (activate-fold
   state-with-tail
   source
   (ref "sum")
   "provider:fold:tail"
   (artifact-ref-length (ref "sum"))))
(check 'tail-activation-tag (car tail-activation) 'activated)
(define tail-activated-state
  (apply-batch
   state-with-tail
   (materialize-transition
    state-with-tail
    "input:fold:tail"
    (make-transition '(folded-tail) (list-ref tail-activation 3) '()))))
(define tail-path
  (context-path
   tail-activated-state
   "lineage:main"
   (state-context-head tail-activated-state "lineage:main")))
;; The stored lineage keeps every node it had and gains one. Under the rebase
;; this was `(summary user-message)` -- three source nodes off the path and the
;; descendant re-created on top of the summary, a copy per node.
(check 'append-order
       (map
        (lambda (node) (entity-field node 'segment-kind))
        tail-path)
       '(user-message assistant-message user-message user-message summary))
(check 'the-append-creates-exactly-one-node
       (length
        (filter
         (lambda (event) (eq? (car event) 'entity-created))
         (list-ref tail-activation 3)))
       1)
(check 'the-descendant-is-not-copied
       (entity-id (list-ref tail-path 3))
       (entity-id tail-node))
;; And the descendant is untouched rather than preserved by careful copying:
;; it is the same entity, still carrying the artifact it was appended with.
(check 'tail-keeps-its-artifact
       (entity-field (list-ref tail-path 3) 'artifact)
       (ref "four"))
;; What the prompt sees is the summary plus the one node it did not cover.
;; That is the whole substitution: the rebase moved nodes so the path would
;; read correctly, and the selection now reads a path that was never moved.
(check 'the-rendered-view-is-the-summary-and-what-it-did-not-cover
       (map (lambda (node) (entity-field node 'segment-kind))
            (selection-summarized
             #f tail-activated-state "lineage:main"
             (state-context-head tail-activated-state "lineage:main")
             #f))
       '(user-message summary))

;; CPS closure is owned by the completed request, not by global quiescence.
;; An unrelated cell may remain blocked on a user question without preventing
;; this request's closed context segment from folding.
(define sibling-request
  (make-entity
   'work-request
   "request:closed-sibling"
   0
   'completed
   `((scope "scope:closed-sibling")
     (origin test)
     (goal-artifact ,(ref "goal"))
     (verification #f)
     (budget-ceiling 100)
     (attempts ())
     (terminal-reason #f))))
(define unrelated-question
  (make-entity
   'question
   "question:still-open"
   0
   'open
   `((scope "scope:unrelated")
     (await "await:unrelated")
     (event "event:unrelated")
     (artifact ,(ref "question"))
     (response-event #f)
     (response-artifact #f)
     (reason #f))))
(define sibling-node
  (make-context-node
   "lineage:sibling"
   #f
   'verification
   (ref "closed")
   '(verification "verification:sibling")
   'verified-runtime
   '(tool)
   '()
   20
   `((protocol-closed #t)
     (closure-certificate
      (request
       "request:closed-sibling"
       "scope:closed-sibling"
       completed
       0
       ,(domain-hash 'nom.request-terminal.v1 #f))))))
(define sibling-state
  (apply-batch
   (make-empty-state "session:sibling")
   (materialize-transition
    (make-empty-state "session:sibling")
    "input:sibling"
    (make-transition
     '(sibling)
     `((entity-created ,sibling-request)
       (entity-created ,unrelated-question)
       ,@(append-context-payloads
          (make-empty-state "session:sibling")
          "lineage:sibling"
          sibling-node))
     '()))))
(check 'request-scoped-closure-with-unrelated-wait
       (fold-source?
        (select-fold-source
         sibling-state
         "lineage:sibling"
         (state-context-head sibling-state "lineage:sibling")
         10
         limits))
       #t)

;; Reductiveness is measured against what the source will render, not against
;; the artifacts it cites. These three nodes cite 11 bytes between them and
;; carry 60 bytes of estimate, so the boundary a candidate has to beat is 60.
(define non-reductive-summary
  (ref (make-string 60 #\r)))
(check
 'non-reductive-candidate-rejected
 (activate-fold
  state3
  source
  non-reductive-summary
  "provider:fold:oversized"
  (artifact-ref-length non-reductive-summary))
 '(invalid candidate-not-reductive 60 60))
;; And the same candidate one byte shorter is accepted, which the artifact
;; measure would have refused for being five times its 11-byte source.
(check 'a-candidate-is-reductive-against-what-it-replaces
       (car
        (activate-fold
         state3
         source
         (ref (make-string 59 #\r))
         "provider:fold:reductive"
         59))
       'activated)

(define activated-state
  (apply-batch
   state3
   (materialize-transition
    state3
    "input:fold"
    (make-transition '(folded) (list-ref activation 3) '()))))
(define summary
  (state-entity activated-state 'context-node (cadr activation)))
(check 'summary-kind (entity-field summary 'segment-kind) 'summary)
(check 'summary-head
       (state-context-head activated-state "lineage:main")
       (caddr activation))

;; Add two more stable summary layers and prove the same source selector chooses
;; summary nodes. This is gigafolding without a second operation.
(define summary2
  (make-context-node
   "lineage:main"
   (state-context-head activated-state "lineage:main")
   'summary
   (ref "summary-two")
   '(provider-attempt "provider:fold-two")
   'model-summary
   '(user)
   '()
   30
   '((protocol-closed #t)
     (closure-certificate (root)))))
(define state4 (append-node activated-state "input:summary-two" summary2))
(define summary3
  (make-context-node
   "lineage:main"
   (entity-id summary2)
   'summary
   (ref "summary-three")
   '(provider-attempt "provider:fold-three")
   'model-summary
   '(user)
   '()
   30
   '((protocol-closed #t)
     (closure-certificate (root)))))
(define state5 (append-node state4 "input:summary-three" summary3))
(define recursive-source
  (select-fold-source
   state5 "lineage:main"
   (state-context-head state5 "lineage:main")
   50 limits))
(check 'recursive-source (fold-source? recursive-source) #t)
(check 'recursive-inputs
       (for-all
        (lambda (id)
          (eq? (entity-field
                (state-entity state5 'context-node id)
                'segment-kind)
               'summary))
        (fold-source-nodes recursive-source))
       #t)

;; The selection seam (A3 step 1): compile-context-spec takes an optional
;; selection function defaulting to the full lineage. A custom selection is
;; honored.
(define selection-route-policy
  (make-context-policy "context:selection" 32768 1 2 limits))
(define provider-adapter
  '(provider-adapter
    "provider:fake"
    "provider:fake:v1"
    "deployment:local"
    "configuration:test"))
(define test-route
  (make-route
   "route:selection"
   'coding
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   selection-route-policy
   '(read-file)
   4096
   '(pricing 1000000 100000 1250000 2000000 10)
   '(never)
   1))
(define selection-head (state-context-head state3 "lineage:main"))
(check 'selection-default-full-path
       (length
        (list-ref
         (compile-context-spec
          #f state3 "lineage:main" selection-head "scope:root"
          test-route #f '())
         4))
       3)
(check 'selection-custom-honored
       (length
        (list-ref
         (compile-context-spec
          #f state3 "lineage:main" selection-head "scope:root"
          test-route #f '()
          (lambda (store state lineage head stimulus)
            (list (car (context-path state lineage head)))))
         4))
       1)
;; `selection-summarized` (the default) and `selection-full-history` must render
;; byte-identical node-views until step 5 deletes the fold pre-pass: both walk
;; the lineage exactly as the reducer left it.
(define full-history-route
  (make-route
   "route:selection-full"
   'coding
   "provider:fake"
   provider-adapter
   "endpoint:test"
   "model:test"
   "nom-canonical-v1"
   selection-route-policy
   '(read-file)
   4096
   '(pricing 1000000 100000 1250000 2000000 10)
   '(never)
   1
   'selection-full-history))
(check 'selection-summarized-equals-full-history
       (list-ref
        (compile-context-spec
         #f state3 "lineage:main" selection-head "scope:root"
         test-route #f '())
        4)
       (list-ref
        (compile-context-spec
         #f state3 "lineage:main" selection-head "scope:root"
         full-history-route #f '())
        4))

;; ---------------------------------------------------------------------------
;; `selection-summarized` is a real selection (A3 step 5, increment (a))
;;
;; It was an alias of `selection-full-history`. Stating it as its own function
;; is what makes the fold pre-pass deletable: afterwards, removing the pre-pass
;; changes one definition instead of changing what every route naming
;; `selection-summarized` means.
;;
;; The rule is "drop every non-summary node that precedes the newest summary
;; node; keep everything else", and the two checks below are the two halves of
;; why it is that and not the simpler thing.

(define (view-of state route)
  ;; Index 4 is the rendered node view: `(context-segment ID KIND ...)` datums,
  ;; not entities.
  (map cadr
       (list-ref
        (compile-context-spec
         #f state "lineage:main"
         (state-context-head state "lineage:main")
         "scope:root" route #f '())
        4)))

(define summarized-route test-route)   ; its selection defaults to summarized

;; Half one: the store keeps everything and the view keeps what no summary has
;; absorbed. Before step 5(c) these were the same list -- the rebase took a
;; covered node off the path, so the raw walk *was* the rendered view and
;; `selection-summarized` had nothing left to drop. That equality was the
;; property this file asserted, and (c) is where it stops holding: the two
;; selections have genuinely parted company on every folded lineage now, not
;; only on the shapes a one-shot effect would produce.
(check 'state5-keeps-every-node-it-ever-had
       (map (lambda (n) (entity-field n 'segment-kind))
            (context-path state5 "lineage:main"
                          (state-context-head state5 "lineage:main")))
       '(user-message assistant-message user-message summary summary summary))
(check 'state5-renders-as-three-stacked-summaries
       (map (lambda (n) (entity-field n 'segment-kind))
            (selection-summarized
             #f state5 "lineage:main"
             (state-context-head state5 "lineage:main") #f))
       '(summary summary summary))
(check 'full-history-and-summarized-have-parted-company
       (list (length (view-of state5 summarized-route))
             (length (view-of state5 full-history-route)))
       '(3 6))

;; The raw nodes are dropped from the view, not lost: they are the three
;; `summary` names in the first summary's provenance, and every one of them is
;; still an addressable entity in the store. That is the preservation claim
;; step 5 makes -- summaries were always derived indices -- and it is worth an
;; assertion because the rebase used to make it true by construction.
(check 'what-the-view-drops-is-still-in-the-store
       (map (lambda (id)
              (and (state-entity state5 'context-node id) #t))
            (entity-field summary 'provenance))
       '(#t #t #t))

;; ...and this is the check that PROMPT_PROJECTION.md §7 step 5's description
;; would fail. "Render the existing summary node and the post-summary tail"
;; keeps one node of the rendered three and discards two, and what it discards
;; is the compacted history of everything before them -- not recoverable as
;; history, because the raw nodes those summaries stood for are no longer
;; rendered by anything.
(check 'the-naive-rule-would-lose-two-summaries
       (let* ([view (selection-summarized
                     #f state5 "lineage:main"
                     (state-context-head state5 "lineage:main") #f)]
              [newest-summary-and-tail
               (let loop ([rest view] [best '()])
                 (cond
                  [(null? rest) best]
                  [(eq? (entity-field (car rest) 'segment-kind) 'summary)
                   (loop (cdr rest) rest)]
                  [else (loop (cdr rest) best)]))])
         (list (length newest-summary-and-tail) (length view)))
       '(1 3))

;; Half two: it is not an alias, and the rule reads recorded coverage rather
;; than position. This is the shape the one-shot summary effect produces once
;; the pre-pass is gone: the summary was generated over `node1` and `node2`,
;; `node3` arrived while it was generating, and it is appended at the head
;; rather than rebased into the middle. So a node the summary never read sits
;; *behind* it in the path.
(define mid-summary
  (make-context-node
   "lineage:main" (entity-id node3) 'summary (ref "mid-summary")
   '(provider-attempt "provider:fold-mid") 'model-summary '(user)
   (list (entity-id node1) (entity-id node2))
   30
   '((protocol-closed #t)
     (closure-certificate (root)))))
(define state-mid (append-node state3 "input:mid-summary" mid-summary))
(define after-summary
  (make-context-node
   "lineage:main" (entity-id mid-summary) 'user-message (ref "after")
   '(principal "user:one") 'user '(user) '() 20
   '((protocol-closed #t)
     (closure-certificate (root))
     (batch "batch:after"))))
(define state-after (append-node state-mid "input:after" after-summary))

(check 'the-append-at-head-lineage-has-an-uncovered-node-behind-the-summary
       (map (lambda (n) (entity-field n 'segment-kind))
            (context-path state-after "lineage:main"
                          (state-context-head state-after "lineage:main")))
       '(user-message assistant-message user-message summary user-message))
(check 'the-summary-covers-only-what-it-read
       (entity-field mid-summary 'provenance)
       (list (entity-id node1) (entity-id node2)))

;; The two nodes it absorbed are dropped; `node3`, which it never read, is
;; kept. Under the position rule this selection carried until step 5(b) --
;; "drop every non-summary node preceding the newest summary" -- `node3` is
;; dropped too, and nothing in the store can recover it, because no summary
;; ever stood for it. That is the regression the deletion would have shipped.
(check 'summarized-drops-what-a-summary-absorbed
       (view-of state-after summarized-route)
       (list (entity-id node3) (entity-id mid-summary)
             (entity-id after-summary)))
(check 'the-position-rule-would-have-dropped-an-unsummarized-node
       (let* ([path (context-path state-after "lineage:main"
                                  (state-context-head state-after "lineage:main"))]
              [newest (let loop ([rest path] [found #f])
                        (cond
                         [(null? rest) found]
                         [(eq? (entity-field (car rest) 'segment-kind) 'summary)
                          (loop (cdr rest) (car rest))]
                         [else (loop (cdr rest) found)]))]
              [position-rule
               (let loop ([rest path] [kept '()])
                 (cond
                  [(null? rest) (reverse kept)]
                  [(eq? (car rest) newest) (append (reverse kept) rest)]
                  [(eq? (entity-field (car rest) 'segment-kind) 'summary)
                   (loop (cdr rest) (cons (car rest) kept))]
                  [else (loop (cdr rest) kept)]))])
         (list (member (entity-id node3) (map entity-id position-rule))
               (length position-rule)))
       '(#f 2))
;; ...and full history keeps all five, so the two selections have genuinely
;; parted company. Without this the checks above would pass on an alias.
(check 'full-history-keeps-the-prefix
       (length (view-of state-after full-history-route))
       5)

;; --- cascade invalidation -------------------------------------------------
;;
;; Cascade filtering: a node authored by an attempt in a terminal-negative
;; state is stale and dropped from compiled views. The link is the tagged
;; `author' field, because provenance strings are bare digests live.

;; An empty-provenance node is never stale
(check 'empty-provenance-never-stale
       (let ((node (make-context-node
                    "lineage:main" #f 'user-message (ref "x")
                    '(principal "user:x") 'user '(user) '() 20
                    '((protocol-closed #t)))))
         (provenance-stale? many-state node))
       #f)

(define lost-provider-attempt
  (make-entity 'provider-attempt "provider:lost-x" 0 'lost
               `((scope "scope:x") (consumer-kind work-turn) (consumer-id "work:x")
                 (route "route:x") (adapter (provider-adapter "provider:a" "i:d" "e:p" "c:x"))
                 (model "m") (request-artifact (ref "r")) (context-head #f)
                 (prefix-key #f) (reservation #f) (next applied)
                 (start-obligation #f) (terminal-event #f) (outcome #f) (usage #f))))

(define healthy-provider-attempt
  (make-entity 'provider-attempt "provider:ok-x" 0 'completed
               `((scope "scope:x") (consumer-kind work-turn) (consumer-id "work:x")
                 (route "route:x") (adapter (provider-adapter "provider:a" "i:d" "e:p" "c:x"))
                 (model "m") (request-artifact (ref "r")) (context-head #f)
                 (prefix-key #f) (reservation #f) (next applied)
                 (start-obligation #f) (terminal-event #f) (outcome #f) (usage #f))))

;; A state carrying one lost and one completed attempt, added through the
;; same batch machinery every other test uses. The event shape is the
;; reducer's `(entity-created <entity>)'.
(define cascade-state
  (apply-batch many-state
               (materialize-transition
                many-state
                "input:cascade-attempts"
                (make-transition
                 '(cascade-fixtures)
                 (list `(entity-created ,lost-provider-attempt)
                       `(entity-created ,healthy-provider-attempt))
                 '()))))

(check 'node-by-lost-attempt-is-stale
       (provenance-stale?
        cascade-state
        (make-context-node
         "lineage:main" #f 'assistant-message (ref "a")
         `(provider-attempt "provider:lost-x") 'model '(assistant)
         '("provider:lost-x") 20 '((protocol-closed #t))))
       #t)

(check 'node-by-completed-attempt-is-fresh
       (provenance-stale?
        cascade-state
        (make-context-node
         "lineage:main" #f 'assistant-message (ref "a")
         `(provider-attempt "provider:ok-x") 'model '(assistant)
         '("provider:ok-x") 20 '((protocol-closed #t))))
       #f)

(check 'drop-stale-keeps-order-and-drops-only-stale
       (map (lambda (n) (entity-field n 'author))
            (drop-stale
             (list
              (make-context-node
               "lineage:main" #f 'assistant-message (ref "a1")
               `(provider-attempt "provider:lost-x") 'model '(assistant)
               '() 1 '())
              (make-context-node
               "lineage:main" #f 'assistant-message (ref "a2")
               `(provider-attempt "provider:ok-x") 'model '(assistant)
               '() 1 '()))
             cascade-state))
       (list `(provider-attempt "provider:ok-x")))

;; --- the assumption cascade ----------------------------------------------
;;
;; A node authored by a cell whose environment holds a retracted assumption is
;; stale, on the same `author' link the negative-attempt cascade uses: the
;; premise is the position, the author is the cell, the environment is the
;; join. research/ASSUMPTION-AUTHORITY.md section 4.

(define retracted-premise
  (make-entity 'assumption "assumption:retracted" 0 'retracted
               `((scope "scope:x")
                 (proposition ,(ref "the API is idempotent"))
                 (author "principal:local")
                 (reason ,(ref "it is not")))))

(define held-premise
  (make-entity 'assumption "assumption:held" 0 'held
               `((scope "scope:x")
                 (proposition ,(ref "the tree is clean"))
                 (author "principal:local")
                 (reason #f))))

(define (premised-cell work-id environment-id)
  (make-entity 'work-attempt work-id 0 'completed
               `((request "request:x")
                 (scope "scope:x")
                 (continuation "continuation:x")
                 (cell-kind coding)
                 (route "route:x")
                 (context-policy context-compiler-v1)
                 (allocation 1000)
                 (lineage "lineage:main")
                 (world #f)
                 (environment ,environment-id)
                 (waiting-await #f)
                 (pending-tools ())
                 (artifacts ())
                 (terminal-reason #f))))

(define (premised-environment id assumption-id)
  (make-entity 'environment id 0 'active
               `((parent #f) (assumptions (,assumption-id)))))

(define (premised-provider-attempt id work-id)
  (make-entity 'provider-attempt id 0 'completed
               `((scope "scope:x") (consumer-kind work-turn)
                 (consumer-id ,work-id)
                 (route "route:x")
                 (adapter (provider-adapter "provider:a" "i:d" "e:p" "c:x"))
                 (model "m") (request-artifact (ref "r")) (context-head #f)
                 (prefix-key #f) (reservation #f) (next applied)
                 (start-obligation #f) (terminal-event #f)
                 (outcome #f) (usage #f))))

(define (premised-effect-attempt id work-id)
  (make-entity 'effect-attempt id 0 'observed
               `((scope "scope:x") (work ,work-id) (proposal "proposal:x")
                 (authorization "authorization:x") (await "await:x")
                 (execution-digest "digest:x")
                 (adapter (effect-adapter "adapter:a" "i:d" "e:p" "c:x"))
                 (containment (containment-class process))
                 (footprint (footprint)) (preconditions ())
                 (start-obligation #f) (outcome (succeeded ,id))
                 (receipt #f) (reconciliation #f))))

(define (premised-join id parent-work-id)
  (make-entity 'join id 0 'released
               `((scope "scope:x") (parent-attempt ,parent-work-id)
                 (children ()) (context-head #f) (stimulus-artifact #f)
                 (outcomes ()) (on-release #f) (on-cancel #f)
                 (released-by #f))))

(define (fold-provider-attempt id)
  (make-entity 'provider-attempt id 0 'completed
               `((scope "scope:x") (consumer-kind fold-generation)
                 (consumer-id "fold-request:x")
                 (route "route:x")
                 (adapter (provider-adapter "provider:a" "i:d" "e:p" "c:x"))
                 (model "m") (request-artifact (ref "r")) (context-head #f)
                 (prefix-key #f) (reservation #f) (next applied)
                 (start-obligation #f) (terminal-event #f)
                 (outcome #f) (usage #f))))

(define assumption-cascade-state
  (apply-batch
   cascade-state
   (materialize-transition
    cascade-state
    "input:assumption-cascade"
    (make-transition
     '(assumption-cascade-fixtures)
     (list
      `(entity-created ,retracted-premise)
      `(entity-created ,held-premise)
      `(entity-created ,(premised-environment
                         "environment:retracted" "assumption:retracted"))
      `(entity-created ,(premised-environment
                         "environment:held" "assumption:held"))
      `(entity-created ,(premised-cell "work:retracted" "environment:retracted"))
      `(entity-created ,(premised-cell "work:held" "environment:held"))
      `(entity-created ,(premised-provider-attempt
                         "provider:retracted-x" "work:retracted"))
      `(entity-created ,(premised-provider-attempt
                         "provider:held-x" "work:held"))
      `(entity-created ,(premised-effect-attempt
                         "effect:retracted-x" "work:retracted"))
      `(entity-created ,(premised-join "join:retracted" "work:retracted"))
      `(entity-created ,(fold-provider-attempt "provider:fold-x")))
     '()))))

(check 'node-by-a-cell-under-a-retracted-premise-is-stale
       (provenance-stale?
        assumption-cascade-state
        (make-context-node
         "lineage:main" #f 'assistant-message (ref "a")
         `(provider-attempt "provider:retracted-x") 'model '(assistant)
         '("provider:retracted-x") 20 '((protocol-closed #t))))
       #t)

(check 'node-by-a-cell-under-a-held-premise-is-fresh
       (provenance-stale?
        assumption-cascade-state
        (make-context-node
         "lineage:main" #f 'assistant-message (ref "a")
         `(provider-attempt "provider:held-x") 'model '(assistant)
         '("provider:held-x") 20 '((protocol-closed #t))))
       #f)

;; The other author kinds: a tool result belongs to the cell in its `work'
;; field, and a join-return node belongs to the caller that opened the join.
(check 'node-by-an-effect-under-a-retracted-premise-is-stale
       (provenance-stale?
        assumption-cascade-state
        (make-context-node
         "lineage:main" #f 'tool-result (ref "t")
         `(effect-attempt "effect:retracted-x") 'tool '(tool)
         '("effect:retracted-x") 10 '((protocol-closed #t))))
       #t)

(check 'node-by-a-join-under-a-retracted-premise-is-stale
       (provenance-stale?
        assumption-cascade-state
        (make-context-node
         "lineage:main" #f 'tool-result (ref "j")
         `(join "join:retracted") 'tool '(tool)
         '() 10 '((protocol-closed #t))))
       #t)

;; A fold generation is not a cell; section 8 defers walking a summary's
;; provenance, so its node is not tainted by this rule.
(check 'node-by-a-fold-generation-is-not-tainted
       (provenance-stale?
        assumption-cascade-state
        (make-context-node
         "lineage:main" #f 'assistant-message (ref "f")
         `(provider-attempt "provider:fold-x") 'model '(assistant)
         '("provider:fold-x") 10 '((protocol-closed #t))))
       #f)

(check 'a-cell-under-a-retracted-premise-is-inconsistent
       (cell-inconsistency assumption-cascade-state "work:retracted")
       '("assumption:retracted" "environment:retracted"))

(check 'a-cell-under-a-held-premise-is-consistent
       (cell-inconsistency assumption-cascade-state "work:held")
       #f)


;; --- error mending --------------------------------------------------------
;;
;; A receipt whose outcome did not land on `succeeded' poisons the model's
;; reasoning over it, so the failed tool-result and the assistant reply that
;; follows it are dropped from compiled views. Classification reads the
;; OUTCOME, not the entity state: a reconciled effect settles in state
;; `reconciled' carrying a perfectly healthy `(succeeded ...)', and reading
;; the state dropped that receipt -- deleting real work from the prompt.
;;
;; This section exists because the predicate could be replaced with `#f'
;; outright and all thirty backbone suites plus `make smoke' stayed green.
;; The checks below run over real effect-attempt entities in each of the
;; three states that matter.

(define (effect-attempt-entity id state outcome)
  (make-entity 'effect-attempt id 0 state
               `((scope "scope:x") (work "work:x") (proposal "proposal:x")
                 (authorization "authorization:x") (await "await:x")
                 (execution-digest "digest:x")
                 (adapter (effect-adapter "adapter:a" "i:d" "e:p" "c:x"))
                 (containment (containment-class process))
                 (footprint (footprint)) (preconditions ())
                 (start-obligation #f) (outcome ,outcome)
                 (receipt #f) (reconciliation #f))))

;; The regression: reconciled is a terminal SUCCESS state, not an error.
(define reconciled-effect
  (effect-attempt-entity "effect:reconciled" 'reconciled
                         '(succeeded "effect:reconciled")))
(define observed-effect
  (effect-attempt-entity "effect:observed" 'observed
                         '(succeeded "effect:observed")))
(define failed-effect
  (effect-attempt-entity "effect:failed" 'observed
                         '(failed "effect:failed")))

(define mending-state
  (apply-batch cascade-state
               (materialize-transition
                cascade-state
                "input:mending-effects"
                (make-transition
                 '(mending-fixtures)
                 (list `(entity-created ,reconciled-effect)
                       `(entity-created ,observed-effect)
                       `(entity-created ,failed-effect))
                 '()))))

(define (tool-result-node label effect-id)
  (make-context-node
   "lineage:main" #f 'tool-result (ref label)
   `(effect-attempt ,effect-id) 'tool '(tool)
   '() 10 '((protocol-closed #t))))

(define (assistant-node label)
  (make-context-node
   "lineage:main" #f 'assistant-message (ref label)
   `(provider-attempt "provider:ok-x") 'model '(assistant)
   '() 10 '((protocol-closed #t))))

;; One lineage carrying all three outcomes in order: a healthy exchange, a
;; failed one whose reply is poisoned, and a reconciled success whose
;; receipt must survive.
(check 'mending-drops-only-the-failed-chain
       (map (lambda (node) (entity-field node 'artifact))
            (drop-error-chains
             (list (assistant-node "calls the tool")
                   (tool-result-node "failed receipt" "effect:failed")
                   (assistant-node "reasons about the failure")
                   (tool-result-node "reconciled receipt"
                                     "effect:reconciled")
                   (assistant-node "reasons about real work"))
             mending-state))
       (list (ref "calls the tool")
             (ref "reconciled receipt")
             (ref "reasons about real work")))

;; The same three classifications, one at a time, so a failure names which
;; state was misread rather than only that the walk came out wrong.
(define (kept-authors nodes)
  (map (lambda (node) (entity-field node 'author))
       (drop-error-chains nodes mending-state)))

(check 'a-reconciled-success-is-not-an-error
       (kept-authors (list (tool-result-node "r" "effect:reconciled")))
       '((effect-attempt "effect:reconciled")))

(check 'an-observed-success-is-not-an-error
       (kept-authors (list (tool-result-node "o" "effect:observed")))
       '((effect-attempt "effect:observed")))

(check 'a-failed-outcome-is-an-error
       (kept-authors (list (tool-result-node "f" "effect:failed")))
       '())

;; --- what a fold carries about files --------------------------------------
;;
;; A fold's file-operation lists come from the validated effect footprints of
;; the nodes it covers, and from the provenance of any summary node it covers
;; -- so the sets accumulate across folds without storing anything new.
;; research/FOLD-FILE-OPERATIONS.md.

(define (file-effect id reads writes)
  (make-entity 'effect-attempt id 0 'observed
               `((scope "scope:x") (work "work:x") (proposal "proposal:x")
                 (authorization "authorization:x") (await "await:x")
                 (execution-digest "digest:x")
                 (adapter (effect-adapter "adapter:a" "i:d" "e:p" "c:x"))
                 (containment (containment-class process))
                 (footprint
                  (footprint
                   (reads ,reads)
                   (writes ,writes)
                   (hosts ())
                   (repositories ())))
                 (preconditions ())
                 (start-obligation #f) (outcome (succeeded ,id))
                 (receipt #f) (reconciliation #f))))

(define (file-node id effect-id)
  (make-context-node
   "lineage:main" #f 'tool-result (ref "t") `(effect-attempt ,effect-id)
   'tool '(tool) '() 10 '((protocol-closed #t))))

(define read-effect (file-effect "effect:read" '("src/a.ts") '()))
(define write-effect (file-effect "effect:write" '() '("src/b.ts")))
(define both-effect (file-effect "effect:both" '("src/c.ts") '("src/c.ts")))
(define read-node (file-node "node:read" "effect:read"))
(define write-node (file-node "node:write" "effect:write"))
(define both-node (file-node "node:both" "effect:both"))

(define files-state
  (apply-batch
   state3
   (materialize-transition
    state3
    "input:fold-files"
    (make-transition
     '(fold-files)
     (list
      `(entity-created ,read-effect)
      `(entity-created ,write-effect)
      `(entity-created ,both-effect)
      `(entity-created ,read-node)
      `(entity-created ,write-node)
      `(entity-created ,both-node))
     '()))))

(define files-source
  (with-source-field
   4
   (list (entity-id read-node) (entity-id write-node) (entity-id both-node))))

(let-values ([(reads writes) (fold-source-file-lists files-state files-source)])
  (check 'a-read-effect-yields-its-path (and (member "src/a.ts" reads) #t) #t)
  (check 'a-write-effect-yields-its-path
         (and (member "src/b.ts" writes) #t)
         #t)
  (check 'a-path-both-read-and-written-counts-as-modified
         (list (member "src/c.ts" reads)
               (and (member "src/c.ts" writes) #t))
         (list #f #t)))

;; The summary node carries nothing itself; its provenance is what the
;; recursion walks, which is how a second fold keeps the first fold's files.
(define fold-summary-node
  (make-context-node
   "lineage:main" (entity-id node3) 'summary (ref "s")
   '(provider-attempt "provider:fold")
   'model-summary '(user)
   (list (entity-id read-node) (entity-id write-node)) 10
   '((protocol-closed #t))))
(define summary-state
  (append-node files-state "input:fold-summary" fold-summary-node))
(define summary-source
  (with-source-field 4 (list (entity-id fold-summary-node)) files-source))
(let-values ([(reads writes)
              (fold-source-file-lists summary-state summary-source)])
  (check 'a-folded-summary-carries-the-files-it-covered
         (list (and (member "src/a.ts" reads) #t)
               (and (member "src/b.ts" writes) #t))
         (list #t #t)))

;; A corrupt log can carry a summary whose provenance is not a list, or a
;; footprint whose reads/writes entry is not a list of paths. The extraction
;; returns nothing rather than raising, because it runs inside provider
;; decoding, where a raise is a malformed response.
(define malformed-summary
  (make-entity 'context-node "node:malformed-summary" 0 'committed
               `((lineage "lineage:main") (parent #f)
                 (segment-kind summary)
                 (artifact ,(ref "s"))
                 (author (provider-attempt "provider:fold"))
                 (trust model-summary) (roles (user))
                 (provenance 5) (token-estimate 10) (source ()))))
(define malformed-effect
  (make-entity 'effect-attempt "effect:malformed" 0 'observed
               `((scope "scope:x") (work "work:x") (proposal "proposal:x")
                 (authorization "authorization:x") (await "await:x")
                 (execution-digest "digest:x")
                 (adapter (effect-adapter "adapter:a" "i:d" "e:p" "c:x"))
                 (containment (containment-class process))
                 (footprint
                  (footprint
                   (reads "not-a-list")
                   (writes ())
                   (hosts ())
                   (repositories ())))
                 (preconditions ())
                 (start-obligation #f) (outcome (succeeded "effect:malformed"))
                 (receipt #f) (reconciliation #f))))
(define malformed-node (file-node "node:malformed" "effect:malformed"))
(define malformed-state
  (apply-batch
   files-state
   (materialize-transition
    files-state
    "input:malformed"
    (make-transition
     '(malformed)
     (list
      `(entity-created ,malformed-summary)
      `(entity-created ,malformed-effect)
      `(entity-created ,malformed-node))
     '()))))
(define (file-lists-of ids)
  (let-values ([(reads writes)
                (fold-source-file-lists
                 malformed-state (with-source-field 4 ids files-source))])
    (list reads writes)))
(check 'a-summary-whose-provenance-is-not-a-list-yields-nothing
       (file-lists-of (list (entity-id malformed-summary)))
       (list '() '()))
(check 'an-effect-whose-reads-entry-is-not-a-list-yields-nothing
       (file-lists-of (list (entity-id malformed-node)))
       (list '() '()))

(printf "PASS context: ~d checks\n" checks)
