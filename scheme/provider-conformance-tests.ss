#!r6rs
(import (chezscheme)
        (nom artifact)
        (nom base)
        (nom context)
        (nom domain)
        (nom json)
        (nom policy)
        (nom provider)
        (nom runtime)
        (nom store))

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'provider-conformance-tests "check failed" name actual 'expected expected)))

(define (rejects? thunk)
  (guard [condition (else #t)]
    (thunk)
    #f))

(define (contains? haystack needle)
  (let ([limit (- (string-length haystack) (string-length needle))])
    (let loop ([index 0])
      (and
       (<= index limit)
       (or
        (string=?
         (substring
          haystack index (+ index (string-length needle)))
         needle)
        (loop (+ index 1)))))))

(define (jobject . members)
  (make-json-object members))

(define (jarray . values)
  (make-json-array values))

(define (json-text value)
  (utf8->string (json-write-bytes value)))

(define (answer-response text . maybe-usage)
  (json-text
   (apply
    jobject
    (append
     (list
      (list
       "choices"
       (jarray
        (jobject
         (list
          "message"
          (jobject
           (list "role" "assistant")
           (list "content" text)))))))
     (if (null? maybe-usage)
         '()
         (list (list "usage" (car maybe-usage))))))))

(define (function-call id name arguments)
  (jobject
   (list "id" id)
   (list "type" "function")
   (list
    "function"
    (jobject
     (list "name" name)
     (list "arguments" (json-text arguments))))))

(define (tool-response calls usage)
  (json-text
   (jobject
    (list
     "choices"
     (jarray
      (jobject
       (list
        "message"
        (jobject
         (list "role" "assistant")
         (list "content" json-null)
         (list "tool_calls" (make-json-array calls)))))))
    (list "usage" usage))))

(define openai-usage
  (jobject
   (list "prompt_tokens" 10)
   (list "completion_tokens" 5)
   (list
    "prompt_tokens_details"
    (jobject (list "cached_tokens" 2)))))

(define deepseek-usage
  (jobject
   (list "prompt_tokens" 10)
   (list "completion_tokens" 5)
   (list "prompt_cache_hit_tokens" 2)
   (list "prompt_cache_miss_tokens" 8)))

(define contradictory-usage
  (jobject
   (list "prompt_tokens" 10)
   (list "completion_tokens" 5)
   (list
    "prompt_tokens_details"
    (jobject (list "cached_tokens" 2)))
   (list "prompt_cache_hit_tokens" 3)
   (list "prompt_cache_miss_tokens" 8)))

(define partial-usage
  (jobject
   (list "prompt_tokens" 10)))

;; A token count no request can have produced. Nothing downstream distinguishes
;; it from a real one: `route-usage-cost` multiplies it by the route's rate and
;; the product settles against the session ceiling, which is permanent once
;; crossed. One response would therefore end the session. The count is out of
;; range, so the charge is unknown -- the same treatment as a missing count,
;; which the cases below already pin.
(define absurd-usage
  (jobject
   (list "prompt_tokens" 1000000000000)
   (list "completion_tokens" 5)
   (list
    "prompt_tokens_details"
    (jobject (list "cached_tokens" 2)))))

;; Observed from OpenCode Go's GLM-5.2 endpoint on 2026-07-28. Some successful
;; turns reported complete totals but null cache details. The provider's
;; self-reported cost string is not accounting authority, so a nonzero local
;; cache-read rate keeps this charge unknown.
(define glm-null-cache-usage
  (jobject
   (list "prompt_tokens" 10)
   (list "completion_tokens" 5)
   (list "prompt_tokens_details" json-null)
   (list "cost" "0")))

(define pricing
  '(pricing 1000000 100000 500000 2000000 10))

(define context-policy
  (make-context-policy
   "context:provider-conformance"
   131072
   1
   8
   (make-fold-limits 100000 10000 62432)))

(define arguments (command-line))
(define root (cadr arguments))
(mkdir root)

(define (terminal-request? state request-id)
  (let ([request
         (state-entity state 'work-request request-id)])
    (and
     request
     (memq
      (entity-state request)
      '(completed failed cancelled)))))

(define (drive-to-terminal runtime request-id)
  (let loop ([remaining 200])
    (let ([state (runtime-state runtime)])
      (cond
       [(terminal-request? state request-id) state]
       [(zero? remaining)
        (error
         'provider-conformance-tests
         "case did not terminate"
         request-id
         (runtime-blockers runtime))]
       [else
        (runtime-drive-until-blocked! runtime 200)
        (runtime-wait! runtime 100)
        (loop (- remaining 1))]))))

(define (drain-to-quiescence runtime)
  (let loop ([remaining 200])
    (cond
     [(zero? remaining)
      (error
       'provider-conformance-tests
       "runtime did not become quiescent"
       (runtime-blockers runtime))]
     [(runtime-wait! runtime 100)
      (runtime-drive-until-blocked! runtime 200)
      (loop (- remaining 1))]
     [else (runtime-state runtime)])))

(define (run-case name entries response-maximum live-action inspect)
  (let* ([directory (string-append root "/" name)]
         [_directory (mkdir directory)]
         [database (string-append directory "/session.sqlite3")]
         [workspace (string-append directory "/workspace")]
         [_workspace (mkdir workspace)]
         [session-id (string-append "session:" name)]
         [provider-id (string-append "provider:" name)]
         [route-id (string-append "route:" name)]
         [budget-id (string-append "budget:" name)]
         [request-id (string-append "request:" name)]
         [adapter
          (make-adversarial-openai-provider-adapter
           provider-id entries response-maximum)]
         [store (create-store database session-id)]
         [runtime (make-runtime store (list adapter))]
         [route
          (make-route
           route-id
           'coding
           provider-id
           (provider-adapter-identity adapter)
           "endpoint:adversarial"
           "model:adversarial"
           "openai-chat-v1"
           context-policy
           '(read-file write-file)
           1024
           pricing
           '(never)
           1)]
         [init
          (runtime-publish-text!
           runtime
           "Adversarial provider conformance fixture.")])
    (runtime-submit!
     runtime
     (string-append "input:" name ":initialize")
     `(initialize
       ,workspace
       ,init
       ,(make-default-policy)
       (,route)
       ,(make-budget budget-id 10000000 'usd-micros)
       ,(string-append "lineage:" name)
       ,(string-append "scope:" name)))
    (let ([user
           (runtime-publish-text!
            runtime
            "Exercise the configured provider boundary.")])
      (runtime-submit!
       runtime
       (string-append "input:" name ":message")
       `(send-message
         ,(string-append "scope:" name)
         ,(string-append "message:" name)
         ,user
         ,request-id
         ,(string-append "work:" name)
         ,(string-append "continuation:" name)
         ,(string-append "provider-attempt:" name)
         coding
         (verification-contract none)
         1000000
         500000
         10)))
    (check
     (string->symbol (string-append name "-compile"))
     (car (runtime-drive-one! runtime))
     'progress)
    (check
     (string->symbol (string-append name "-start"))
     (car (runtime-drive-one! runtime))
     'started)
    (when live-action
      (check
       (string->symbol (string-append name "-live"))
       (and
        (pair? (runtime-live-operations runtime))
        (runtime-wait! runtime 0))
       #t)
      (when (eq? live-action 'cancel)
        (runtime-submit!
         runtime
         (string-append "input:" name ":cancel")
         `(cancel-scope
           ,(string-append "scope:" name)
           "conformance cancellation"))))
    (let* ([_terminal (drive-to-terminal runtime request-id)]
           [state (drain-to-quiescence runtime)]
           [result (inspect store runtime state request-id budget-id)])
      (runtime-close! runtime)
      result)))

(define (request-state state request-id)
  (entity-state
   (state-entity state 'work-request request-id)))

(define (budget-unsettled state budget-id)
  (entity-field
   (state-entity state 'budget budget-id)
   'unsettled))

(define (provider-outcomes state)
  (map
   (lambda (provider)
     (entity-field provider 'outcome))
   (state-entities state 'provider-attempt)))

(check
 'invalid-adversarial-scenario-rejected
 (rejects?
  (lambda ()
    (make-adversarial-openai-provider-adapter
     "provider:invalid-adversarial"
     '((http -1 200 0 "{}"))
     1024)))
 #t)

;; A long real delay makes the live-worker observation deterministic. The case
;; cancels immediately after observing it, proving that the delay is not a
;; blocking sleep and avoiding a slow suite.
(run-case
 "delayed-cancellation"
 `((http 10000 200 75 ,(answer-response "too late" openai-usage)))
 1048576
 'cancel
 (lambda (store runtime state request-id budget-id)
   (check 'delayed-provider-cancelled
          (request-state state request-id)
          'cancelled)
   (check 'delayed-provider-not-live
          (runtime-live-operations runtime)
          '())))

(run-case
 "openai-usage"
 `((for
    "provider-attempt:openai-usage"
    (http 0 200 75 ,(answer-response "openai" openai-usage))))
 1048576
 #f
 (lambda (store runtime state request-id budget-id)
   (check 'openai-usage-completed
          (request-state state request-id)
          'completed)
   (check 'openai-usage-settled
          (budget-unsettled state budget-id)
          0)
   (let ([usage (car (state-entities state 'usage))])
     (check 'openai-cache-read
            (entity-field usage 'cache-read-tokens)
            2)
     (check 'openai-cache-write
            (entity-field usage 'cache-write-tokens)
            0))))

;; A provider may ignore parallel_tool_calls:false and may even repeat its own
;; opaque call ID. Nom derives distinct internal proposal IDs from the response
;; artifact plus call index and drains both calls through one await at a time.
(define duplicate-call-body
  (tool-response
   (list
    (function-call
     "vendor-duplicate"
     "read_file"
     (jobject
      (list "path" "missing-a.rs")
      (list "max_bytes" 4096)))
    (function-call
     "vendor-duplicate"
     "read_file"
     (jobject
      (list "path" "missing-b.rs")
      (list "max_bytes" 4096))))
   openai-usage))
(run-case
 "parallel-tools"
 `((http 0 200 1 ,duplicate-call-body)
   (http 0 200 1 ,(answer-response "both calls observed" openai-usage)))
 1048576
 #f
 (lambda (store runtime state request-id budget-id)
   (check 'parallel-tools-completed
          (request-state state request-id)
          'completed)
   (let ([proposals (state-entities state 'proposal)])
     (check 'parallel-tool-count (length proposals) 2)
     (check 'parallel-tool-internal-ids-distinct
            (not
             (string=?
              (entity-id (car proposals))
              (entity-id (cadr proposals))))
            #t))))

;; How many calls a turn may make is not the provider's choice, though. Only a
;; turn ending closes a protocol boundary, so the calls of one turn are the
;; distance between two consecutive fold split points, and a turn wider than
;; the fold bounds can absorb leaves a history that cannot be split anywhere --
;; which is how a live session ended up with a fold it could never take.
;; `route-turn-call-limit` is that number and everything else is sized around
;; it; this route admits two.
;;
;; The third call is dropped rather than the response refused, and the
;; assistant turn the model is shown again is projected to the calls that were
;; answered. A recorded turn that advertises a call with no result is an
;; invalid message sequence, so dropping and projecting have to happen
;; together. The dropped work is not lost -- it is still there to ask for next
;; turn.
(define overlong-turn-body
  (tool-response
   (list
    (function-call
     "call-1"
     "read_file"
     (jobject
      (list "path" "first.rs")
      (list "max_bytes" 4096)))
    (function-call
     "call-2"
     "read_file"
     (jobject
      (list "path" "second.rs")
      (list "max_bytes" 4096)))
    (function-call
     "call-3"
     "read_file"
     (jobject
      (list "path" "third.rs")
      (list "max_bytes" 4096))))
   openai-usage))
(run-case
 "overlong-turn"
 `((http 0 200 1 ,overlong-turn-body)
   (http 0 200 1 ,(answer-response "two calls observed" openai-usage)))
 1048576
 #f
 (lambda (store runtime state request-id budget-id)
   (let ([proposals (state-entities state 'proposal)])
     (check 'a-turn-takes-only-the-calls-its-route-can-fold
            (length proposals)
            2)
     (check 'and-takes-them-in-the-order-they-were-asked-for
            (list-sort
             string<?
             (map
              (lambda (proposal)
                (cadr (assq 'path (entity-field proposal 'args))))
              proposals))
            '("first.rs" "second.rs")))
   (let ([turns
          (apply
           string-append
           (map
            (lambda (node)
              (utf8->string
               (read-artifact
                store
                (entity-field node 'artifact))))
            (filter
             (lambda (node)
               (eq?
                (entity-field node 'segment-kind)
                'assistant-message))
             (state-entities state 'context-node))))])
     (check 'and-shows-the-model-a-turn-that-matches
            (list
             (contains? turns "first.rs")
             (contains? turns "second.rs")
             (contains? turns "third.rs"))
            '(#t #t #f)))))

;; Required authority arguments are never defaulted. The parser fails the turn
;; before publishing the proposed content artifact.
(define omitted-content "must-not-be-published-omitted-authority")
(define omitted-body
  (tool-response
   (list
    (function-call
     "missing-authority"
     "write_file"
     (jobject
      (list "path" "result.txt")
      (list "content" omitted-content))))
   openai-usage))
(run-case
 "omitted-tool-fields"
 `((http 0 200 1 ,omitted-body))
 1048576
 #f
 (lambda (store runtime state request-id budget-id)
   (check 'omitted-tool-fields-fail
          (request-state state request-id)
          'failed)
   (let* ([bytes (string->utf8 omitted-content)]
          [reference
           (make-artifact-ref
            (sha256-hex bytes)
            (bytevector-length bytes)
            "text/plain; charset=utf-8")])
     (check 'omitted-content-not-published
            (artifact-exists? store reference)
            #f))))

;; Batch acceptance is atomic at the provider boundary. A valid planned write
;; before a malformed sibling must not publish its content when the whole turn
;; is refused.
(define refused-batch-content
  "must-not-be-published-from-refused-batch")
(define refused-batch-body
  (tool-response
   (list
    (function-call
     "valid-first"
     "write_file"
     (jobject
      (list "path" "first.txt")
      (list "content" refused-batch-content)
      (list "expected" "absent")
      (list "max_bytes" 4096)))
    (function-call
     "invalid-second"
     "write_file"
     (jobject
      (list "path" "second.txt")
      (list "content" "missing expected authority")
      (list "max_bytes" 4096))))
   openai-usage))
(run-case
 "refused-batch-artifacts"
 `((http 0 200 1 ,refused-batch-body))
 1048576
 #f
 (lambda (store runtime state request-id budget-id)
   (check 'refused-batch-fails
          (request-state state request-id)
          'failed)
   (let* ([bytes (string->utf8 refused-batch-content)]
          [reference
           (make-artifact-ref
            (sha256-hex bytes)
            (bytevector-length bytes)
            "text/plain; charset=utf-8")])
     (check 'refused-batch-content-not-published
            (artifact-exists? store reference)
            #f))))


;; A fold candidate longer than the CANDIDATE bound is refused where it is
;; decoded, not published and then refused later at activation.
;;
;; This route's limits are (source 100000, candidate 10000, tail-reserve
;; 62432). The summary below sits in the window between candidate and tail
;; reserve -- exactly where the decoder used to read the tail reserve while
;; `fold-tool' advertised the candidate bound and `activate-fold' enforced
;; it. A candidate in that window was accepted, published, spent a whole
;; fold request, and was refused at the end of it. Live evidence that the
;; window is travelled and not hypothetical: ox-alpha wrote 2.1-2.5 KB
;; summaries against a 2 KB bound in every forced-fold session measured,
;; and the token estimate it sent matched the length it wrote.
;;
;; The legal branch -- a candidate inside the bound, activating into the
;; lineage -- is driven end to end in accumulate-tests.
(define over-bound-summary (make-string 20000 #\s))
(define over-bound-fold-body
  (tool-response
   (list
    (function-call
     "vendor-fold"
     "nom_fold"
     (jobject
      (list "summary" over-bound-summary)
      (list "token_estimate" 20000))))
   openai-usage))
(run-case
 "fold-candidate-over-bound"
 `((http 0 200 1 ,over-bound-fold-body))
 1048576
 #f
 (lambda (store runtime state request-id budget-id)
   (check 'over-bound-fold-candidate-refused
          (request-state state request-id)
          'failed)
   (let* ([bytes (string->utf8 over-bound-summary)]
          [reference
           (make-artifact-ref
            (sha256-hex bytes)
            (bytevector-length bytes)
            "text/plain; charset=utf-8")])
     (check 'over-bound-fold-summary-not-published
            (artifact-exists? store reference)
            #f))))

(run-case
 "deepseek-usage"
 `((http 0 200 1 ,(answer-response "deepseek" deepseek-usage)))
 1048576
 #f
 (lambda (store runtime state request-id budget-id)
   (check 'deepseek-usage-completed
          (request-state state request-id)
          'completed)
   (check 'deepseek-usage-settled
          (budget-unsettled state budget-id)
          0)
   (check 'deepseek-cache-read
          (entity-field
           (car (state-entities state 'usage))
           'cache-read-tokens)
          2)))

(for-each
 (lambda (case)
   (match-tagged-list
    case
    [(usage-case name body)
     (run-case
      name
      `((http 0 200 1 ,body))
      1048576
      #f
      (lambda (store runtime state request-id budget-id)
        (check
         (string->symbol (string-append name "-work-completed"))
         (request-state state request-id)
         'completed)
        (check
         (string->symbol (string-append name "-unsettled"))
         (> (budget-unsettled state budget-id) 0)
         #t)
        (check
         (string->symbol (string-append name "-no-usage-entity"))
         (state-entities state 'usage)
         '())
        ;; Holding the reserved amount is the point. A charge this side
        ;; cannot determine must not be able to end the session, and
        ;; exhaustion is permanent once reached.
        (check
         (string->symbol (string-append name "-budget-survives"))
         (entity-state (state-entity state 'budget budget-id))
         'active)))]
    [else
     (error 'provider-conformance-tests "invalid usage case" case)]))
 `((usage-case
    "absent-usage"
    ,(answer-response "absent"))
   (usage-case
    "partial-usage"
    ,(answer-response "partial" partial-usage))
   (usage-case
    "glm-null-cache-usage"
    ,(answer-response "glm-null-cache" glm-null-cache-usage))
   (usage-case
    "contradictory-usage"
    ,(answer-response "contradictory" contradictory-usage))
   (usage-case
    "absurd-usage"
    ,(answer-response "absurd" absurd-usage))))

(for-each
 (lambda (case)
   (match-tagged-list
    case
    [(failure-case name scenario expected raw-disposition)
     (run-case
      name
      (list scenario)
      (if (string=? name "oversized-response") 128 1048576)
      #f
      (lambda (store runtime state request-id budget-id)
        (check
         (string->symbol (string-append name "-failed"))
         (request-state state request-id)
         'failed)
        (check
         (string->symbol (string-append name "-evidence"))
         (contains?
          (canonical-string (provider-outcomes state))
          expected)
         #t)
        (check
         (string->symbol (string-append name "-unsettled"))
         (> (budget-unsettled state budget-id) 0)
         #t)
        (match-tagged-list
         scenario
         [(http delay-ms status latency-ms body)
          (let* ([bytes (string->utf8 body)]
                 [reference
                  (make-artifact-ref
                   (sha256-hex bytes)
                   (bytevector-length bytes)
                   "application/json")])
            (check
             (string->symbol
              (string-append name "-raw-disposition"))
             (artifact-exists? store reference)
             (eq? raw-disposition 'published)))]
         [else
          (check
           (string->symbol
            (string-append name "-no-raw-response"))
           raw-disposition
           'none)])))]
    [else
     (error 'provider-conformance-tests "invalid failure case" case)]))
 `((failure-case
    "truncated-json"
    (http 0 200 1 "{\"choices\":[")
    "malformed-provider-response"
    published)
   (failure-case
    "oversized-response"
    (http 0 200 1
          ,(string-append
            "{\"padding\":\""
            (make-string 256 #\x)
            "\"}"))
    "adapter-error"
    absent)
   (failure-case
    "http-429"
    (http 0 429 1 "{\"error\":\"rate limited\"}")
    "http-status 429"
    published)
   (failure-case
    "http-500"
    (http 0 500 1 "{\"error\":\"provider failed\"}")
    "http-status 500"
    published)
   (failure-case
    "transport-disconnect"
    (transport-error 0 "connection closed mid-response")
    "adapter-error"
    none)))

(printf "PASS provider conformance: ~d checks\n" checks)
