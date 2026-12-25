#!r6rs
;; The auto14 shape, offline. Every live re-run that found BONE-16 through
;; BONE-19 cost real credits and refuted the fix it was launched to confirm;
;; what none of the offline scenarios did was accumulate a history the way a
;; real session does -- many separate turns, each closing its own node, bytes
;; growing past the trigger while the request is still live. The existing fold
;; scenarios either fold one giant message or hold a round trip open, and
;; neither builds a run of closed boundaries far apart in bytes, which is the
;; shape the split-window arithmetic (BONE-18) and the selection bounds
;; (BONE-19/20/21) were wrong about.
;;
;; The adapter answers each resume of the work turn with exactly one read-file
;; call, so every result mints closed on its own (a multi-call turn would not,
;; and would land back in the auto13 trap where nothing closes until the turn
;; ends). Four reads of ~60k cross the fold trigger mid-request; each fold must
;; then select a source out of individual closed nodes, generate, and append
;; while the work keeps reading.
(import (chezscheme)
        (nom base)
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
    (error 'accumulate-tests "check failed" label actual 'expected expected)))

(define arguments (command-line))
(define root (cadr arguments))

(define (make-workspace name)
  (let ([path (string-append root "/" name)])
    (mkdir path)
    path))

;; Verbatim from architecture-tests: the route constructor and the runtime
;; bootstrap that every live fold scenario runs through.
(define (route/selection id kind context-policy split selection
                         . maybe-adapter)
  (let ([adapter
         (if (null? maybe-adapter)
             #f
             (car maybe-adapter))])
    (make-route
     id
     kind
     "provider:callback"
     (provider-adapter-identity adapter)
     "endpoint:test"
     "model:test"
     "nom-canonical-v1"
     context-policy
     '(read-file git-status)
     1024
     '(pricing 0 0 0 0 0)
     split
     1
     selection)))

(define (initialize-runtime database workspace routes adapter clock
                            init-text)
  (let* ([store (create-store database
                              (string-append "session:" workspace))]
         [runtime
          (make-runtime
           store
           (list adapter)
           (make-default-verifier)
           clock)]
         [init
          (runtime-publish-text!
           runtime init-text)]
         [policy (make-default-policy)]
         [budget
          (make-budget
           (string-append "budget:" workspace)
           10000000
           'usd-micros)])
    (runtime-submit!
     runtime
     "input:initialize"
     `(initialize
       ,workspace
       ,init
       ,policy
       ,routes
       ,budget
       "lineage:main"
       "scope:root"))
    runtime))

(define (drive-terminal runtime request-id)
  (let loop ([attempts 100])
    (when (zero? attempts)
      (error 'accumulate-tests
             "drive did not terminate"
             (runtime-blockers runtime)))
    (let ([request
           (state-entity
            (runtime-state runtime)
            'work-request
            request-id)])
      (if (and request
               (memq
                (entity-state request)
                '(completed failed cancelled)))
          (runtime-state runtime)
          (begin
            (runtime-drive-until-blocked! runtime 200)
            (runtime-wait! runtime 1000)
            (loop (- attempts 1)))))))

(define accumulate-workspace (make-workspace "accumulate"))
(call-with-port
    (open-file-output-port
     (string-append accumulate-workspace "/big.txt")
     (file-options no-fail)
     'block
     (native-transcoder))
  (lambda (port)
    (put-string port (make-string 60000 #\x))))
(define accumulate-policy
  (make-context-policy
   "context:accumulate"
   200000
   1
   2
   (make-fold-limits 150000 10000 147120)))
(define accumulate-adapter
  (let ([work-rounds 0])
    (make-callback-provider-adapter
     "provider:callback"
     "provider:callback:v1"
     "deployment:local"
     #f
     #f
     (lambda (store state provider request-bytes cancellation?)
       (let* ([provider-id (entity-id provider)]
              [fold?
               (eq?
                (entity-field provider 'consumer-kind)
                'fold-generation)]
              [text
               (cond
                [fold? "compact summary of the covered prefix"]
                [else
                 (set! work-rounds (+ work-rounds 1))
                 (if (< work-rounds 5)
                     "read the next chunk"
                     "done reading")])]
              [artifact
               (publish-artifact!
                store "text/plain; charset=utf-8"
                (string->utf8 text))]
              [response
               (cond
                [fold?
                 `(fold-candidate ,artifact ,(string-length text))]
                [(< work-rounds 5)
                 `(tool
                   ,(derived-id 'proposal provider-id)
                   read-file
                   1
                   ,artifact
                   ((path "big.txt") (max-bytes 65536)))]
                [else
                 `(answer
                   ,(derived-id 'message provider-id)
                   ,artifact
                   ())])])
         (make-provider-execution
          (entity-field provider 'adapter)
          `(terminal
            (completed ,response)
            (usage
             ,(bytevector-length request-bytes)
             0 0 ,(string-length text) 0 1 (callback)))))))))
(define accumulate-route
  (route/selection
   "route:accumulate" 'coding accumulate-policy '(never)
   'selection-summarized accumulate-adapter))
(define accumulate-runtime
  (initialize-runtime
   (string-append root "/accumulate.sqlite3")
   accumulate-workspace
   (list accumulate-route)
   accumulate-adapter
   (lambda () 1000)
   "Trusted init."))
(runtime-submit!
 accumulate-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:accumulate"
   ,(runtime-publish-text! accumulate-runtime "Read it all, then report.")
   "request:accumulate"
   "work:accumulate"
   "continuation:accumulate"
   "provider:accumulate-work"
   coding
   (verification-contract none)
   100000000
   50000000
   10))
(drive-terminal accumulate-runtime "request:accumulate")
(define accumulate-final
  (let loop ([attempts 100])
    (when (zero? attempts)
      (error 'accumulate-tests
             "accumulated fold did not terminate"
             (map (lambda (f) (list (entity-id f) (entity-state f)
                                    (entity-field f 'reason)))
                  (state-entities (runtime-state accumulate-runtime)
                                  'fold-request))
             (let ([req (state-entity (runtime-state accumulate-runtime)
                                      'work-request "request:accumulate")])
               (list 'request (and req (entity-state req))))
             (length
              (filter (lambda (p)
                        (eq? (entity-field p 'consumer-kind) 'work-turn))
                      (state-entities (runtime-state accumulate-runtime)
                                      'provider-attempt)))))
    (let* ([state (runtime-state accumulate-runtime)]
           [folds (state-entities state 'fold-request)])
      (if (and (pair? folds)
               (memq
                (entity-state (car folds))
                '(activated rejected failed superseded)))
          state
          (begin
            (runtime-drive-until-blocked! accumulate-runtime 200)
            (runtime-wait! accumulate-runtime 1000)
            (loop (- attempts 1)))))))
(check 'the-accumulated-session-completes
       (entity-state
        (state-entity
         accumulate-final 'work-request "request:accumulate"))
       'completed)
(define accumulated-folds
  (state-entities accumulate-final 'fold-request))
;; History kept re-crossing the mark as reads landed, so folding ran as a
;; cascade of small onion folds rather than one event -- which is precisely
;; how a long session behaves. What the four live runs never produced was
;; cleanliness at this cadence: every fold here generated, validated, and
;; appended, with none refused stale, none failed, and no corrections spent
;; finding that out.
(check 'at-least-one-fold-ran
       (pair? accumulated-folds)
       #t)
(check 'every-fold-generated-and-landed
       (map entity-state accumulated-folds)
       (map (lambda (_) 'activated) accumulated-folds))
;; Activation requires the source to END on a protocol boundary -- the split
;; may not cut a turn open -- while interior nodes may sit inside a turn
;; segment. Every fold here must have ended legal, and the cascade must
;; include at least one multi-boundary run, which is the part of the shape
;; the split-window arithmetic got wrong live.
(check 'each-fold-ended-on-a-legal-boundary
       (for-all
        (lambda (fold)
          (protocol-boundary-closed?
           accumulate-final
           (state-entity
            accumulate-final
            'context-node
            (car (reverse (entity-field fold 'nodes))))))
        accumulated-folds)
       #t)
(check 'and-some-fold-covered-more-than-one-boundary
       (exists
        (lambda (fold)
          (>= (length (entity-field fold 'nodes)) 2))
        accumulated-folds)
       #t)
;; Five work rounds -- four reads and the answer. Not one more: extra rounds
;; would mean corrections or refused turns, i.e. the session paying for the
;; fold machinery instead of being served by it.
(check 'the-work-needed-no-corrections
       (length
        (filter
         (lambda (provider)
           (eq? (entity-field provider 'consumer-kind) 'work-turn))
         (state-entities accumulate-final 'provider-attempt)))
       5)
(check 'and-the-view-carries-the-summary-behind-the-reads
       (exists
        (lambda (node)
          (eq? (entity-field node 'segment-kind) 'summary))
        (selection-summarized
         #f accumulate-final "lineage:main"
         (state-context-head accumulate-final "lineage:main") #f))
       #t)
;; A fold still generating holds a live provider, so drain before closing.
(let loop ([attempts 100])
  (unless
      (or (zero? attempts)
          (for-all
           (lambda (fold)
             (memq (entity-state fold)
                   '(activated rejected failed superseded)))
           (state-entities (runtime-state accumulate-runtime) 'fold-request)))
    (runtime-drive-until-blocked! accumulate-runtime 200)
    (runtime-wait! accumulate-runtime 1000)
    (loop (- attempts 1))))
(runtime-close! accumulate-runtime)


;; --- folds under delegation, offline ----------------------------------------
;;
;; The property frames bought, pinned where it can be measured repeatedly.
;;
;; Before delegated cells had their own frames, every child's transcript
;; landed in the caller's lineage, so a caller that split work folded because
;; of work it did not do. Measured live: a caller held 100% of its session's
;; context, 86% of it child transcript. It now holds its own.
;;
;; This is the offline instrument for it. Trying to confirm it live failed
;; four consecutive times on `fanout`, three of them before delegating at
;; all, every one because the model called a tool that does not exist -- a
;; benchmark that fails for reasons unrelated to what it measures is not an
;; instrument. A scripted adapter reaches the branch every time.
;;
;; The child reads a 60 KB file until it crosses its own trigger, so the
;; fold has to fire SOMEWHERE. The question the checks ask is only: whose
;; frame.

(define split-workspace (make-workspace "split-fold"))
(call-with-port
    (open-file-output-port
     (string-append split-workspace "/big.txt")
     (file-options no-fail)
     'block
     (native-transcoder))
  (lambda (port)
    (put-string port (make-string 60000 #\x))))

(define split-policy
  (make-context-policy
   "context:split-fold"
   200000
   1
   2
   (make-fold-limits 150000 10000 147120)))

;; Per-cell round counts. A hashtable rather than a closed-over counter
;; because the cells interleave: each cell's script has to advance on its
;; own turns and nobody else's.
(define split-rounds (make-hashtable string-hash string=?))
(define split-rounds-lock (make-mutex))

;; Adapter callbacks run on forked threads -- `launch-provider!` spawns one
;; per operation -- so this read-modify-write is reachable concurrently the
;; moment two cells are in flight. Chez hashtables are not thread-safe and
;; the increment is not atomic besides. Today the fixture delegates a single
;; kind, so the caller is blocked while the child runs and the race is
;; masked; adding a second kind would turn a repeatable instrument into an
;; intermittent one, which is the opposite of its job.
(define (cell-round! work-id)
  (with-mutex split-rounds-lock
              (let ([n (+ 1 (hashtable-ref split-rounds work-id 0))])
                (hashtable-set! split-rounds work-id n)
                n)))

(define split-adapter
  (make-callback-provider-adapter
   "provider:callback"
   "provider:callback:v1"
   "deployment:local"
   #f
   #f
   (lambda (store state provider request-bytes cancellation?)
     (let* ([provider-id (entity-id provider)]
            [fold?
             (eq? (entity-field provider 'consumer-kind) 'fold-generation)]
            [work
             (and (not fold?)
                  (state-entity
                   state 'work-attempt
                   (entity-field provider 'consumer-id)))]
            [kind (and work (entity-field work 'cell-kind))]
            [turn (and work (cell-round! (entity-id work)))]
            [text
             (cond
              [fold? "compact summary of the covered prefix"]
              [(and (memq kind '(coding coordinator)) (= turn 1))
               "split the work"]
              [(memq kind '(coding coordinator)) "children answered"]
              [(< turn 9) "read the next chunk"]
              [else "child done"])]
            [artifact
             (publish-artifact!
              store "text/plain; charset=utf-8" (string->utf8 text))]
            [response
             (cond
              [fold? `(fold-candidate ,artifact ,(string-length text))]
              ;; The caller splits once and then answers what came back.
              [(and (memq kind '(coding coordinator)) (= turn 1))
               `(delegate
                 ,(derived-id 'join provider-id)
                 ,artifact
                 (research))]
              [(memq kind '(coding coordinator))
               `(answer ,(derived-id 'message provider-id) ,artifact ())]
              ;; The child accumulates until it crosses its own trigger.
              [(< turn 9)
               `(tool
                 ,(derived-id 'proposal provider-id)
                 read-file
                 1
                 ,artifact
                 ((path "big.txt") (max-bytes 65536)))]
              [else
               `(answer ,(derived-id 'message provider-id) ,artifact ())])])
       (make-provider-execution
        (entity-field provider 'adapter)
        `(terminal
          (completed ,response)
          (usage
           ,(bytevector-length request-bytes)
           0 0 ,(string-length text) 0 1 (callback))))))))

(define split-parent-route
  (route/selection
   "route:coding" 'coding split-policy '(cellular 1 1 (research) 2 1)
   'selection-summarized split-adapter))
(define split-child-route
  (route/selection
   "route:research" 'research split-policy '(never)
   'selection-summarized split-adapter))
(define split-runtime
  (initialize-runtime
   (string-append root "/split-fold.sqlite3")
   split-workspace
   (list split-parent-route split-child-route)
   split-adapter
   (lambda () 1000)
   "Trusted init."))
(runtime-submit!
 split-runtime
 "input:message"
 `(send-message
   "scope:root"
   "message:split"
   ,(runtime-publish-text! split-runtime "Investigate with help.")
   "request:split"
   "work:split"
   "continuation:split"
   "provider:split"
   coding
   (verification-contract none)
   4000000
   2000000
   10))
(define split-final (drive-terminal split-runtime "request:split"))

(define split-cells (state-entities split-final 'work-attempt))
(define caller-frame
  (entity-field
   (state-entity split-final 'work-attempt "work:split")
   'lineage))
(define split-child-cells
  (filter
   (lambda (work) (not (string=? (entity-id work) "work:split")))
   split-cells))
(define child-frames
  (map (lambda (work) (entity-field work 'lineage)) split-child-cells))

;; The check that was missing, and the one that would have caught the
;; shipped bug on the day frames landed.
;;
;; Frames parameterised every site that decides WHERE A NODE IS WRITTEN and
;; no site that decides WHICH FRAME A REQUEST COMPILES. A delegated cell
;; therefore wrote into its own frame and read the caller's: from its second
;; turn onward it never saw its own tool results and did see history it did
;; not own. Its frame grew to three hundred kilobytes while every request it
;; sent was the same seven thousand bytes with an identical prefix digest.
;; It read a file eight times and was shown the result zero times.
;;
;; Four checks about node placement all passed throughout, because node
;; placement was never the broken half. This asserts the other half: a
;; running cell's pending compile obligation must name that cell's own
;; frame. It is one line, and it is the difference between having frames and
;; appearing to.
(check 'a-cell-compiles-its-own-frame
       (for-all
        (lambda (attempt)
          (let* ([cell
                  (state-entity
                   split-final 'work-attempt
                   (entity-field attempt 'consumer-id))]
                 [head (entity-field attempt 'context-head)]
                 [node
                  (and head
                       (state-entity
                        split-final 'context-node head))])
            (or (not cell)
                (not node)
                (string=?
                 (entity-field node 'lineage)
                 (entity-field cell 'lineage)))))
        (filter
         (lambda (attempt)
           (eq? (entity-field attempt 'consumer-kind) 'work-turn))
         (state-entities split-final 'provider-attempt)))
       #t)

(check 'the-caller-really-did-delegate
       (positive? (length child-frames))
       #t)

;; The definitive measurement, and the one the live benchmark could not
;; supply: a child's requests must GROW as its own frame grows.
;;
;; This is the diagnostic that exposed the half-wiring. With the read sites
;; still on the caller's frame, a child's frame grew to 304,273 bytes across
;; 27 nodes while every request it sent stayed at ~7,950 bytes with an
;; identical prefix digest -- the same prompt, eight times, for a cell that
;; had read a 60 KB file eight times. Flat request size against a growing
;; frame is precisely the signature of a frame that no request carries.
;;
;; The scripted adapter reports the real compiled request size as
;; input-tokens, so this reads what the wire actually carried.
(define (cell-request-sizes cell)
  (let ([attempts
         (filter
          (lambda (attempt)
            (and (eq? (entity-field attempt 'consumer-kind) 'work-turn)
                 (string=? (entity-field attempt 'consumer-id)
                           (entity-id cell))))
          (state-entities split-final 'provider-attempt))])
    (filter
     values
     (map
      (lambda (attempt)
        (let ([usage
               (and (entity-field attempt 'usage)
                    (state-entity
                     split-final 'usage
                     (entity-field attempt 'usage)))])
          (and usage (entity-field usage 'input-tokens))))
      attempts))))

(check 'a-childs-requests-grow-with-its-frame
       (for-all
        (lambda (cell)
          (let ([sizes (cell-request-sizes cell)])
            (and (> (length sizes) 2)
                 ;; The last request must be substantially larger than the
                 ;; first. Not merely different: a flat series with noise
                 ;; would pass that, and flat is the failure.
                 (> (apply max sizes) (* 2 (apply min sizes))))))
        split-child-cells)
       #t)


;; The fold fired -- otherwise the frame question below is vacuous.
(define split-folds (state-entities split-final 'fold-request))
(check 'delegated-work-still-folds-somewhere
       (positive? (length split-folds))
       #t)

;; ...and it fired in the frames that grew, not in the caller's.
(check 'every-fold-is-in-a-child-frame
       (for-all
        (lambda (fold)
          (and (member (entity-field fold 'lineage) child-frames) #t))
        split-folds)
       #t)
(check 'and-none-in-the-callers
       (exists
        (lambda (fold)
          (string=? (entity-field fold 'lineage) caller-frame))
        split-folds)
       #f)

(let loop ([attempts 100])
  (unless
      (or (zero? attempts)
          (for-all
           (lambda (fold)
             (memq (entity-state fold)
                   '(activated rejected failed superseded)))
           (state-entities (runtime-state split-runtime) 'fold-request)))
    (runtime-drive-until-blocked! split-runtime 200)
    (runtime-wait! split-runtime 1000)
    (loop (- attempts 1))))
(runtime-close! split-runtime)

(printf "PASS accumulate: ~d checks\n" checks)
