#!r6rs
(import (chezscheme)
        (nom artifact)
        (nom base)
        (nom context)
        (nom domain)
        (nom http)
        (nom json)
        (nom platform)
        (nom policy)
        (nom provider)
        (nom runtime)
        (nom store))

(define checks 0)

(define (check name actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'provider-http-tests "check failed" name actual 'expected expected)))

(define arguments (command-line))
(define root (cadr arguments))
(define server-script (caddr arguments))
(mkdir root)

(define server-result #f)
(define server-thread
  (fork-thread
   (lambda ()
     (set! server-result
           (run-argv
            "ruby"
            (list server-script root)
            root
            15000
            16384)))))

(define short-wait
  (make-time 'time-duration 10000000 0))

(define (wait-for-file path maximum)
  (let loop ([remaining maximum])
    (cond
     [(file-exists? path) #t]
     [(zero? remaining) #f]
     [else
      (sleep short-wait)
      (loop (- remaining 1))])))

(define port-file (string-append root "/port"))
(define server-started? (wait-for-file port-file 500))
(unless server-started?
  (thread-join server-thread)
  (error 'provider-http-tests
         "fixture server failed to start"
         (and
          server-result
          (utf8->string (process-result-stderr server-result)))))
(check 'server-started server-started? #t)
(define port
  (call-with-port
      (open-file-input-port
       port-file
       (file-options)
       'block
       (native-transcoder))
    (lambda (port)
      (string->number (get-string-all port)))))
(define endpoint
  (string-append
   "http://127.0.0.1:"
   (number->string port)))

(define database (string-append root "/provider.sqlite3"))
(define workspace (string-append root "/workspace"))
(mkdir workspace)
(define store (create-store database "session:http"))
(define init
  (publish-artifact!
   store "text/plain" (string->utf8 "HTTP provider test.")))
(define context-policy
  (make-context-policy
   "context:http"
   131072
   1
   8
   (make-fold-limits 100000 10000 62432)))
(define pricing
  '(pricing 1000000 100000 500000 2000000 10))
(define adapter
  (make-openai-provider-adapter
   "provider:http"
   "provider:http-test:v1"
   "deployment:local"
   (string-append endpoint "/answer")
   "test-secret"
   #f
   #f
   5000
   1048576))
(define route
  (make-route
   "route:coding"
   'coding
   "provider:http"
   (provider-adapter-identity adapter)
   "endpoint:local-http"
   "model:http-test"
   "openai-chat-v1"
   context-policy
   '(read-file git-status)
   1024
   pricing
   '(never)
   1))
(define runtime (make-runtime store (list adapter)))

(runtime-submit!
 runtime
 "input:initialize"
 `(initialize
   ,workspace
   ,init
   ,(make-default-policy)
   (,route)
   ,(make-budget "budget:http" 1000000 'usd-micros)
   "lineage:main"
   "scope:root"))
(define user
  (runtime-publish-text! runtime "Return an answer through the native tool."))
(runtime-submit!
 runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:user"
   ,user
   "request:root"
   "work:root"
   "continuation:root"
   "provider:root"
   coding
   (verification-contract none)
   100000
   100000
   1))

(define (terminal-request?)
  (let ([request
         (state-entity
          (runtime-state runtime)
          'work-request
          "request:root")])
    (and
     request
     (memq
      (entity-state request)
      '(completed failed cancelled)))))

(let loop ([remaining 50])
  (unless (terminal-request?)
    (when (zero? remaining)
      (error 'provider-http-tests
             "HTTP provider did not terminate"
             (runtime-blockers runtime)))
    (runtime-drive-until-blocked! runtime 100)
    (runtime-wait! runtime 100)
    (loop (- remaining 1))))

(check 'provider-request-completed
       (entity-state
        (state-entity
         (runtime-state runtime)
         'work-request
         "request:root"))
       'completed)
(define usage
  (car (state-entities (runtime-state runtime) 'usage)))
(check 'cache-read-telemetry
       (entity-field usage 'cache-read-tokens)
       2)
(check 'openai-cache-write-is-not-an-input-class
       (entity-field usage 'cache-write-tokens)
       0)
(check 'locally-priced-usage
       (entity-field usage 'cost-micros)
       (route-usage-cost route 10 2 0 5))
(check 'openai-usage-settles-nonzero-cache-write-route
       (entity-field
        (state-entity
         (runtime-state runtime)
         'budget
         "budget:http")
        'unsettled)
       0)
(check 'authorization-header
       (call-with-port
           (open-file-input-port
            (string-append root "/authorization")
            (file-options)
            'block
            (native-transcoder))
         get-string-all)
       "Bearer test-secret")
(define captured-request
  (call-with-port
      (open-file-input-port
       (string-append root "/request.json")
       (file-options)
       'block
       #f)
    get-bytevector-all))
(define request-json (json-read-bytes captured-request))
(check 'exact-model
       (json-object-ref request-json "model")
       "model:http-test")
(check 'native-tools-present
       (positive?
        (length
         (json-array-values
          (json-object-ref request-json "tools"))))
       #t)
(check 'parallel-tool-calls-disabled
       (json-object-ref request-json "parallel_tool_calls")
       #f)
(check 'automatic-tool-choice
       (json-object-ref request-json "tool_choice")
       "auto")
(check 'exact-output-limit
       (json-object-ref request-json "max_tokens")
       1024)
(define request-tools
  (json-array-values
   (json-object-ref request-json "tools")))
(check 'strict-tool-schemas
       (for-all
        (lambda (tool)
          (json-object-ref
           (json-object-ref tool "function")
           "strict"))
        request-tools)
       #t)
(check 'closed-tool-parameters
       (for-all
        (lambda (tool)
          (not
           (json-object-ref
            (json-object-ref
             (json-object-ref tool "function")
             "parameters")
            "additionalProperties")))
        request-tools)
       #t)
(runtime-close! runtime)

(define oversized-text
  (make-string 1600 (integer->char #x00e9)))
(define oversized-database
  (string-append root "/oversized.sqlite3"))
(define oversized-workspace
  (string-append root "/oversized-workspace"))
(mkdir oversized-workspace)
(define oversized-store
  (create-store oversized-database "session:oversized"))
(define oversized-init
  (publish-artifact!
   oversized-store "text/plain" (string->utf8 "x")))
(define oversized-context-policy
  (make-context-policy
   "context:oversized"
   32768
   1
   10
   ;; The two fold bounds are what `route-segment-limit` is solved from, so
   ;; they are what holds this route's semantic bound at 3174 rather than the
   ;; trigger doing it directly.
   (make-fold-limits 20000 100 19116)))
(define oversized-adapter
  (make-openai-provider-adapter
   "provider:oversized"
   "provider:http-test:v1"
   "deployment:local"
   (string-append endpoint "/oversized-answer")
   "test-secret"
   #f
   #f
   5000
   1048576))
(define oversized-route
  (make-route
   "route:oversized"
   'coding
   "provider:oversized"
   (provider-adapter-identity oversized-adapter)
   "endpoint:local-http"
   "model:http-test"
   "openai-chat-v1"
   oversized-context-policy
   '()
   1024
   pricing
   '(never)
   1))
(check 'semantic-byte-bound
       (route-segment-limit oversized-route)
       3174)
(define oversized-runtime
  (make-runtime oversized-store (list oversized-adapter)))
(runtime-submit!
 oversized-runtime
 "input:oversized-initialize"
 `(initialize
   ,oversized-workspace
   ,oversized-init
   ,(make-default-policy)
   (,oversized-route)
   ,(make-budget "budget:oversized" 1000000 'usd-micros)
   "lineage:oversized"
   "scope:oversized"))
(define oversized-user
  (runtime-publish-text! oversized-runtime "x"))
(runtime-submit!
 oversized-runtime
 "input:oversized-message"
 `(send-message
   "scope:oversized"
   "message:oversized-user"
   ,oversized-user
   "request:oversized"
   "work:oversized"
   "continuation:oversized"
   "provider:oversized-attempt"
   coding
   (verification-contract none)
   100000
   100000
   1))
(let loop ([remaining 50])
  (let ([request
         (state-entity
          (runtime-state oversized-runtime)
          'work-request
          "request:oversized")])
    (unless
        (and request
             (memq
              (entity-state request)
              '(completed failed cancelled)))
      (when (zero? remaining)
        (error 'provider-http-tests
               "oversized provider did not terminate"
               (runtime-blockers oversized-runtime)))
      (runtime-drive-until-blocked! oversized-runtime 100)
      (runtime-wait! oversized-runtime 100)
      (loop (- remaining 1)))))
(check 'semantic-overflow-fails-work
       (entity-state
        (state-entity
         (runtime-state oversized-runtime)
         'work-request
         "request:oversized"))
       'failed)
(define oversized-bytes (string->utf8 oversized-text))
(define oversized-artifact
  (make-artifact-ref
   (sha256-hex oversized-bytes)
   (bytevector-length oversized-bytes)
   "text/plain; charset=utf-8"))
(check 'rejected-semantic-artifact-not-published
       (artifact-exists? oversized-store oversized-artifact)
       #f)
(runtime-close! oversized-runtime)

(define invalid-write-text "UNPUBLISHED-WRITE-CONTENT-62f1")
(define invalid-write-store
  (create-store
   (string-append root "/invalid-write.sqlite3")
   "session:invalid-write"))
(define invalid-write-workspace
  (string-append root "/invalid-write-workspace"))
(mkdir invalid-write-workspace)
(define invalid-write-init
  (publish-artifact!
   invalid-write-store "text/plain" (string->utf8 "Invalid write test.")))
(define invalid-write-adapter
  (make-openai-provider-adapter
   "provider:invalid-write"
   "provider:http-test:v1"
   "deployment:local"
   (string-append endpoint "/invalid-write")
   "test-secret"
   #f
   #f
   5000
   1048576))
(define invalid-write-route
  (make-route
   "route:invalid-write"
   'coding
   "provider:invalid-write"
   (provider-adapter-identity invalid-write-adapter)
   "endpoint:local-http"
   "model:http-test"
   "openai-chat-v1"
   context-policy
   '(write-file)
   1024
   pricing
   '(never)
   1))
(define invalid-write-runtime
  (make-runtime
   invalid-write-store
   (list invalid-write-adapter)))
(runtime-submit!
 invalid-write-runtime
 "input:invalid-write-initialize"
 `(initialize
   ,invalid-write-workspace
   ,invalid-write-init
   ,(make-default-policy)
   (,invalid-write-route)
   ,(make-budget "budget:invalid-write" 1000000 'usd-micros)
   "lineage:invalid-write"
   "scope:invalid-write"))
(define invalid-write-user
  (runtime-publish-text!
   invalid-write-runtime
   "Return the deliberately invalid write call."))
(runtime-submit!
 invalid-write-runtime
 "input:invalid-write-message"
 `(send-message
   "scope:invalid-write"
   "message:invalid-write-user"
   ,invalid-write-user
   "request:invalid-write"
   "work:invalid-write"
   "continuation:invalid-write"
   "provider:invalid-write-attempt"
   coding
   (verification-contract none)
   100000
   100000
   1))
(let loop ([remaining 50])
  (let ([request
         (state-entity
          (runtime-state invalid-write-runtime)
          'work-request
          "request:invalid-write")])
    (unless
        (and request
             (memq
              (entity-state request)
              '(completed failed cancelled)))
      (when (zero? remaining)
        (error 'provider-http-tests
               "invalid-write provider did not terminate"
               (runtime-blockers invalid-write-runtime)))
      (runtime-drive-until-blocked! invalid-write-runtime 100)
      (runtime-wait! invalid-write-runtime 100)
      (loop (- remaining 1)))))
(check 'invalid-tool-arguments-fail-work
       (entity-state
        (state-entity
         (runtime-state invalid-write-runtime)
         'work-request
         "request:invalid-write"))
       'failed)
;; It still fails -- this endpoint repeats the same bad arguments -- but it must
;; fail after the corrective turns are spent, not instead of them. One original
;; attempt plus maximum-work-corrections.
(check 'and-only-after-the-corrections-are-spent
       (length
        (state-entities
         (runtime-state invalid-write-runtime) 'provider-attempt))
       5)
(define invalid-write-bytes
  (string->utf8 invalid-write-text))
(define invalid-write-artifact
  (make-artifact-ref
   (sha256-hex invalid-write-bytes)
   (bytevector-length invalid-write-bytes)
   "text/plain; charset=utf-8"))
(check 'invalid-tool-artifact-not-published
       (artifact-exists?
        invalid-write-store
        invalid-write-artifact)
       #f)
(runtime-close! invalid-write-runtime)

(define overflow-rejected?
  (guard
      [condition
       (else
        (and
         (message-condition? condition)
         #t))]
    (http-post-json
     (string-append endpoint "/large")
     "Authorization: Bearer test"
     (string->utf8 "{}")
     5000
     32
     (lambda () #f))
    #f))
(check 'response-bound overflow-rejected? #t)

;; Transport posture is asserted rather than inherited. A proxy named in nom's
;; own environment would otherwise carry every provider request -- including its
;; `Authorization: Bearer` header -- through a host chosen by whoever launched
;; nom. The address below refuses connections, so a request that honoured it
;; could not succeed; pinning CURLOPT_PROXY to the empty string is what makes
;; the ambient value irrelevant.
(putenv "https_proxy" "http://127.0.0.1:1")
(putenv "http_proxy" "http://127.0.0.1:1")
(putenv "all_proxy" "http://127.0.0.1:1")
(define proxied
  (guard
      [condition (else #f)]
    (http-post-json
     (string-append endpoint "/chat")
     "Authorization: Bearer test"
     (string->utf8 "{}")
     5000
     65536
     (lambda () #f))))
(putenv "https_proxy" "")
(putenv "http_proxy" "")
(putenv "all_proxy" "")
(check 'ambient-proxy-is-not-honored (and proxied #t) #t)

;; A transient provider failure was terminal for the work cell that hit it, and
;; a delegated parent dies of `child-failure` when any child dies, so one 503
;; anywhere in a spawned tree killed the whole run. Observed against a live
;; endpoint. These two scenarios pin both halves of the repair: a transient
;; status is retried until it resolves, and a deterministic one is not retried
;; at all.
(define (drive-to-terminal label runtime request-id)
  (let loop ([remaining 50])
    (let ([request
           (state-entity (runtime-state runtime) 'work-request request-id)])
      (unless
          (and request
               (memq (entity-state request) '(completed failed cancelled)))
        (when (zero? remaining)
          (error 'provider-http-tests label (runtime-blockers runtime)))
        (runtime-drive-until-blocked! runtime 100)
        (runtime-wait! runtime 100)
        (loop (- remaining 1))))))

(define (retry-scenario name path . options)
  ;; options: [max-attempts retry-base-ms [response-maximum [seed-text]]];
  ;; seed-text, when present, is written to <workspace>/result.txt before
  ;; the session starts.
  (let* ([maybe-attempts
          ;; Options beyond the second exist only when the caller supplied
          ;; later slots (response-maximum, seed); absent attempt settings
          ;; come through as #f and mean "use the adapter's own defaults".
          (cond
           [(> (length options) 2)
            (let ([given (list (car options) (cadr options))])
              (if (and (car given) (cadr given)) given '()))]
           [else options])]
         [response-maximum
          (if (> (length options) 2)
              (or (caddr options) 1048576)
              1048576)]
         [suffix (string-append "-" name)]
         [workspace (string-append root "/workspace" suffix)]
         [_ (mkdir workspace)]
         ;; The reasoning turn calls read_file on this file. Seeding it keeps
         ;; the effect's receipt healthy, which is what lets the native
         ;; pair survive error mending and ride the wire together; an
         ;; unseeded read fails, error mending drops both the receipt and
         ;; (by the adjacency rule) the native replay of its turn.
         [_ (let ([seed-text
                   (and (> (length options) 3) (list-ref options 3))])
              (when seed-text
                (call-with-port
                    (open-file-output-port
                     (string-append workspace "/result.txt")
                     (file-options no-fail)
                     'block
                     (native-transcoder))
                  (lambda (port) (put-string port seed-text)))))]
         [scenario-store
          (create-store
           (string-append root "/" name ".sqlite3")
           (string-append "session:" name))]
         [scenario-init
          (publish-artifact!
           scenario-store "text/plain" (string->utf8 "x"))]
         [scenario-adapter
          (apply
           make-openai-provider-adapter
           (string-append "provider:" name)
           "provider:http-test:v1"
           "deployment:local"
           (string-append endpoint path)
           "test-secret"
           #f
           #f
           5000
           response-maximum
           maybe-attempts)]
         [scenario-route
          (make-route
           (string-append "route:" name)
           'coding
           (string-append "provider:" name)
           (provider-adapter-identity scenario-adapter)
           "endpoint:local-http"
           "model:http-test"
           "openai-chat-v1"
           context-policy
           ;; read-file gives the reasoning scenario a real effect: its
           ;; proposals become receipts and tool-result nodes, which is
           ;; what lets the native-wire assertions below observe an actual
           ;; role-tool answer rather than a rejection loop.
           '(read-file)
           1024
           pricing
           '(never)
           1)]
         [scenario-runtime
          (make-runtime scenario-store (list scenario-adapter))])
    (runtime-submit!
     scenario-runtime
     (string-append "input:" name "-initialize")
     `(initialize
       ,workspace
       ,scenario-init
       ,(make-default-policy)
       (,scenario-route)
       ,(make-budget (string-append "budget:" name) 1000000 'usd-micros)
       ,(string-append "lineage:" name)
       ,(string-append "scope:" name)))
    (runtime-submit!
     scenario-runtime
     (string-append "input:" name "-message")
     `(send-message
       ,(string-append "scope:" name)
       ,(string-append "message:" name "-user")
       ,(runtime-publish-text! scenario-runtime "x")
       ,(string-append "request:" name)
       ,(string-append "work:" name)
       ,(string-append "continuation:" name)
       ,(string-append "provider:" name "-attempt")
       coding
       (verification-contract none)
       100000
       100000
       1))
    (drive-to-terminal name scenario-runtime (string-append "request:" name))
    (let ([final
           (entity-state
            (state-entity
             (runtime-state scenario-runtime)
             'work-request
             (string-append "request:" name)))])
      ;; The artifacts have to be read while the store is still open, and which
      ;; ones matter is only known once the scenario has run.
      (set! last-assistant-turns
            (map
             (lambda (node)
               (utf8->string
                (read-artifact scenario-store (entity-field node 'artifact))))
             (filter
              (lambda (node)
                (eq? (entity-field node 'segment-kind) 'assistant-message))
              (state-entities (runtime-state scenario-runtime) 'context-node))))
      (runtime-close! scenario-runtime)
      final)))

(define last-assistant-turns '())

(define (assistant-turns-mention? needle)
  (exists
   (lambda (text) (string-search text needle))
   last-assistant-turns))

(define (string-search haystack needle)
  (let ([limit (- (string-length haystack) (string-length needle))])
    (let loop ([index 0])
      (and (<= index limit)
           (or (string=?
                (substring haystack index (+ index (string-length needle)))
                needle)
               (loop (+ index 1)))))))

(define (remove-first x lst)
  (cond
   [(null? lst) '()]
   [(equal? x (car lst)) (cdr lst)]
   [else (cons (car lst) (remove-first x (cdr lst)))]))

(define (fixture-count name)
  (let ([path (string-append root "/" name)])
    (and (file-exists? path)
         (string->number
          (utf8->string (read-bounded-file path 64))))))

;; 250 ms base would put a real second of sleeping in the suite for nothing;
;; the delay is not what is under test.
(check 'transient-status-is-retried (retry-scenario "flaky" "/flaky" 3 1)
       'completed)
(check 'until-the-endpoint-answers (fixture-count "flaky-count") 3)
(check 'deterministic-status-is-not-retried
       (retry-scenario "deterministic" "/deterministic" 3 1)
       'failed)
(check 'asked-exactly-once (fixture-count "deterministic-count") 1)

;; A response over the configured bound is a deterministic failure that
;; surfaces *after* a successful, billed POST. The retry guard used to wrap
;; response handling along with the wire, so the overflow was classified
;; transient and the same tokens were bought max-attempts times before the
;; error surfaced anyway; the superseded attempts recorded no usage.
(check 'an-oversized-response-is-not-retried
       (retry-scenario "overbound" "/overbound" 3 1 1024)
       'failed)
(check 'and-was-billed-exactly-once (fixture-count "overbound-count") 1)

;; A 429 carrying Retry-After: the endpoint is telling us its rate-limit
;; window, and nom's own backoff has to yield to it. Ignoring the header is
;; how a client that believes it is being polite -- 8000ms against a
;; 30-second window -- keeps arriving early and stays limited.
;;
;; The fixture asks for one second and the run has to wait it out, which is
;; the point: with the header ignored, the base below (1ms) would retry
;; immediately. `retry-wait-ms' is unit-checked just under here for the
;; parts a wall-clock test cannot pin.
(check 'a-rate-limit-window-is-obeyed
       (retry-scenario "rate-limited" "/rate-limited" 3 1)
       'completed)
(check 'and-the-endpoint-was-asked-twice
       (fixture-count "rate-limited-count") 2)

;; What the wire test cannot show: that the server's number is used at all
;; rather than coincidentally matched, that it may exceed nom's own ceiling,
;; that a broken endpoint cannot park the cell, and that jitter still rides
;; on top so a delegated tree does not return in lockstep.
(check 'a-hint-beats-the-guess
       (let ([sampled (retry-wait-ms 20000 1 1)])
         (and (>= sampled 20000) (<= sampled 25000)))
       #t)
(check 'a-hint-may-exceed-the-backoff-ceiling
       (> (retry-wait-ms 20000 1 1) (retry-delay-ms 500 5))
       #t)
(check 'an-absurd-hint-is-clamped
       (<= (retry-wait-ms 86400000 1 1) 75000)
       #t)
(check 'no-hint-falls-back-to-the-guess
       (let ([sampled (retry-wait-ms #f 500 1)])
         (and (>= sampled 250) (<= sampled 500)))
       #t)
;; Sampled, because a distribution is not pinned by one draw: two hundred
;; delays off the same hint must not all be the same number.
(check 'the-hint-is-still-jittered
       (let loop ([n 200] [seen '()])
         (if (zero? n)
             (> (length seen) 1)
             (let ([sampled (retry-wait-ms 4000 1 1)])
               (loop (- n 1)
                     (if (member sampled seen) seen (cons sampled seen))))))
       #t)

;; The retryable 5xx are a range, not the four everyone lists. 529 is how an
;; Anthropic-compatible endpoint reports overload -- the status most likely to
;; clear on its own is the one an enumeration silently drops.
(check 'an-unlisted-5xx-is-still-transient
       (retry-scenario "overloaded" "/overloaded" 3 1)
       'completed)
(check 'and-clears-on-the-second-ask (fixture-count "overloaded-count") 2)
;; But the range must not swallow a 5xx that is a refusal rather than a stumble.
(check 'a-refusing-5xx-is-not-retried
       (retry-scenario "unimplemented" "/unimplemented" 3 1)
       'failed)
(check 'and-is-also-asked-once (fixture-count "unimplemented-count") 1)

;; What the model is shown of its own previous turn used to be the entire HTTP
;; response body. Every later turn then re-sent the earlier turns' reasoning
;; traces and transport envelope -- 53% of a live 78 KB request, compounding.
;; The raw body stays in the store as the usage record's evidence; what changes
;; is what goes back over the wire.
(check 'a-reasoning-response-is-recorded
       (retry-scenario "reasoning" "/reasoning" #f #f #f "reasoned output\n")
       'completed)
(check 'whose-content-the-model-still-sees
       (assistant-turns-mention? "Answering now.")
       #t)
(check 'and-whose-tool-call-it-still-sees
       (assistant-turns-mention? "call-reasoned-write")
       #t)
;; The reasoning trace is presence-conditional now. DeepSeek's thinking mode
;; rejects its own follow-ups unless the prior turn's reasoning_content
;; rides along (live: HTTP 400 on the first delegated fan-out), while the
;; transport envelope stays projection-stripped for every provider.
(check 'and-thinking-follow-ups-carry-the-trace-back
       (assistant-turns-mention? "UNPUBLISHED-REASONING-TRACE-4b7e")
       #t)
(check 'nor-the-transport-envelope
       (assistant-turns-mention? "UNPUBLISHED_FINGERPRINT_9f2c")
       #f)
(check 'nor-a-usage-block
       (assistant-turns-mention? "prompt_tokens")
       #f)

;; Native replay: the follow-up request must carry the prior turn exactly as
;; Chat-Completions defines it -- a structured assistant message with
;; tool_calls and the pass-back trace -- rather than a canonical fence
;; describing it. This is the shape every RL-trained model is post-trained
;; on; rendering history as prose was an out-of-distribution handicap.
;; Native replay: the follow-up request must carry the prior turn exactly as
;; Chat-Completions defines it -- a structured assistant message with
;; tool_calls and the pass-back trace -- rather than a canonical fence
;; describing it. This is the shape every RL-trained model is post-trained
;; on; rendering history as prose was an out-of-distribution handicap.

(define (message-role message)
  (json-object-ref message "role"))

(define (tool-calls-message? message)
  (and (equal? (message-role message) "assistant")
       (json-array?
        (json-object-ref message "tool_calls" json-null))))

(define (message-tool-call-ids message)
  (map (lambda (call) (json-object-ref call "id"))
       (json-array-values
        (json-object-ref message "tool_calls" json-null))))

(define reasoning-followup-messages
  (json-array-values
   (json-object-ref
    (json-read-bytes
     (read-bounded-file
      (string-append root "/request-reasoning-followup.json") 1048576))
    "messages")))

(check 'assistant-turns-replay-natively
       (exists tool-calls-message? reasoning-followup-messages)
       #t)

(check 'and-native-replays-carry-the-passed-back-trace
       (exists
        (lambda (message)
          (and (equal? (message-role message) "assistant")
               (json-object-has? message "reasoning_content")))
        reasoning-followup-messages)
       #t)

(check 'tool-results-answer-natively
       (exists
        (lambda (message)
          (and (equal? (message-role message) "tool")
               (equal? (json-object-ref message "tool_call_id")
                       "call-reasoned-write")))
        reasoning-followup-messages)
       #t)

;; The wire-legality invariant thinking endpoints actually enforce: each
;; native tool_calls turn opens the only outstanding obligation, and a
;; role-tool answer for one of its call ids must come before anything else.
;; Error mending may drop failed receipts upstream; when it does, the planner
;; must have fenced the orphaned turn entirely -- so neither an unanswered
;; tool_calls turn nor an answer with no open call may survive anywhere in
;; the request. Duplicated call ids drain one occurrence per result.
(check 'every-tool-calls-turn-is-answered-before-anything-else
       (let verify ([rest reasoning-followup-messages] [owed '()])
         (cond
          [(null? rest) (null? owed)]
          [(tool-calls-message? (car rest))
           (and (null? owed)
                (verify (cdr rest)
                        (message-tool-call-ids (car rest))))]
          [(and (equal? (message-role (car rest)) "tool")
                (member (json-object-ref (car rest) "tool_call_id") owed))
           (verify
            (cdr rest)
            (remove-first
             (json-object-ref (car rest) "tool_call_id") owed))]
          [(pair? owed) #f]
          ;; A role-tool answer while nothing is owed is illegal too.
          [(equal? (message-role (car rest)) "tool") #f]
          [else (verify (cdr rest) owed)]))
       #t)

;; Jitter decorrelates concurrent cells, so the delay is a range rather than a
;; number. What has to hold is that it still grows and still respects the cap.
(check 'jitter-stays-inside-the-backoff
       (let loop ([trial 0] [low #f] [high #f])
         (if (= trial 200)
             (list (and low (>= low 500)) (and high (<= high 1000)) (< low high))
             (let ([delay (retry-delay-ms 250 3)])
               (loop (+ trial 1)
                     (if (or (not low) (< delay low)) delay low)
                     (if (or (not high) (> delay high)) delay high)))))
       '(#t #t #t))
(check 'and-the-cap-still-binds
       (let loop ([trial 0] [high 0])
         (if (= trial 200)
             (<= high 8000)
             (loop (+ trial 1) (max high (retry-delay-ms 250 20)))))
       #t)

;; A work turn used to be single-shot: any response the domain would not accept
;; finished the work as `failure`, and `child-failure` carried that to a
;; delegating parent, so one bad response anywhere killed the tree. A rejection
;; the model can act on is now another turn in the same cell. Here the first
;; response omits nom_answer's required field and the second is ordinary, so
;; the cell must reach `completed` -- which it cannot do without the correction.
(check 'a-rejected-response-is-corrected-not-fatal
       (retry-scenario "correctable" "/correctable")
       'completed)
(check 'and-took-exactly-one-corrective-turn
       (fixture-count "correctable-count")
       2)
;; A correction is only worth a turn if it says what to correct. The tag alone
;; tells the model that it was refused and leaves it guessing at which part;
;; the decoder's own account of what it could not accept is the thing that
;; makes the next attempt better than a re-roll.
(check 'and-told-the-model-what-was-wrong-with-it
       (let ([body
              (utf8->string
               (read-bounded-file
                (string-append root "/correctable-request-2.json")
                1048576))])
         (and (string-search body "rejected-response")
              (string-search body "missing JSON object key")))
       #t)

(define slow-seen (string-append root "/slow-seen"))
(define cancelled?
  (guard
      [condition
       [(http-cancelled? condition) #t]
       [else #f]]
    (http-post-json
     (string-append endpoint "/slow")
     "Authorization: Bearer test"
     (string->utf8 "{}")
     5000
     1024
     (lambda () (file-exists? slow-seen)))
    #f))
(check 'http-cancellation cancelled? #t)

;; The fixture serves until told to stop, so no scenario has to agree with it
;; about how many connections the suite will open.
(http-post-json
 (string-append endpoint "/shutdown")
 "Authorization: Bearer test"
 (string->utf8 "{}")
 5000
 1024
 (lambda () #f))
(thread-join server-thread)
(check 'server-exited
       (and
        server-result
        (process-result-status server-result))
       'exited)

(printf "PASS provider/http: ~d checks\n" checks)
