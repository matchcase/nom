(library (nom provider)
  (export provider-adapter?
          make-provider-adapter
          configuration-id
          make-callback-provider-adapter
          validate-adapter-registration
          make-scripted-provider-adapter
          make-adversarial-openai-provider-adapter
          make-openai-provider-adapter
          provider-adapter-id
          provider-adapter-implementation
          provider-adapter-deployment
          provider-adapter-identity
          provider-preparation?
          provider-preparation-provider-id
          provider-preparation-request-artifact
          provider-preparation-prefix-key
          provider-preparation-adapter-identity
          provider-preparation-reservation-id
          provider-preparation-maximum-micros
          provider-preparation-context-digest
          provider-request-size
          provider-context-size
          ;; Re-exported for the driver, which schedules folds against the same
          ;; ceiling the domain refuses tool turns at.
          route-context-allowance
          validate-provider-capacity!
          compile-provider-request!
          make-provider-execution
          provider-execution?
          route-tools-json
          provider-execution-identity
          provider-execution-action
          invoke-provider!
          ;; Exported for the retry tests: jitter makes the delay a
          ;; distribution, and a distribution has to be sampled to be pinned.
          transient-http-status?
          retry-delay-ms
          retry-wait-ms
          ;; Exported for the fold-file tests: the block's bounding is
          ;; arithmetic over a byte budget, and a budget has to be varied to
          ;; be pinned.
          fold-file-operation-block
          augment-fold-candidate
          ;; Exported for the fold-file tests: the live decode path is where
          ;; the append actually happens, and a seam test that called only the
          ;; helper would not catch a deleted call site.
          openai-response-execution!)
  (import (chezscheme)
          (nom artifact)
          (nom base)
          (nom context)
          (nom domain)
          (nom http)
          (nom json)
          (nom policy)
          (nom reducer)
          (nom store))

  (define-record-type provider-adapter
    (fields id
            implementation
            deployment
            tenant
            region
            configuration-id
            mode
            configuration
            handler))

  (define-record-type provider-preparation
    (fields provider-id
            request-artifact
            prefix-key
            adapter-identity
            reservation-id
            maximum-micros
            context-digest))

  ;; action is either (terminal OUTCOME USAGE), (hang REASON), or
  ;; (crash REASON). The runtime owns what those actions mean after the durable
  ;; Started transition; adapters cannot update session semantics directly.
  (define-record-type provider-execution
    (fields identity action))

  (define (configuration-id mode values)
    (string-append
     "configuration:"
     (domain-hash 'nom.provider-configuration.v1 mode values)))

  (define (uri-authority endpoint scheme)
    (and
     (string-prefix? scheme endpoint)
     (not (exists
           (lambda (character)
             (or (char=? character #\nul)
                 (char=? character #\#)
                 (char-whitespace? character)
                 (char<? character #\space)))
           (string->list endpoint)))
     (let ([start (string-length scheme)])
       (let loop ([index start])
         (cond
          [(= index (string-length endpoint))
           (let ([value (substring endpoint start index)])
             (and
              (positive? (string-length value))
              (not
               (exists
                (lambda (character)
                  (or (char=? character #\@)
                      (char=? character #\%)))
                (string->list value)))
              value))]
          [(memv (string-ref endpoint index) '(#\/ #\?))
           (let ([value (substring endpoint start index)])
             (and
              (positive? (string-length value))
              (not
               (exists
                (lambda (character)
                  (or (char=? character #\@)
                      (char=? character #\%)))
                (string->list value)))
              value))]
          [else (loop (+ index 1))])))))

  (define (valid-port? value)
    (and
     (positive? (string-length value))
     (for-all char-numeric? (string->list value))
     (let ([number (string->number value)])
       (and
        (integer? number)
        (<= 1 number 65535)))))

  (define (loopback-authority? authority)
    (cond
     [(string-prefix? "[" authority)
      (let find-close ([index 1])
        (cond
         [(= index (string-length authority)) #f]
         [(char=? (string-ref authority index) #\])
          (and
           (string-ci=?
            (substring authority 0 (+ index 1))
            "[::1]")
           (or
            (= (+ index 1) (string-length authority))
            (and
             (char=? (string-ref authority (+ index 1)) #\:)
             (valid-port?
              (substring
               authority
               (+ index 2)
               (string-length authority))))))]
         [else (find-close (+ index 1))]))]
     [else
      (let find-colon ([index 0])
        (cond
         [(= index (string-length authority))
          (or
           (string-ci=? authority "localhost")
           (string=? authority "127.0.0.1"))]
         [(char=? (string-ref authority index) #\:)
          (and
           (or
            (string-ci=?
             (substring authority 0 index)
             "localhost")
            (string=?
             (substring authority 0 index)
             "127.0.0.1"))
           (valid-port?
            (substring
             authority
             (+ index 1)
             (string-length authority))))]
         [else (find-colon (+ index 1))]))]))

  (define (valid-openai-endpoint? endpoint)
    (and
     (string? endpoint)
     (or
      (let ([authority (uri-authority endpoint "https://")])
        (and authority #t))
      (let ([authority (uri-authority endpoint "http://")])
        (and authority (loopback-authority? authority))))))

  ;; Shared prologue for adapter constructors: ids required for the core
  ;; triple, optional tenant/region validated only when present.
  (define (validate-adapter-registration who id implementation deployment
                                         tenant region)
    (for-each
     (lambda (value) (require-id who value))
     (list id implementation deployment))
    (when tenant (require-id who tenant))
    (when region (require-id who region)))

  (define (make-callback-provider-adapter id implementation deployment
                                          tenant region handler)
    (validate-adapter-registration
     'make-callback-provider-adapter id implementation deployment
     tenant region)
    (ensure 'make-callback-provider-adapter
            (procedure? handler)
            "provider handler must be a procedure")
    (make-provider-adapter
     id implementation deployment tenant region
     (configuration-id 'callback `(,tenant ,region))
     'callback
     '()
     (lambda (store state provider request-bytes cancellation?)
       (if (cancellation?)
           (make-provider-execution
            (entity-field provider 'adapter)
            '(terminal
              (cancelled before-callback-invocation)
              unknown))
           (handler
            store state provider request-bytes cancellation?)))))

  (define (provider-adapter-identity adapter)
    (ensure 'provider-adapter-identity
            (provider-adapter? adapter)
            "invalid provider adapter")
    (make-provider-identity
     (provider-adapter-id adapter)
     (provider-adapter-implementation adapter)
     (provider-adapter-deployment adapter)
     (provider-adapter-configuration-id adapter)))

  (define (jobject . members)
    (make-json-object members))

  (define (jarray . values)
    (make-json-array values))

  (define (json-string-property description)
    (jobject
     (list "type" "string")
     (list "description" description)))

  (define (json-bounded-string-property description maximum)
    (jobject
     (list "type" "string")
     (list "maxLength" maximum)
     (list "description" description)))

  (define (json-integer-property description maximum)
    (jobject
     (list "type" "integer")
     (list "minimum" 1)
     (list "maximum" maximum)
     (list "description" description)))

  (define (parameters properties required)
    (jobject
     (list "type" "object")
     (list "properties" (make-json-object properties))
     (list "required" (make-json-array required))
     (list "additionalProperties" #f)))

  (define (function-tool name description schema)
    (jobject
     (list "type" "function")
     (list
      "function"
      (jobject
       (list "name" name)
       (list "description" description)
       (list "parameters" schema)
       (list "strict" #t)))))

  (define (builtin-tool-schema route tool)
    (let ([maximum (route-segment-limit route)])
      (case tool
        [(read-file)
         (function-tool
          "read_file"
          "Read one bounded workspace-relative file."
          (parameters
           (list
            (list "path"
                  (json-string-property "Workspace-relative path."))
            (list "max_bytes"
                  (json-integer-property
                   "Maximum bytes to read." maximum)))
           '("path" "max_bytes")))]
        [(list-files)
         (function-tool
          "list_files"
          "List bounded workspace-relative repository paths."
          (parameters
           (list
            (list "root"
                  (json-string-property "Workspace-relative root or '.'."))
            (list "max_entries"
                  (json-integer-property
                   "Maximum number of returned paths."
                   (max 1 (quotient maximum 64)))))
           '("root" "max_entries")))]
        [(search-files)
         (function-tool
          "search_files"
          "Find a literal string in workspace files. Not a regular expression."
          (parameters
           (list
            (list "pattern"
                  (json-string-property
                   "Literal text to find. Regular expressions are not supported."))
            (list "root"
                  (json-string-property "Workspace-relative root or '.'."))
            (list "max_matches"
                  (json-integer-property
                   "Maximum number of returned matches."
                   (max 1 (quotient maximum 64)))))
           '("pattern" "root" "max_matches")))]
        [(write-file)
         (function-tool
          "write_file"
          "Atomically replace a file under an exact absent-or-SHA256 condition."
          (parameters
           (list
            (list "path"
                  (json-string-property "Workspace-relative path."))
            (list "content"
                  (json-bounded-string-property
                   "Complete new UTF-8 file contents."
                   maximum))
            (list "expected"
                  (json-string-property
                   "The word absent, or the exact prior SHA-256 hex digest."))
            (list "max_bytes"
                  (json-integer-property
                   "Authorized write bound." maximum)))
           '("path" "content" "expected" "max_bytes")))]
        [(apply-patch)
         (function-tool
          "apply_patch"
          "Apply a unified patch under an exact Git-state digest."
          (parameters
           (list
            (list "patch"
                  (json-bounded-string-property
                   "Complete unified patch text."
                   maximum))
            (list "base_tree"
                  (json-string-property
                   "Exact git-state digest reported by git_status."))
            (list "max_bytes"
                  (json-integer-property
                   "Authorized patch bound." maximum)))
           '("patch" "base_tree" "max_bytes")))]
        [(run-process)
         (function-tool
          "run_process"
          "Run bounded argv. Execution is opaque, not sandbox-contained."
          (parameters
           (list
            (list "program"
                  (json-string-property "PATH program name, without a shell."))
            (list
             "argv"
             (jobject
              (list "type" "array")
              (list "items" (jobject (list "type" "string")))
              (list "maxItems" 64)))
            (list "cwd"
                  (json-string-property "Workspace-relative cwd or '.'."))
            (list "timeout_ms"
                  (json-integer-property "Timeout in milliseconds." 600000))
            (list "output_max"
                  (json-integer-property
                   "Combined output byte bound." maximum))
            (list
             "network"
             (jobject
              (list "type" "boolean")
              (list
               "description"
               "Declare whether the command may use the network."))))
           '("program" "argv" "cwd" "timeout_ms" "output_max" "network")))]
        [(git-status)
         (function-tool
          "git_status"
          "Inspect bounded Git status and return its exact state digest."
          (parameters
           (list
            (list "max_bytes"
                  (json-integer-property
                   "Maximum status output." maximum)))
           '("max_bytes")))]
        [else (error 'builtin-tool-schema "unknown route tool" tool)])))

  (define (answer-tool route)
    (function-tool
     "nom_answer"
     "Finish this work turn with a user-facing answer."
     (parameters
      (list
       (list
        "text"
        (json-bounded-string-property
         "Complete answer text."
         (route-segment-limit route))))
      '("text"))))

  (define (question-tool route)
    (function-tool
     "nom_question"
     "Ask one blocking question only when work cannot safely continue."
     (parameters
      (list
       (list
        "text"
        (json-bounded-string-property
         "Question for the user."
         (route-segment-limit route))))
      '("text"))))

  (define (delegation-tool route)
    (function-tool
     "nom_delegate"
     "Split independent typed work cells and join all results. Each cell starts with an EMPTY context: this prompt is its only input."
     (parameters
      (list
       (list
        "prompt"
        (json-bounded-string-property
         "Complete self-contained instructions for the cells. They cannot see this conversation, the files you have read, or what you have already worked out -- state everything they need, including paths and findings."
         (route-segment-limit route)))
       (list
        "kinds"
        (jobject
         (list "type" "array")
         (list
          "items"
          (jobject
           (list "type" "string")
           (list
            "enum"
            (jarray "coding" "research" "verification"))))
         (list "minItems" 1)
         (list "maxItems" 8))))
      '("prompt" "kinds"))))

  (define (fold-tool route)
    ;; Advertise the candidate bound -- the limit `activate-fold' enforces
    ;; on the summary artifact, and the one the response decoder holds the
    ;; model to. Advertising the larger tail reserve let models write
    ;; summaries that always failed activation: found live, where every
    ;; fold candidate ox-alpha produced under the advertised bound was
    ;; rejected.
    (let ([maximum
           (fold-limits-candidate-bytes
            (context-policy-fold-limits
             (entity-field route 'context-policy)))])
      (function-tool
       "nom_fold"
       "Return a provenance-preserving summary of exactly the supplied source."
       (parameters
        (list
         (list "summary"
               (json-bounded-string-property
                "Complete folded summary."
                maximum))
         (list "token_estimate"
               (json-integer-property
                "Conservative token estimate for the summary."
                maximum)))
        '("summary" "token_estimate")))))

  (define protocol-prompt
    (string-append
     "You are one typed work cell inside nom's single session identity. "
     "Choose exactly one action per response. Use a built-in tool for a "
     "repository effect, nom_answer to finish, nom_question only when blocked, "
     "or nom_delegate only for genuinely independent typed work. A delegated "
     "cell begins with an empty context and receives nothing but the prompt "
     "you write for it, the way a function receives its arguments and not "
     "its caller's locals: anything it needs -- paths, findings, "
     "constraints -- has to be in that prompt or it will rediscover it at "
     "your expense. Tool "
     "arguments are proposals: the runtime validates types, policy, authority, "
     "preconditions, and exact adapter identity before execution. Never claim "
     "an effect occurred until its tool result is present. A rejected-response "
     "entry in the invocation-local continuation means the runtime refused "
     "your previous response for the stated reason and nothing was recorded "
     "from it: choose a different action rather than repeating that one. "
     "insufficient-cell-allocation in particular means this cell cannot fund "
     "a split, so do the work here instead of delegating."))

  (define fold-protocol-prompt
    (string-append
     "You are nom's deterministic context-folding function. Return exactly "
     "one nom_fold call. Summarize only the ordered nodes explicitly labeled "
     "as fold-source below. Retained context is background, not part of the "
     "summary. Preserve corrections, negative evidence, decisions, durable "
     "constraints, and provenance; do not claim current protocol state."))

  ;; The placeholder below is the whole point of this function, and it was
  ;; unreachable: `utf8->string` substitutes U+FFFD rather than raising, so a
  ;; binary artifact -- a `read-file` on a PNG, say -- was decoded into
  ;; replacement characters and inlined into the prompt, one character per
  ;; byte, instead of being summarized in a few dozen. That is billed context
  ;; spent on nothing. `utf8->text` refuses, so the guard now fires.
  (define (artifact-text store reference)
    (let ([bytes (read-artifact store reference)])
      (guard
          [condition
           (else
            (string-append
             "[binary artifact sha256="
             (artifact-ref-digest reference)
             " bytes="
             (number->string (artifact-ref-length reference))
             "]"))]
        (utf8->text bytes))))

  (define (claim-artifact! seen reference)
    (let ([digest (artifact-ref-digest reference)])
      (if (hashtable-ref seen digest #f)
          #f
          (begin
            (hashtable-set! seen digest #t)
            #t))))

  (define (artifact-text-once store reference seen)
    (if (claim-artifact! seen reference)
        (artifact-text store reference)
        (string-append
         "[nom artifact already rendered sha256="
         (artifact-ref-digest reference)
         "]")))

  (define (artifact-text/linked store reference seen)
    (if (not (claim-artifact! seen reference))
        (string-append
         "[nom artifact already rendered sha256="
         (artifact-ref-digest reference)
         "]")
        (let ([text (artifact-text store reference)])
          (guard
              [condition (else text)]
            (let* ([datum (read-canonical text)]
                   [output-entry
                    (and
                     (list? datum)
                     (>= (length datum) 2)
                     (eq? (car datum) 'effect-receipt)
                     (assq 'output (cddr datum)))]
                   [linked
                    (and
                     output-entry
                     (= (length output-entry) 2)
                     (artifact-ref? (cadr output-entry))
                     (cadr output-entry))])
              (if (not linked)
                  text
                  (string-append
                   text
                   "\n[nom tool output "
                   (artifact-ref-digest linked)
                   " mime="
                   (artifact-ref-mime linked)
                   " bytes="
                   (number->string (artifact-ref-length linked))
                   "]\n"
                   (artifact-text-once store linked seen))))))))

  (define (prompt-message role content)
    `(prompt-message ,role ,content))

  ;; An assistant node whose cited artifact is a projected OpenAI turn --
  ;; {role, content, tool_calls[, reasoning_content]} as JSON -- replays
  ;; natively: the model sees its own prior calls in the exact
  ;; Chat-Completions shape it was post-trained on, instead of a canonical
  ;; fence describing them. Everything else (user messages, receipts,
  ;; summaries, scripted turns) stays fenced; a native replay is emitted only
  ;; for openai-chat routes, because the canonical wire format cannot carry a
  ;; JSON object inside its durable data language.
  ;;
  ;; Control turns -- nom_answer, nom_question, nom_delegate -- are consumed
  ;; by the reducer rather than by effects, so no tool message will ever
  ;; follow them; they replay as fences, because a native tool_calls turn
  ;; demands native answers that will never come.
  (define control-tool-names '("nom_answer" "nom_question" "nom_delegate"))

  ;; The provider's own tool_call ids, in decode order, for a projected turn.
  ;; Absent or malformed fields yield '() rather than raising: history is
  ;; durable data written by many provider generations, and one malformed
  ;; turn must degrade to a fence, never poison every future compile of the
  ;; lineage.
  (define (turn-call-ids object)
    (let ([calls (json-object-ref object "tool_calls" json-null)])
      (if (json-array? calls)
          (filter
           string?
           (map
            (lambda (call)
              (and (json-object? call)
                   (json-object-ref call "id" #f)))
            (json-array-values calls)))
          '())))

  (define (native-turn route store segment)
    (match-tagged-list segment
                       [(context-segment id kind reference author trust roles provenance)
                        (and
                         (string=?
                          (entity-field route 'api-format) "openai-chat-v1")
                         (eq? kind 'assistant-message)
                         (string=? (artifact-ref-mime reference) "application/json")
                         (guard [condition (else #f)]
                           (let* ([object
                                   (json-read
                                    (utf8->string (read-artifact store reference)))])
                             (and (json-object? object)
                                  (equal? (json-object-ref object "role") "assistant")
                                  ;; Control turns are consumed by the reducer rather than
                                  ;; by effects, so no tool message will ever follow them;
                                  ;; they replay as fences, because a native tool_calls turn
                                  ;; demands native answers that will never come. See
                                  ;; control-tool-names above.
                                  (not
                                   (exists
                                    (lambda (call)
                                      (member
                                       (json-object-ref
                                        (json-object-ref call "function"
                                                         (make-json-object '()))
                                        "name" "")
                                       control-tool-names))
                                    (json-array-values
                                     (json-object-ref
                                      object "tool_calls" (make-json-array '())))))
                                  object))))]
                       [else #f]))

  (define (native-message object)
    `(native-message ,object))

  ;; Remove the first `equal?' occurrence of x. Consuming one member per
  ;; result is what lets duplicated call ids pair correctly.
  (define (delete-first x lst)
    (cond
     [(null? lst) '()]
     [(equal? x (car lst)) (cdr lst)]
     [else (cons (car lst) (delete-first x (cdr lst)))]))

  ;; Native replay is planned before anything renders. A single ordered walk
  ;; pairs each projected assistant turn with the tool results that follow it
  ;; and records decisions under segment id; rendering then consults that plan
  ;; per segment, so what reaches the wire is a pure function of the segment
  ;; sequence rather than of traversal order. Chez does not promise the order
  ;; in which `map' applies its procedure, and a queue threaded through it
  ;; broke exactly there (offline green, live broken on thinking endpoints
  ;; that enforce tool_call_id adjacency).
  ;;
  ;; Groups commit atomically. A turn opens a group; each immediately
  ;; following tool-result consumes one pending call id; any other segment --
  ;; another assistant turn, a pin, an errored result, end of input -- closes
  ;; it. Only a group whose pending list drained completely commits its
  ;; role-tool answers; otherwise the turn fences AND none of its partial
  ;; answers commit, because a wire carrying some answers of a fenced turn
  ;; would itself be illegal ("tool message without preceding tool_calls").
  ;; Error mending upstream may drop failed receipts; this is where the
  ;; surviving shape is made legal rather than assumed.
  (define (plan-native-wire route store segments)
    (define (close-group! plan open-id answered left)
      (cond
       [(not open-id) (void)]
       [(null? left)
        ;; Complete: the turn replays natively and every paired result
        ;; answers its exact call id.
        (for-each
         (lambda (pair)
           (hashtable-set! plan (car pair) `(native-tool ,(cdr pair))))
         answered)]
       [else
        ;; Incomplete: fence the turn and discard partial answers.
        (hashtable-set! plan open-id 'fence)]))
    (let ([plan (make-hashtable string-hash string=?)])
      (let walk ([rest segments]
                 [open-id #f]
                 [left '()]
                 [answered '()])
        (if (null? rest)
            (begin
              (close-group! plan open-id answered left)
              plan)
            (match-tagged-list (car rest)
                               [(context-segment id kind reference author trust roles provenance)
                                (cond
                                 [(eq? kind 'assistant-message)
                                  (close-group! plan open-id answered left)
                                  (let ([turn (native-turn route store (car rest))])
                                    (if turn
                                        (let ([ids (turn-call-ids turn)])
                                          (hashtable-set! plan id `(native-turn ,turn))
                                          (walk (cdr rest) id ids '()))
                                        (begin
                                          (hashtable-set! plan id 'fence)
                                          (walk (cdr rest) #f '() '()))))]
                                 [(and (eq? kind 'tool-result) (pair? left))
                                  (let ([call-id (car left)])
                                    (walk (cdr rest) open-id (delete-first call-id left)
                                          (cons (cons id call-id) answered)))]
                                 ;; An unpaired result (its turn was dropped upstream), or any
                                 ;; other segment: closes whatever group is open.
                                 [else
                                  (close-group! plan open-id answered left)
                                  (walk (cdr rest) #f '() '())])]
                               [else
                                (close-group! plan open-id answered left)
                                (walk (cdr rest) #f '() '())])))))

  ;; Render one history segment from the precomputed wire plan. Tool results
  ;; paired by the plan answer their call as role-tool messages carrying the
  ;; receipt envelope's rendered content; everything else renders exactly as
  ;; planned, whatever order the caller visits segments in.
  (define (context-message store seen plan segment purpose)
    (match-tagged-list segment
                       [(context-segment id kind reference author trust roles provenance)
                        (let ([decision (hashtable-ref plan id 'fence)])
                          (match-tagged-list decision
                                             [(native-turn object) (native-message object)]
                                             [(native-tool call-id)
                                              (native-message
                                               (jobject
                                                (list "role" "tool")
                                                (list "tool_call_id" call-id)
                                                (list "content"
                                                      (segment-content store segment purpose seen))))]
                                             [else
                                              (segment-message store segment purpose seen)]))]
                       [else (segment-message store segment purpose seen)]))

  (define (artifact-references value)
    (let visit ([value value] [seen '()] [result '()])
      (cond
       [(artifact-ref? value)
        (let ([digest (artifact-ref-digest value)])
          (if (member digest seen)
              (values seen result)
              (values
               (cons digest seen)
               (cons value result))))]
       [(pair? value)
        (let loop ([rest value] [seen seen] [result result])
          (if (null? rest)
              (values seen result)
              (let-values
                  ([(next-seen next-result)
                    (visit (car rest) seen result)])
                (loop (cdr rest) next-seen next-result))))]
       [else (values seen result)])))

  (define (render-view store label value expand-artifacts? seen)
    (let-values
        ([(discovered references)
          (if expand-artifacts?
              (artifact-references value)
              (values '() '()))])
      (string-append
       label
       "\n"
       (canonical-string value)
       (apply
        string-append
        (map
         (lambda (reference)
           (string-append
            "\n[nom referenced artifact "
            (artifact-ref-digest reference)
            " mime="
            (artifact-ref-mime reference)
            " bytes="
            (number->string (artifact-ref-length reference))
            "]\n"
            (artifact-text-once store reference seen)))
         (reverse references))))))

  ;; A segment message used to be the canonical metadata line, a bare newline,
  ;; and then the artifact text. That framing is forgeable: the body is raw
  ;; text, so content read through the auto-approved `read-file` tool that
  ;; includes its own `(nom-context-segment ...)` line is byte-indistinguishable
  ;; from a genuine header and can claim `(trust user)` for repository content.
  ;; Nothing downstream can then separate an operator instruction from data,
  ;; which is the precondition for every injection-driven attack on the rest of
  ;; the authority chain.
  ;;
  ;; Choosing a rarer delimiter is not a fix, because adversarial content can
  ;; contain any delimiter that is chosen in advance. Escaping the body into a
  ;; string literal is a fix, and was rejected for a different reason: it turns
  ;; every source file the model reads into one line of `\n` escapes, and the
  ;; readability of that body is the product here.
  ;;
  ;; The fence is instead derived from the SHA-256 of the composed body. It is a
  ;; function of the bytes, so replay recomputes it exactly and determinism is
  ;; preserved. It cannot be forged because forging requires the body to contain
  ;; its own digest: an attacker who wants to close this fence early must write
  ;; content whose hash appears inside that same content. That is a preimage
  ;; problem, not a guessing problem, and it does not weaken when the body
  ;; splices in linked artifacts -- the hash covers the composition, not any one
  ;; artifact, so controlling one spliced file is not enough either.
  (define context-fence-length 32)

  (define (body-fence body)
    (string-append
     "nom-"
     (substring
      (sha256-hex (string->utf8 body))
      0
      context-fence-length)))

  (define (segment-content store segment purpose seen)
    (let* ([kind (list-ref segment 2)]
           [reference (list-ref segment 3)]
           [body (artifact-text/linked store reference seen)]
           [fence (body-fence body)]
           [metadata
            `(nom-context-segment
              1
              (purpose ,purpose)
              (node ,(list-ref segment 1))
              (kind ,kind)
              (artifact ,reference)
              (author ,(list-ref segment 4))
              (trust ,(list-ref segment 5))
              (roles ,(list-ref segment 6))
              (provenance ,(list-ref segment 7))
              (fence ,fence))])
      (string-append
       (canonical-string metadata)
       "\n"
       fence
       " begin\n"
       body
       "\n"
       fence
       " end")))

  (define (segment-message store segment purpose seen . maybe-role)
    (let* ([roles (list-ref segment 6)]
           [role
            (if (pair? maybe-role)
                (car maybe-role)
                (cond
                 [(memq 'assistant roles) 'assistant]
                 [(memq 'tool roles) 'user]
                 [else 'user]))])
      (prompt-message
       role
       (segment-content store segment purpose seen))))

  (define (entity->segment node)
    `(context-segment
      ,(entity-id node)
      ,(entity-field node 'segment-kind)
      ,(entity-field node 'artifact)
      ,(entity-field node 'author)
      ,(entity-field node 'trust)
      ,(entity-field node 'roles)
      ,(entity-field node 'provenance)))

  (define (provider-fold-data state provider)
    (let* ([fold
            (and
             (eq? (entity-field provider 'consumer-kind)
                  'fold-generation)
             (state-entity
              state
              'fold-request
              (entity-field provider 'consumer-id)))]
           [source (and fold (fold-request-source fold))]
           [validation
            (and source (validate-fold-source state source))]
           [nodes
            (and
             validation
             (eq? (car validation) 'valid)
             (map
              (lambda (node-id)
                (state-entity state 'context-node node-id))
              (fold-source-nodes source)))])
      (ensure 'compile-provider-request!
              (and fold source
                   validation
                   (eq? (car validation) 'valid)
                   (for-all entity? nodes))
              "fold source is missing or stale"
              (and fold (entity-id fold))
              validation)
      (values
       source
       nodes
       (fold-covered-pin-view state source))))

  ;; The file-operation block appended to a fold summary, bounded by what is
  ;; left of the candidate limit after the model's own bytes. Paths are added
  ;; until they no longer fit, then the tags are closed; a budget too small for
  ;; a section omits it. research/FOLD-FILE-OPERATIONS.md.
  (define (fold-file-operation-block reads writes budget)
    (define (bytes text)
      (bytevector-length (string->utf8 text)))
    (define (render tag paths)
      (string-append
       tag
       "\n"
       (apply
        string-append
        (map (lambda (path) (string-append path "\n")) paths))
       "</"
       (substring tag 1 (string-length tag))
       "\n"))
    ;; (values text remaining-budget)
    (define (section tag paths budget)
      (let* ([open (string-append tag "\n")]
             [close (string-append "</" (substring tag 1 (string-length tag)) "\n")]
             [fixed (+ (bytes open) (bytes close))])
        (if (> fixed budget)
            (values "" budget)
            (let loop ([rest paths] [used fixed] [kept '()])
              (if (null? rest)
                  (values (render tag (reverse kept)) (- budget used))
                  (let ([line (string-append (car rest) "\n")])
                    (if (<= (+ used (bytes line)) budget)
                        (loop
                         (cdr rest)
                         (+ used (bytes line))
                         (cons (car rest) kept))
                        (values (render tag (reverse kept)) (- budget used)))))))))
    (let-values ([(read-text remaining)
                  (if (null? reads)
                      (values "" budget)
                      (section "<read-files>" reads budget))])
      (string-append
       read-text
       (if (null? writes)
           ""
           (let-values ([(write-text _)
                         (section "<modified-files>" writes remaining)])
             write-text)))))

  ;; A fold candidate's artifact gains the file-operation lists before it is
  ;; published, so the model reads them back as part of the summary on every
  ;; later turn. This is the one place a summary artifact is not exactly the
  ;; model's bytes, and it is deliberate: the block is nom's statement about
  ;; the fold, not the model's. research/FOLD-FILE-OPERATIONS.md.
  (define (augment-fold-candidate store state provider parsed)
    (match-tagged-list
     parsed
     [(fold-candidate artifact estimate)
      (let* ([fold
              (and
               (eq? (entity-field provider 'consumer-kind) 'fold-generation)
               (state-entity
                state
                'fold-request
                (entity-field provider 'consumer-id)))]
             [source (and fold (fold-request-source fold))])
        (if (not source)
            parsed
            (let-values ([(reads writes) (fold-source-file-lists state source)])
              (if (and (null? reads) (null? writes))
                  parsed
                  ;; The bound is the source's recorded limits, not the route's
                  ;; current policy: a configuration revision can reuse a route
                  ;; id with a different candidate bound, and `activate-fold'
                  ;; enforces the source's. And the append must leave the
                  ;; candidate reductive against its source, or a model
                  ;; re-emitting the same summary is refused every time.
                  (let* ([body (artifact-text store artifact)]
                         [body-bytes (bytevector-length (string->utf8 body))]
                         [candidate-maximum
                          (fold-limits-candidate-bytes
                           (fold-source-limits source))]
                         [source-bytes
                          (apply
                           + 0
                           (map
                            (lambda (id)
                              (let ([node
                                     (state-entity state 'context-node id)])
                                (if node
                                    (entity-field node 'token-estimate)
                                    0)))
                            (fold-source-nodes source)))]
                         [budget
                          (min (- candidate-maximum body-bytes)
                               (- source-bytes body-bytes 1))]
                         [block
                          (fold-file-operation-block
                           reads writes (max 0 budget))])
                    (if (string=? block "")
                        parsed
                        (let* ([bytes
                                (string->utf8 (string-append body block))]
                               [published
                                (publish-artifact!
                                 store text-mime bytes candidate-maximum)])
                          `(fold-candidate
                            ,published ,(bytevector-length bytes)))))))))]
     [else parsed]))

  ;; A prompt is a projection of (store, state, context-spec) chosen by a
  ;; context-projection descriptor. The descriptor replaces the bare `fold?`
  ;; boolean so that "which projection renders this request" is a first-class
  ;; value rather than a flag. There are two projections today -- work and
  ;; fold -- and adding one (retrieval, recency-plus-pins, full-history) is the
  ;; seam ASSUMPTIONS.md A3 widens. The selection of the stable node-view lives
  ;; upstream in compile-context-spec; that interface is specified in
  ;; backbone/PROMPT_PROJECTION.md.
  (define (make-work-projection) '(context-projection work))
  (define (make-fold-projection) '(context-projection fold))

  (define (projection-fold? projection)
    (ensure 'projection-fold?
            (and (list? projection)
                 (eq? (car projection) 'context-projection)
                 (memq (cadr projection) '(work fold)))
            "invalid context projection"
            projection)
    (eq? (cadr projection) 'fold))

  (define (compile-prompt store state context-spec route projection provider)
    (let* ([fold? (projection-fold? projection)]
           [seen (make-hashtable string-hash string=?)]
           [session
            (state-entity
             state 'session (state-session-id state))]
           [segments (context-spec-nodes context-spec)]
           ;; Rendering order is load-bearing twice over: `seen' dedups
           ;; artifact text across segments, and a native turn must precede
           ;; its answers on the wire. An explicit walk fixes both; `map'
           ;; does not promise the order it applies its procedure in, and
           ;; mutating `seen' inside one made request bytes depend on that
           ;; order.
           [native-route?
            (string=?
             (entity-field route 'api-format) "openai-chat-v1")]
           [wire-plan
            (if native-route?
                (plan-native-wire route store segments)
                (make-hashtable string-hash string=?))]
           [init
            (artifact-text-once
             store
             (entity-field session 'init-artifact)
             seen)]
           [stable
            (cons
             (prompt-message
              'system
              (string-append
               init
               "\n\n"
               (if fold?
                   fold-protocol-prompt
                   protocol-prompt)))
             (let loop ([rest segments] [messages '()])
               (if (null? rest)
                   (reverse messages)
                   (loop
                    (cdr rest)
                    (cons
                     (context-message
                      store seen wire-plan (car rest)
                      (if fold? 'retained-context 'shared-context))
                     messages)))))]
           [pins (context-spec-pins context-spec)]
           [protocol (context-spec-protocol context-spec)]
           [stimulus-reference (context-spec-stimulus context-spec)]
           [tail (context-spec-tail context-spec)]
           [dynamic
            (if fold?
                (let-values
                    ([(source nodes covered-pins)
                      (provider-fold-data state provider)])
                  (cons
                   (prompt-message
                    'system
                    (string-append
                     (render-view
                      store
                      "[nom exact fold binding]"
                      source
                      #f
                      seen)
                     "\n"
                     (render-view
                      store
                      "[nom covered pins]"
                      covered-pins
                      #t
                      seen)))
                   (map
                    (lambda (node)
                      (segment-message
                       store
                       (entity->segment node)
                       'fold-source
                       seen
                       'user))
                    nodes)))
                (let ([stimulus-message
                       (if (and
                            (list? stimulus-reference)
                            (= (length stimulus-reference) 8)
                            (eq?
                             (car stimulus-reference)
                             'context-segment))
                           ;; A delegated child's stimulus is its parent's
                           ;; delegate announcement -- an assistant-kind
                           ;; node. Left in assistant voice it would end
                           ;; the request mid-turn, which thinking-mode
                           ;; endpoints reject without the turn's
                           ;; reasoning_content; and a stimulus is
                           ;; something to respond TO, which is user
                           ;; semantics everywhere else on this wire
                           ;; (fold sources above, tool results below).
                           (segment-message
                            store
                            stimulus-reference
                            'work-stimulus
                            seen
                            'user)
                           (prompt-message
                            'user
                            (if stimulus-reference
                                (render-view
                                 store "[nom work stimulus]"
                                 stimulus-reference
                                 #t
                                 seen)
                                "")))])
                  (list
                   (prompt-message
                    'system
                    (string-append
                     (render-view
                      store "[nom exact pins]" pins #t seen)
                     "\n"
                     (render-view
                      store
                      "[nom unresolved protocol]"
                      protocol
                      #f
                      seen)))
                   (prompt-message
                    (cadr stimulus-message)
                    (string-append
                     (caddr stimulus-message)
                     (if (null? tail)
                         ""
                         (string-append
                          "\n"
                          (render-view
                           store
                           "[nom invocation-local continuation]"
                           tail
                           #t
                           seen))))))))])
      `(compiled-prompt 1 ,stable ,dynamic)))

  (define (prompt-stable prompt)
    (list-ref prompt 2))

  (define (prompt-dynamic prompt)
    (list-ref prompt 3))

  (define (message->json message)
    (if (eq? (car message) 'native-message)
        ;; A projected OpenAI turn replays verbatim: role, content,
        ;; tool_calls, and -- presence-conditionally -- reasoning_content
        ;; are exactly what the provider emitted for this turn.
        (cadr message)
        (jobject
         (list "role" (symbol->string (cadr message)))
         (list "content" (caddr message)))))

  (define (route-tools-json route fold?)
    (make-json-array
     (if fold?
         (list (fold-tool route))
         (append
          (map
           (lambda (tool)
             (builtin-tool-schema route tool))
           (entity-field route 'tools))
          (list
           (answer-tool route)
           (question-tool route)
           (delegation-tool route))))))

  (define (openai-request route prompt fold?)
    (jobject
     (list "model" (entity-field route 'model))
     (list
      "messages"
      (make-json-array
       (map
        message->json
        (append
         (prompt-stable prompt)
         (prompt-dynamic prompt)))))
     (list "tools" (route-tools-json route fold?))
     (list "tool_choice" "auto")
     (list "parallel_tool_calls" #f)
     (list "max_tokens" (entity-field route 'output-limit))))

  (define (canonical-request route prompt fold?)
    `(nom-provider-request
      1
      (model ,(entity-field route 'model))
      (output-limit ,(entity-field route 'output-limit))
      (tools
       ,(if fold?
            '(nom-fold)
            (append
             (entity-field route 'tools)
             '(nom-answer nom-question nom-delegate))))
      ,prompt))

  (define (serialize-request route prompt fold?)
    (let ([format (entity-field route 'api-format)])
      (cond
       [(string=? format "openai-chat-v1")
        (values
         (json-write-bytes (openai-request route prompt fold?))
         "application/json"
         (json-write-bytes
          (jobject
           (list
            "messages"
            (make-json-array
             (map message->json (prompt-stable prompt))))
           (list "tools" (route-tools-json route fold?)))))]
       [(string=? format "nom-canonical-v1")
        (values
         (canonical-bytes (canonical-request route prompt fold?))
         "application/vnd.nom.provider-request"
         (canonical-bytes
          `(stable-prompt
            1
            ,(prompt-stable prompt)
            ,(if fold?
                 '(nom-fold)
                 (append
                  (entity-field route 'tools)
                  '(nom-answer nom-question nom-delegate))))))]
       [else
        (error 'compile-provider-request!
               "unsupported provider API format"
               format)])))

  (define (find-route-by-id state route-id)
    (let ([route (state-entity state 'route route-id)])
      (ensure 'compile-provider-request!
              route
              "unknown route revision"
              route-id)
      route))

  (define (parse-compile-obligation obligation)
    (let ([payload (obligation-payload obligation)])
      (ensure 'compile-provider-request!
              (and (list? payload)
                   (= (length payload) 8)
                   (eq? (car payload) 'provider))
              "invalid compile obligation payload"
              payload)
      payload))

  (define (compile-provider-material store state obligation adapter)
    (ensure 'compile-provider-request!
            (and (obligation? obligation)
                 (eq? (obligation-state obligation) 'ready)
                 (eq? (obligation-kind obligation)
                      'compile-provider-request))
            "expected ready compile obligation"
            obligation)
    (ensure 'compile-provider-request!
            (provider-adapter? adapter)
            "invalid provider adapter")
    (let* ([payload (parse-compile-obligation obligation)]
           [provider-id (list-ref payload 1)]
           [scope (list-ref payload 2)]
           [route (find-route-by-id state (list-ref payload 3))]
           [lineage (list-ref payload 4)]
           [requested-head (list-ref payload 5)]
           [stimulus (list-ref payload 6)]
           [tail (list-ref payload 7)]
           [provider
            (state-entity state 'provider-attempt provider-id)])
      (ensure 'compile-provider-request!
              (and
               provider
               route
               (equal?
                (provider-adapter-identity adapter)
                (entity-field route 'adapter))
               (equal?
                (provider-adapter-identity adapter)
                (entity-field provider 'adapter)))
              "live adapter identity does not match immutable route generation"
              (provider-adapter-identity adapter)
              (and route (entity-field route 'adapter)))
      (let* ([head
              (resolve-context-head
               state lineage requested-head)]
             [fold?
              (eq? (entity-field provider 'consumer-kind)
                   'fold-generation)]
             [context-spec
              (compile-context-spec
               store state lineage head scope route stimulus tail)]
             [prompt
              (compile-prompt
               store
               state
               context-spec
               route
               (if fold? (make-fold-projection) (make-work-projection))
               provider)]
             [policy (entity-field route 'context-policy)]
             [usable
              (context-policy-usable-input
               policy (entity-field route 'output-limit))])
        (let-values
            ([(request-bytes mime prefix-bytes)
              (serialize-request route prompt fold?)])
          (values
           provider
           route
           context-spec
           request-bytes
           mime
           prefix-bytes
           fold?
           usable)))))

  (define (provider-request-size store state obligation adapter)
    (let-values
        ([(provider route context-spec request-bytes mime prefix-bytes
                    fold? usable)
          (compile-provider-material store state obligation adapter)])
      (bytevector-length request-bytes)))

  (define (provider-context-size store state route scope lineage head)
    (require-id 'provider-context-size scope)
    (require-id 'provider-context-size lineage)
    (let* ([context-spec
            (compile-context-spec
             store state lineage head scope route #f '())]
           [prompt
            (compile-prompt
             store state context-spec route (make-work-projection) #f)])
      (let-values
          ([(request-bytes mime prefix-bytes)
            (serialize-request route prompt #f)])
        (bytevector-length request-bytes))))

  ;; A route is admissible where its selection's requirements are satisfied.
  ;;
  ;; The summary arithmetic below is a coeffect of `selection-summarized' and
  ;; of nothing else: it proves that a route which will compact its own history
  ;; has bounds under which a legal split exists. Applying it to a route that
  ;; selects a bounded window instead was BONE-18's refusal levied on a
  ;; configuration that cannot suffer BONE-18 -- a harness more specific than
  ;; necessary, refusing a route for failing a promise it never made. What
  ;; every route owes is the universal check: the part of the prompt no
  ;; selection can shrink must leave room for a stimulus.
  ;; Two numbers the capacity arithmetic needs, named because they were
  ;; written four times as bare literals inside one `let*' and their
  ;; rationale lived only in a paragraph above the first use.
  ;;
  ;; A serialized node costs more than its bytes: role, author and
  ;; provenance framing ride along. That overhead used to be charged per
  ;; node at 256 bytes times a node bound -- which is what a node bound was
  ;; really for. With the bound gone the node count is unbounded, so the
  ;; allowance is charged against the byte budget instead, at an eighth of
  ;; it: the same 256-per-node figure at a 2 KB average node. Unlike a node
  ;; cap it degrades gracefully -- a history of many small nodes eats more
  ;; of the allowance rather than being refused outright. This feeds startup
  ;; validation only (it can reject a misconfigured route, never a fold), so
  ;; erring wide costs nothing at run time.
  (define framing-overhead-divisor 8)

  ;; Slack for the envelope around a folded history: the JSON scaffolding,
  ;; the role markers and the segment separators that wrap the bytes the
  ;; bounds actually count. Startup arithmetic only, same as above.
  (define envelope-slack-bytes 2048)

  (define (validate-provider-capacity! store state)
    (ensure 'validate-provider-capacity!
            (store? store)
            "invalid store")
    (let* ([session
            (state-entity
             state 'session (state-session-id state))]
           [scope
            (and
             session
             (find
              (lambda (candidate)
                (and
                 (eq? (entity-state candidate) 'active)
                 (not (entity-field candidate 'parent))))
              (state-entities state 'scope)))])
      (ensure 'validate-provider-capacity!
              (and session scope)
              "capacity validation requires an initialized session")
      (for-each
       (lambda (route)
         (let* ([context-spec
                 (compile-static-context-spec
                  state
                  (entity-field session 'lineage)
                  (entity-id scope)
                  route)]
                [prompt
                 (compile-prompt
                  store state context-spec route (make-work-projection) #f)]
                [policy (entity-field route 'context-policy)]
                [trigger
                 (context-policy-fold-trigger
                  policy
                  (entity-field route 'output-limit))])
           (let-values
               ([(request-bytes mime prefix-bytes)
                 (serialize-request route prompt #f)])
             (let* ([static-size (bytevector-length request-bytes)]
                    [usable
                     (context-policy-usable-input
                      policy
                      (entity-field route 'output-limit))]
                    [limits (context-policy-fold-limits policy)]
                    ;; Read the three bounds once, by name. Every later
                    ;; use in this block is one of these bindings; see
                    ;; `fold-limits-source-bytes' in context.sls for why
                    ;; positional reads of this datum are forbidden.
                    [source-bound (fold-limits-source-bytes limits)]
                    [candidate-bound (fold-limits-candidate-bytes limits)]
                    [tail-reserve (fold-limits-tail-reserve-bytes limits)]
                    ;; See `framing-overhead-divisor' above for why an
                    ;; eighth.
                    [framing
                     (lambda (bytes)
                       (quotient bytes framing-overhead-divisor))]
                    [source-envelope
                     (+ source-bound
                        (framing source-bound)
                        envelope-slack-bytes)]
                    [post-fold-envelope
                     (+ candidate-bound
                        tail-reserve
                        (framing tail-reserve)
                        envelope-slack-bytes)])
               ;; Every route, whatever it selects: the part of the prompt
               ;; that no selection can shrink -- INIT, pins, the tool
               ;; protocol -- has to leave room for a stimulus. This was
               ;; previously implied by the fold boundary check below, which
               ;; is strictly stronger and which only routes that summarise
               ;; actually owe.
               (ensure 'validate-provider-capacity!
                       (< static-size usable)
                       "nonfoldable INIT/pins/tool protocol exceeds usable context"
                       (entity-id route)
                       static-size
                       usable)
               (when (selection-requires?
                      (entity-field route 'selection) 'summary-capacity)
                 (ensure 'validate-provider-capacity!
                         (<= static-size trigger)
                         "nonfoldable INIT/pins/tool protocol exceeds route fold boundary"
                         (entity-id route)
                         static-size
                         trigger)
                 (ensure 'validate-provider-capacity!
                         (<= (+ static-size source-envelope) usable)
                         "fold source bound cannot fit beside static context"
                         (entity-id route)
                         static-size
                         source-envelope
                         usable)
                 (ensure 'validate-provider-capacity!
                         (<= (+ static-size post-fold-envelope) usable)
                         "summary/tail-reserve bound cannot fit beside static context"
                         (entity-id route)
                         static-size
                         post-fold-envelope
                         usable)
                 ;; `bounded-prefix` stops at the first node that would exceed
                 ;; the source bound, so a source bound smaller than one segment
                 ;; means a single maximal tool result at the head of the
                 ;; candidates yields an empty prefix -- and the fold reports
                 ;; nothing foldable, permanently, however long the history
                 ;; grows. A route configured that way cannot compact itself,
                 ;; which is worse than one that refuses to start.
                 ;;
                 ;; One segment is not the right unit, though: it is what the
                 ;; prefix must be able to *hold*, not how far it must *reach*.
                 ;; The prefix is only useful as far as its last protocol-closed
                 ;; node, and closed nodes are one turn apart -- a whole turn is
                 ;; `calls * segment + output`, several times a segment. A source
                 ;; bound landing between the two admits every node it is offered
                 ;; and still stops short of the first node it could split at, so
                 ;; `select-fold-source` reports `no-protocol-closed-source`
                 ;; forever while every byte bound sits well inside its limit.
                 ;;
                 ;; The split-window check below does not cover this. It proves a
                 ;; closed node falls in `[path - rebase, source]` once the path
                 ;; is long enough for that window to be a turn wide, and says
                 ;; nothing about the case the window is `[0, source]` -- a path
                 ;; shorter than the rebase bound, where reaching the first closed
                 ;; node is the whole requirement. The two are independent, and a
                 ;; route can satisfy the window and fail this: solving the
                 ;; segment limit from the window makes the window hold with
                 ;; equality whatever the bounds are, so it constrains their sum
                 ;; and never the source alone.
                 (ensure 'validate-provider-capacity!
                         (>= source-bound (route-turn-limit route))
                         "fold source bound cannot reach the first split point"
                         (entity-id route)
                         source-bound
                         (route-turn-limit route))
                 ;; Holding one segment is still not enough to guarantee a
                 ;; legal split, and this is the check the wedge got through.
                 ;;
                 ;; Split points are protocol-closed nodes, one turn apart at
                 ;; most (`route-turn-limit`), and a split at a node whose
                 ;; prefix is `p` needs `p` inside the source bound and the
                 ;; remaining `path - p` inside the rebase bound. So a legal
                 ;; split exists for certain only when some closed node has to
                 ;; fall in `[path - rebase, source]` -- that is, when the
                 ;; window is at least a whole turn wide. `path` is bounded by
                 ;; the ceiling a request is refused at plus the turn already in
                 ;; flight when it was crossed, which is the sum below.
                 ;;
                 ;; `route-segment-limit` is solved from this inequality, so a
                 ;; route whose fold bounds are large enough for its window
                 ;; satisfies it by construction. What is left here is the case
                 ;; where they are not: the solution comes out at or below zero,
                 ;; the segment limit clamps, and the route cannot fold every
                 ;; history it is able to accumulate. Such a route folds for a
                 ;; while and then, on a history that closes in the wrong two
                 ;; places, stops folding for good -- silently, because a
                 ;; refused fold is skipped. Refusing it at startup is the
                 ;; whole point of finding that out arithmetically.
                 (let* ([turn (route-turn-limit route)]
                        [ceiling
                         (let ([allowance (route-context-allowance route)])
                           (if (positive? allowance) allowance trigger))])
                   (ensure 'validate-provider-capacity!
                           (>= (+ source-bound tail-reserve)
                               (+ ceiling turn turn))
                           "fold bounds admit a history with no legal split"
                           (entity-id route)
                           source-bound
                           tail-reserve
                           ceiling
                           turn)))))))
       (filter
        (lambda (route)
          (eq? (entity-state route) 'active))
        (state-entities state 'route)))
      #t))

  (define (compile-provider-request! store state obligation adapter)
    (let-values
        ([(provider route context-spec request-bytes mime prefix-bytes
                    fold? usable)
          (compile-provider-material store state obligation adapter)])
      (let* ([maximum-input (bytevector-length request-bytes)]
             [_window
              (ensure 'compile-provider-request!
                      (<= maximum-input usable)
                      "compiled request exceeds usable context window"
                      maximum-input
                      usable)]
             [reference
              (publish-artifact!
               store mime request-bytes
               (bytevector-length request-bytes))]
             [prefix-key
              (make-physical-prefix-key
               (provider-adapter-id adapter)
               (provider-adapter-configuration-id adapter)
               (entity-field route 'endpoint-scope)
               (provider-adapter-tenant adapter)
               (provider-adapter-region adapter)
               (entity-field route 'model)
               (entity-field route 'api-format)
               prefix-bytes)]
             [reservation
              (route-reservation route maximum-input)])
        (make-provider-preparation
         (entity-id provider)
         reference
         prefix-key
         (provider-adapter-identity adapter)
         (derived-id 'reservation (entity-id provider))
         reservation
         (context-spec-logical-digest context-spec)))))

  (define-record-type script
    (fields (mutable entries) lock))

  (define (script-pop! value provider-id)
    (mutex-acquire (script-lock value))
    (dynamic-wind
        (lambda () (void))
        (lambda ()
          (let ([entries (script-entries value)])
            (let ([keyed
                   (find
                    (lambda (entry)
                      (and (list? entry)
                           (= (length entry) 3)
                           (eq? (car entry) 'for)
                           (string? (cadr entry))
                           (string=? (cadr entry) provider-id)))
                    entries)])
              (cond
               [keyed
                (script-entries-set!
                 value
                 (remp (lambda (entry) (eq? entry keyed)) entries))
                (caddr keyed)]
               [(null? entries) '(failed script-exhausted)]
               [(and (list? (car entries))
                     (pair? (car entries))
                     (eq? (caar entries) 'for))
                '(failed script-missing-provider)]
               [else
                (script-entries-set! value (cdr entries))
                (car entries)]))))
        (lambda () (mutex-release (script-lock value)))))

  (define (script-usage route request output-bytes)
    (let* ([input
            (artifact-ref-length
             (entity-field request 'request-artifact))]
           [output output-bytes]
           [cost (route-usage-cost route input 0 0 output)])
      `(usage ,input 0 0 ,output ,cost 0 (scripted))))

  (define text-mime "text/plain; charset=utf-8")

  (define (bounded-text-bytes who text maximum label)
    (ensure who
            (string? text)
            "provider text must be a string"
            label)
    (let ([bytes (string->utf8 text)])
      (ensure who
              (<= (bytevector-length bytes) maximum)
              "provider text exceeds its durable byte bound"
              label
              (bytevector-length bytes)
              maximum)
      bytes))

  (define (text-artifact-reference bytes)
    (make-artifact-ref
     (sha256-hex bytes)
     (bytevector-length bytes)
     text-mime))

  (define (publish-bounded-text! store who text maximum label)
    (let ([bytes (bounded-text-bytes who text maximum label)])
      (publish-artifact! store text-mime bytes maximum)))

  (define (publish-planned-artifacts! store planned)
    (for-each
     (lambda (entry)
       (match-tagged-list
        entry
        [(planned-artifact reference bytes)
         (let ([published
                (publish-artifact!
                 store
                 (artifact-ref-mime reference)
                 bytes
                 (artifact-ref-length reference))])
           (ensure 'openai-response
                   (equal? published reference)
                   "published artifact differs from validated reference"
                   reference
                   published))]
        [else
         (error 'openai-response
                "invalid planned artifact"
                entry)]))
     planned))

  (define (script-response store state provider entry)
    (let* ([route
            (find-route-by-id state (entity-field provider 'route))]
           [provider-id (entity-id provider)]
           [digest (domain-hash 'nom.script-response.v1 provider-id entry)])
      (define (terminal response output-length)
        (make-provider-execution
         (entity-field provider 'adapter)
         `(terminal
           (completed ,response)
           ,(script-usage route provider output-length))))
      (define (failed reason)
        (make-provider-execution
         (entity-field provider 'adapter)
         `(terminal (failed ,reason) unknown)))
      (guard
          [condition
           (else
            (failed
             `(invalid-script-response
               ,(condition-message condition))))]
        (match-tagged-list
         entry
         [(answer text)
          (let ([artifact
                 (publish-bounded-text!
                  store
                  'script-response
                  text
                  (route-segment-limit route)
                  'answer)])
            (terminal
             `(answer
               ,(derived-id 'message provider-id digest)
               ,artifact
               ())
             (artifact-ref-length artifact)))]
         [(tool tool arguments)
          (ensure 'script-response
                  (memq tool (entity-field route 'tools))
                  "scripted tool is not available on its route"
                  tool)
          (let* ([validated
                  (validate-tool-arguments
                   tool arguments (route-segment-limit route))]
                 [bytes (canonical-bytes entry)]
                 [maximum (* 2 (route-segment-limit route))])
            (ensure 'script-response
                    (<= (bytevector-length bytes) maximum)
                    "scripted tool response exceeds context segment bound"
                    (bytevector-length bytes)
                    maximum)
            (let ([raw
                   (publish-artifact!
                    store
                    "application/vnd.nom.scripted-response"
                    bytes
                    maximum)])
              (terminal
               `(tool
                 ,(derived-id 'proposal provider-id digest)
                 ,tool
                 1
                 ,raw
                 ,validated)
               (artifact-ref-length raw))))]
         [(question text)
          (let ([artifact
                 (publish-bounded-text!
                  store
                  'script-response
                  text
                  (route-segment-limit route)
                  'question)])
            (terminal
             `(question
               ,(derived-id 'question provider-id digest)
               ,(derived-id 'await provider-id digest)
               ,artifact)
             (artifact-ref-length artifact)))]
         [(delegate text kinds)
          (ensure 'script-response
                  (and
                   (pair? kinds)
                   (<= (length kinds) 8)
                   (for-all symbol? kinds)
                   (distinct-symbols? kinds))
                  "invalid scripted cell kinds"
                  kinds)
          (let ([artifact
                 (publish-bounded-text!
                  store
                  'script-response
                  text
                  (route-segment-limit route)
                  'delegation)])
            (terminal
             `(delegate
               ,(derived-id 'join provider-id digest)
               ,artifact
               ,kinds)
             (artifact-ref-length artifact)))]
         [(fold text estimate)
          ;; Same bound as the native decoder above. A scripted provider
          ;; that admits candidates the wire would refuse lets offline
          ;; suites pass on geometry no live model can produce -- which is
          ;; how the schema-bound bug reached a live session.
          (let ([maximum
                 (fold-limits-candidate-bytes
                  (context-policy-fold-limits
                   (entity-field route 'context-policy)))])
            (ensure 'script-response
                    (and
                     (integer? estimate)
                     (<= 1 estimate maximum))
                    "invalid scripted fold token estimate"
                    estimate
                    maximum)
            (let* ([artifact
                    (publish-bounded-text!
                     store
                     'script-response
                     text
                     maximum
                     'fold-summary)]
                   ;; The scripted path carries the file lists too, so an
                   ;; offline fold reads what a live one reads.
                   [candidate
                    (augment-fold-candidate
                     store state provider
                     `(fold-candidate ,artifact ,estimate))]
                   [augmented (list-ref candidate 1)])
              (terminal candidate (artifact-ref-length augmented))))]
         [(failed reason)
          (failed reason)]
         [(hang reason)
          (make-provider-execution
           (entity-field provider 'adapter)
           `(hang ,reason))]
         [(crash reason)
          (make-provider-execution
           (entity-field provider 'adapter)
           `(crash ,reason))]
         [(terminal outcome usage)
          (make-provider-execution
           (entity-field provider 'adapter)
           `(terminal ,outcome ,usage))]
         [else
          (make-provider-execution
           (entity-field provider 'adapter)
           `(terminal
             (completed (malformed-script-response ,entry))
             unknown))]))))

  (define (make-scripted-provider-adapter id entries)
    (require-id 'make-scripted-provider-adapter id)
    (ensure 'make-scripted-provider-adapter
            (and (list? entries) (for-all canonical-datum? entries))
            "script entries must be canonical data")
    (let ([value (make-script entries (make-mutex))])
      (make-provider-adapter
       id
       "provider:scripted:v1"
       "deployment:local"
       #f
       #f
       (configuration-id 'scripted entries)
       'scripted
       value
       (lambda (store state provider request-bytes cancellation?)
         (if (cancellation?)
             (make-provider-execution
              (entity-field provider 'adapter)
              '(terminal
                (cancelled before-scripted-invocation)
                unknown))
             (script-response
              store
              state
              provider
              (script-pop! value (entity-id provider))))))))

  (define (json-required-string object key)
    (let ([value (json-object-ref object key)])
      (ensure 'openai-response
              (string? value)
              "expected string property"
              key)
      value))

  (define (json-required-integer object key)
    (let ([value (json-object-ref object key)])
      (ensure 'openai-response
              (and (integer? value) (exact? value) (>= value 0))
              "expected nonnegative integer property"
              key)
      value))

  (define (json-array->strings array)
    (ensure 'openai-response
            (and (json-array? array)
                 (for-all string? (json-array-values array)))
            "expected string array"
            array)
    (json-array-values array))

  (define (json-args->tool-args route tool object)
    (ensure 'openai-response
            (json-object? object)
            "tool arguments must be a JSON object")
    (let-values
        ([(args planned)
          (case tool
            [(read-file)
             (values
              `((path ,(json-required-string object "path"))
                (max-bytes
                 ,(json-required-integer object "max_bytes")))
              '())]
            [(list-files)
             (values
              `((root ,(json-required-string object "root"))
                (max-entries
                 ,(json-required-integer object "max_entries")))
              '())]
            [(search-files)
             (values
              `((pattern ,(json-required-string object "pattern"))
                (root ,(json-required-string object "root"))
                (max-matches
                 ,(json-required-integer object "max_matches")))
              '())]
            [(write-file)
             (let* ([content-text
                     (json-required-string object "content")]
                    [content-bytes (string->utf8 content-text)]
                    [content (text-artifact-reference content-bytes)]
                    [expected-text
                     (json-required-string object "expected")]
                    [expected
                     (if (string=? expected-text "absent")
                         '(absent)
                         `(sha256 ,expected-text))])
               (values
                `((path ,(json-required-string object "path"))
                  (content ,content)
                  (expected ,expected)
                  (max-bytes
                   ,(json-required-integer object "max_bytes")))
                `((planned-artifact ,content ,content-bytes))))]
            [(apply-patch)
             (let* ([patch-text
                     (json-required-string object "patch")]
                    [patch-bytes (string->utf8 patch-text)]
                    [patch (text-artifact-reference patch-bytes)])
               (values
                `((patch ,patch)
                  (base-tree
                   ,(json-required-string object "base_tree"))
                  (max-bytes
                   ,(json-required-integer object "max_bytes")))
                `((planned-artifact ,patch ,patch-bytes))))]
            [(run-process)
             (values
              `((program ,(json-required-string object "program"))
                (argv
                 ,(json-array->strings
                   (json-object-ref object "argv")))
                (cwd ,(json-required-string object "cwd"))
                (timeout-ms
                 ,(json-required-integer object "timeout_ms"))
                (output-max
                 ,(json-required-integer object "output_max"))
                (network ,(json-object-ref object "network")))
              '())]
            [(git-status)
             (values
              `((max-bytes
                 ,(json-required-integer object "max_bytes")))
              '())]
            [else
             (error 'openai-response "unknown built-in tool" tool)])])
      (let ([validated
             (validate-tool-arguments
              tool args (route-segment-limit route))])
        (values validated planned))))

  (define (function-name->tool name)
    (cond
     [(string=? name "read_file") 'read-file]
     [(string=? name "list_files") 'list-files]
     [(string=? name "search_files") 'search-files]
     [(string=? name "write_file") 'write-file]
     [(string=? name "apply_patch") 'apply-patch]
     [(string=? name "run_process") 'run-process]
     [(string=? name "git_status") 'git-status]
     [else #f]))

  (define (parse-function-arguments function)
    (let ([text (json-required-string function "arguments")])
      (json-read text)))

  (define (distinct-symbols? values)
    (let loop ([rest values] [seen '()])
      (cond
       [(null? rest) #t]
       [(memq (car rest) seen) #f]
       [else (loop (cdr rest) (cons (car rest) seen))])))

  (define (openai-special-response
           store provider-id raw route function-name args)
    (let ([digest (artifact-ref-digest raw)])
      (cond
       [(string=? function-name "nom_answer")
        (let ([text (json-required-string args "text")])
          `(answer
            ,(derived-id 'message provider-id digest)
            ,(publish-bounded-text!
              store
              'openai-response
              text
              (route-segment-limit route)
              'answer)
            ()))]
       [(string=? function-name "nom_question")
        (let ([text (json-required-string args "text")])
          `(question
            ,(derived-id 'question provider-id digest)
            ,(derived-id 'await provider-id digest)
            ,(publish-bounded-text!
              store
              'openai-response
              text
              (route-segment-limit route)
              'question)))]
       [(string=? function-name "nom_delegate")
        (let* ([text (json-required-string args "prompt")]
               [names
                (json-array->strings
                 (json-object-ref args "kinds"))]
               [kinds
                (map
                 (lambda (name)
                   (cond
                    [(string=? name "coding") 'coding]
                    [(string=? name "research") 'research]
                    [(string=? name "verification") 'verification]
                    [else
                     (error 'openai-response
                            "invalid delegated cell kind"
                            name)]))
                 names)])
          (ensure 'openai-response
                  (and
                   (pair? kinds)
                   (<= (length kinds) 8)
                   (distinct-symbols? kinds))
                  "invalid delegated cell kinds"
                  kinds)
          `(delegate
            ,(derived-id 'join provider-id digest)
            ,(publish-bounded-text!
              store
              'openai-response
              text
              (route-segment-limit route)
              'delegation)
            ,kinds))]
       [(string=? function-name "nom_fold")
        ;; The candidate bound, the same one `fold-tool' advertises and
        ;; `activate-fold' enforces. This read was tail-reserve while the
        ;; schema said candidate: an oversized summary was accepted here,
        ;; published, and only refused at activation -- which spends the
        ;; whole fold request instead of returning a corrective turn the
        ;; model can answer. Live evidence: ox-alpha writes 2.1-2.5 KB
        ;; against a 2 KB bound, so this path is taken, not hypothetical.
        (let* ([maximum
                (fold-limits-candidate-bytes
                 (context-policy-fold-limits
                  (entity-field route 'context-policy)))]
               [estimate
                (json-required-integer args "token_estimate")])
          (ensure 'openai-response
                  (<= 1 estimate maximum)
                  "invalid fold token estimate"
                  estimate
                  maximum)
          `(fold-candidate
            ,(publish-bounded-text!
              store
              'openai-response
              (json-required-string args "summary")
              maximum
              'fold-summary)
            ,estimate))]
       [else #f])))

  (define (openai-tool-call->response
           store provider-id raw route call index single?)
    (let* ([function (json-object-ref call "function")]
           [name (json-required-string function "name")]
           [args (parse-function-arguments function)]
           [special
            (and single?
                 (openai-special-response
                  store provider-id raw route name args))])
      (if special
          (values special '())
          (let ([tool (function-name->tool name)])
            (ensure 'openai-response
                    tool
                    "unknown provider tool call"
                    name)
            (ensure 'openai-response
                    (<=
                     (artifact-ref-length raw)
                     (* 2 (route-segment-limit route)))
                    "raw tool response exceeds context segment bound"
                    (artifact-ref-length raw)
                    (* 2 (route-segment-limit route)))
            (let-values
                ([(arguments planned)
                  (json-args->tool-args route tool args)])
              (values
               `(tool
                 ,(if single?
                      ;; One call keeps its historical identity so existing
                      ;; logs and replays derive the same proposal id.
                      (derived-id
                       'proposal
                       provider-id
                       (artifact-ref-digest raw))
                      (derived-id
                       'proposal
                       provider-id
                       (artifact-ref-digest raw)
                       (number->string index)))
                 ,tool
                 1
                 ,raw
                 ,arguments)
               planned))))))

  ;; What the model is shown of its own previous turn.
  ;;
  ;; This used to be the whole HTTP response body, because that is the artifact
  ;; the adapter already had. It meant every later turn re-sent the earlier
  ;; turns' `usage`, `system_fingerprint`, `id`, `created`,
  ;; `logprobs` and `finish_reason` -- measured at 53% of a live 78 KB request,
  ;; compounding, since each turn carries every prior turn's envelope.
  ;;
  ;; `reasoning_content` moved both ways. DeepSeek documented that it must not
  ;; be fed back, and it was the largest field -- so it went first (e5d7cd8).
  ;; Then v4-flash began rejecting exactly those follow-ups: thinking mode
  ;; requires the prior turn's `reasoning_content` on the way back, and the
  ;; first delegated fan-out run died on it (HTTP 400, recorded in
  ;; BENCHMARK-SMOKE.md's successor notes). The rule now is
  ;; presence-conditional: the field passes through only when the provider
  ;; emitted it for this turn, so non-thinking exchanges are byte-identical
  ;; to before and thinking exchanges stay legal. The raw body is still
  ;; published and still cited by the usage record, so this changes what is
  ;; re-sent to the model, not what is kept as evidence. The projection is a
  ;; pure function of the parsed response, so a replay reconstructs the same
  ;; bytes.
  (define assistant-turn-fields '("role" "content" "tool_calls"))

  ;; A turn may not propose more calls than the fold can later swallow in one
  ;; closure interval -- `route-turn-call-limit` is that number, and the reason
  ;; it exists is written where it is derived. Providers ignore
  ;; `parallel_tool_calls: false`; a live run asked for five reads in one turn
  ;; and left the session with no legal fold split point for the rest of its
  ;; life.
  ;;
  ;; The excess is dropped rather than refused, and the assistant turn is
  ;; projected to what was kept, so the turn the model is shown again names
  ;; exactly the calls that were answered. Refusing the whole response instead
  ;; would be protocol-safe too, but it spends one of the cell's four
  ;; corrections on a provider behaviour that no correction changes, and the
  ;; work the dropped calls wanted is still there to ask for next turn.
  (define (bound-turn-tool-calls route message)
    (let ([calls (json-object-ref message "tool_calls" json-null)])
      (if (not (json-array? calls))
          message
          (let ([values (json-array-values calls)]
                [maximum (route-turn-call-limit route)])
            (if (<= (length values) maximum)
                message
                (make-json-object
                 (map
                  (lambda (entry)
                    (if (string=? (car entry) "tool_calls")
                        (list
                         "tool_calls"
                         (make-json-array
                          (let take ([rest values] [count maximum])
                            (if (or (zero? count) (null? rest))
                                '()
                                (cons
                                 (car rest)
                                 (take (cdr rest) (- count 1)))))))
                        entry))
                  (json-object-members message))))))))

  (define (assistant-turn-artifact! store message response-maximum)
    (publish-artifact!
     store
     "application/json"
     (json-write-bytes
      (make-json-object
       (filter
        (lambda (entry)
          (or
           (member (car entry) assistant-turn-fields)
           ;; Presence-conditional reasoning pass-back: thinking
           ;; providers reject their own follow-ups without it, and
           ;; non-thinking responses never contain the field.
           (string=? (car entry) "reasoning_content")))
        (json-object-members message))))
     response-maximum))

  (define (decode-openai-tool-calls
           store provider-id raw route calls single?)
    (let loop
        ([rest calls]
         [index 0]
         [responses '()]
         [planned '()])
      (if (null? rest)
          (values (reverse responses) (reverse planned))
          (let-values
              ([(response call-planned)
                (openai-tool-call->response
                 store
                 provider-id
                 raw
                 route
                 (car rest)
                 index
                 single?)])
            (loop
             (cdr rest)
             (+ index 1)
             (cons response responses)
             (fold-left
              (lambda (accumulator entry)
                (cons entry accumulator))
              planned
              call-planned))))))

  (define (openai-message->response store provider-id raw route message)
    (let ([calls (json-object-ref message "tool_calls" json-null)]
          [content (json-object-ref message "content" json-null)])
      (cond
       [(and (json-array? calls)
             (pair? (json-array-values calls)))
        ;; A response may carry several tool calls. Providers ignore
        ;; `parallel_tool_calls: false`, and refusing the response wastes the
        ;; whole prefix. Each call becomes an ordinary proposal; the reducer
        ;; drains them one at a time through the serialized effect dispatcher,
        ;; so this changes what a turn may propose, not how effects execute.
        ;; How many it may propose is already bounded by
        ;; `bound-turn-tool-calls`, which is what keeps the interval between
        ;; two fold split points finite.
        (let* ([call-values (json-array-values calls)]
               [single? (null? (cdr call-values))])
          (let-values
              ([(decoded planned)
                (decode-openai-tool-calls
                 store provider-id raw route call-values single?)])
            (unless single?
              ;; Questions, delegations and fold candidates own the whole
              ;; turn; they have no meaning as one member of a batch.
              (for-each
               (lambda (response)
                 (ensure 'openai-response
                         (eq? (car response) 'tool)
                         "control response mixed with parallel tool calls"
                         (car response)))
               decoded))
            ;; Decoding and validation are pure with respect to planned
            ;; content. Publish only after the entire response is accepted.
            (publish-planned-artifacts! store planned)
            (if single?
                (car decoded)
                `(tools ,@decoded))))]
       [(string? content)
        `(answer
          ,(derived-id
            'message provider-id (artifact-ref-digest raw))
          ,(publish-bounded-text!
            store
            'openai-response
            content
            (route-segment-limit route)
            'answer)
          ())]
       [else
        (error 'openai-response
               "assistant returned neither content nor one tool call")])))

  ;; The point past which a reported token count stops being an expensive
  ;; request and becomes a broken report. The largest context windows in use are
  ;; around 10^7 tokens, so this leaves two orders of magnitude of headroom for
  ;; a provider that counts differently, templates the request, or bills a
  ;; partition this side did not anticipate.
  ;;
  ;; The bound exists because there was none. `route-usage-cost` multiplies the
  ;; reported count by the route's rate and `reaccount-budget` settles the
  ;; product against the session ceiling, which is permanent once crossed --
  ;; so a single response naming a large enough `prompt_tokens` ends the
  ;; session, and nothing downstream can tell that number from a real one.
  (define usage-token-ceiling 1000000000)

  (define (optional-usage-integer object key)
    (let ([value (and (json-object? object)
                      (json-object-ref object key json-null))])
      ;; Out-of-range is reported as `unknown` rather than refused. That is the
      ;; existing, designed treatment for a charge this side cannot determine:
      ;; the attempt still terminates, the reservation settles `unsettled` at
      ;; the reserved amount, and the anomaly is durable. Refusing instead
      ;; would leave the attempt started with nothing able to complete it.
      (if (and (integer? value)
               (exact? value)
               (>= value 0)
               (<= value usage-token-ceiling))
          value
          'unknown)))

  ;; OpenAI Chat reports cache reads as prompt_tokens_details.cached_tokens.
  ;; Some compatible endpoints additionally expose DeepSeek's
  ;; prompt_cache_hit_tokens/prompt_cache_miss_tokens pair.  Treat those as
  ;; redundant evidence for the same input partition: disagreement makes the
  ;; usage unknown rather than allowing the adapter to choose the cheaper
  ;; interpretation.
  (define (consistent-usage-integer values)
    (let loop ([rest values] [known #f])
      (cond
       [(null? rest) (or known 'unknown)]
       [(eq? (car rest) 'unknown)
        (loop (cdr rest) known)]
       [(not (integer? (car rest))) 'conflict]
       [(and known (not (= known (car rest)))) 'conflict]
       [else
        (loop (cdr rest) (car rest))])))

  (define (usage-difference whole part)
    (cond
     [(or (not (integer? whole)) (not (integer? part))) 'unknown]
     [(< whole part) 'conflict]
     [else (- whole part)]))

  (define (usage-sum left right)
    (if (and (integer? left) (integer? right))
        (+ left right)
        'unknown))

  (define (openai-usage route root latency raw)
    (let* ([usage (json-object-ref root "usage" json-null)]
           [pricing (entity-field route 'pricing)]
           [zero-rated
            (lambda (value rate-index)
              (if (and
                   (eq? value 'unknown)
                   (zero? (list-ref pricing rate-index)))
                  0
                  value))]
           [reported-input
            (optional-usage-integer usage "prompt_tokens")]
           [output
            (zero-rated
             (optional-usage-integer usage "completion_tokens")
             4)]
           [details
            (and (json-object? usage)
                 (json-object-ref
                  usage "prompt_tokens_details" json-null))]
           [cache-read
            (let* ([openai-read
                    (optional-usage-integer details "cached_tokens")]
                   [compatible-read
                    (optional-usage-integer
                     usage "prompt_cache_hit_tokens")]
                   [compatible-miss
                    (optional-usage-integer
                     usage "prompt_cache_miss_tokens")]
                   [derived-from-total
                    (usage-difference
                     reported-input compatible-miss)])
              (zero-rated
               (consistent-usage-integer
                (list
                 openai-read
                 compatible-read
                 derived-from-total))
               2))]
           [compatible-miss
            (optional-usage-integer
             usage "prompt_cache_miss_tokens")]
           [input
            (zero-rated
             (consistent-usage-integer
              (list
               reported-input
               (usage-sum cache-read compatible-miss)))
             1)]
           ;; `openai-chat-v1` has no cache-creation token class.  A miss is
           ;; ordinary uncached input, not evidence that this request created
           ;; a separately billed cache entry.  Anthropic's
           ;; cache_creation_input_tokens extension is deliberately ignored.
           [cache-write 0]
           [cost
            (or
             (route-usage-cost
              route input cache-read cache-write output)
             'unknown)])
      (if (and
           (integer? input)
           (integer? cache-read)
           (integer? cache-write)
           (integer? output)
           (integer? cost))
          `(usage
            ,input
            ,cache-read
            ,cache-write
            ,output
            ,cost
            ,latency
            (openai-compatible
             (response ,raw)
             (cache-write
              (protocol-defined-zero openai-chat-v1))))
          'unknown)))

  ;; Transport and interpretation are separate authorities. The live HTTP
  ;; adapter and the in-process adversarial adapter both enter through this
  ;; function, so conformance tests exercise the production byte-to-domain
  ;; boundary rather than a second model of it.
  (define (openai-response-execution! store state provider status body latency
                                      response-maximum)
    (ensure 'openai-response
            (and (integer? status) (<= 100 status 599))
            "invalid HTTP response status"
            status)
    (ensure 'openai-response
            (bytevector? body)
            "response body must be bytes")
    (ensure 'openai-response
            (and (integer? latency) (>= latency 0))
            "invalid response latency"
            latency)
    (ensure 'openai-response
            (and
             (integer? response-maximum)
             (positive? response-maximum)
             (<= (bytevector-length body) response-maximum))
            "HTTP response exceeds configured bound"
            (bytevector-length body)
            response-maximum)
    (let* ([raw
            (publish-artifact!
             store
             "application/json"
             body
             response-maximum)]
           [provider-id (entity-id provider)]
           [route
            (find-route-by-id state (entity-field provider 'route))])
      (ensure 'openai-response
              (and route
                   (string=?
                    (entity-field route 'api-format)
                    "openai-chat-v1"))
              "OpenAI adapter requires an openai-chat-v1 route"
              (entity-field provider 'route))
      (if (not (<= 200 status 299))
          (make-provider-execution
           (entity-field provider 'adapter)
           `(terminal
             (failed
              (http-status ,status ,raw))
             unknown))
          (guard
              [condition
               (else
                (make-provider-execution
                 (entity-field provider 'adapter)
                 `(terminal
                   (failed
                    (malformed-provider-response
                     ,raw
                     ,(condition-message condition)))
                   unknown)))]
            (let* ([root (json-read-bytes body)]
                   [choices (json-object-ref root "choices")]
                   [_choice-check
                    (ensure 'openai-response
                            (and (json-array? choices)
                                 (pair? (json-array-values choices)))
                            "response has no choices")]
                   [choice (car (json-array-values choices))]
                   [message
                    (bound-turn-tool-calls
                     route
                     (json-object-ref choice "message"))]
                   ;; The turn the model is shown again; `raw` stays the
                   ;; evidence the usage record cites.
                   [turn
                    (assistant-turn-artifact!
                     store message response-maximum)]
                   [parsed
                    (augment-fold-candidate
                     store
                     state
                     provider
                     (openai-message->response
                      store provider-id turn route message))]
                   [usage
                    (openai-usage route root latency raw)])
              (make-provider-execution
               (entity-field provider 'adapter)
               `(terminal (completed ,parsed) ,usage)))))))

  ;; Statuses that say "this request was not processed, ask again" rather than
  ;; "this request is wrong". 429 and the 5xx family are what a live endpoint
  ;; actually returns under load; 408 is the server giving up on the read. Every
  ;; other 4xx is deterministic -- retrying a 401 or a 400 only spends time.
  ;;
  ;; The 5xx side is a range rather than a list because the interesting ones are
  ;; not standard: Anthropic-compatible endpoints signal overload with 529, and
  ;; proxies in front of a model API invent their own (Cloudflare's 520-524).
  ;; A list of the four everyone remembers silently gives up on all of those.
  ;; 501 and 505 are the exceptions -- they are the server saying it will never
  ;; do this, which asking again does not change.
  (define (transient-http-status? status)
    (or (= status 408)
        (= status 429)
        (and (>= status 500)
             (not (= status 501))
             (not (= status 505)))))

  ;; The backoff ceiling when nom is guessing. Reached at attempt 5 from the
  ;; 500ms default base.
  (define retry-ceiling-ms 8000)

  ;; The ceiling when the endpoint is telling. A server may honestly ask for
  ;; longer than nom would ever guess -- a rate limit window is commonly tens
  ;; of seconds -- so its number is allowed past `retry-ceiling-ms'. It is not
  ;; allowed past this one: `Retry-After: 86400' is a plausible thing for a
  ;; misconfigured proxy to say, and obeying it parks the cell for a day.
  (define retry-after-ceiling-ms 60000)

  ;; Half fixed, half random. The fixed half keeps the backoff growing; the
  ;; random half is what stops a delegated tree from retrying in lockstep. Work
  ;; cells run concurrently and hit the same endpoint, so an outage lands on all
  ;; of them at once -- undithered, they would then re-hit it together on every
  ;; attempt, which is the shape that turns a recovering endpoint into one that
  ;; stays down. This is transport timing only: nothing here reaches the log, so
  ;; replay is unaffected.
  (define (retry-delay-ms base attempt)
    (let* ([ceiling (min retry-ceiling-ms (* base (expt 2 (- attempt 1))))]
           [fixed (div ceiling 2)])
      (+ fixed (random (+ (- ceiling fixed) 1)))))

  ;; What the endpoint asked for beats what nom would have guessed. Ignoring
  ;; `Retry-After' on a 429 is how a client that thinks it is being polite --
  ;; 8000ms against a 30-second window -- keeps arriving early and stays rate
  ;; limited, or gets itself banned. HINT is `http-response-retry-after-ms':
  ;; #f when the endpoint said nothing, in which case nom guesses as before.
  ;;
  ;; The jitter half is kept on top of the server's number for the same reason
  ;; it exists in the guess: every cell of a delegated tree receives the SAME
  ;; hint from the same endpoint at the same moment, so obeying it exactly is
  ;; the lockstep case in its purest form -- a thundering herd with the herd's
  ;; arrival time published in advance.
  (define (retry-wait-ms hint base attempt)
    (if hint
        (let ([bounded (min hint retry-after-ceiling-ms)])
          (+ bounded (random (+ (div bounded 4) 1))))
        (retry-delay-ms base attempt)))

  (define (cancelled-execution provider)
    (make-provider-execution
     (entity-field provider 'adapter)
     '(terminal (cancelled transport-cancelled) unknown)))

  ;; A transient provider failure was terminal for the work cell that hit it,
  ;; and a delegated parent dies of `child-failure` when any child dies, so one
  ;; 503 anywhere in a spawned tree killed the whole run. Observed against a
  ;; live endpoint, not imagined. The fold path already classifies a failed or
  ;; lost provider as `transient` and retries it with exponential backoff; a
  ;; work turn had no equivalent.
  ;;
  ;; Retry here, at the transport, rather than in the reducer: the durable
  ;; domain then still sees exactly one provider attempt with one outcome, so
  ;; no event shape, entity field, or replay behaviour changes. The cost is
  ;; that a superseded transient response is not published as an artifact --
  ;; only the attempt that decided the outcome is evidence.
  ;;
  ;; The retried region is exactly the wire: the POST itself, and the
  ;; transient-status reading of what came back. "Retry" is a specific claim
  ;; -- this failure will resolve on its own -- and the wire is the only place
  ;; with evidence for it. It used to cover response *processing* too, so a
  ;; deterministic failure past a successful POST (a response over the
  ;; configured bound; a route revised away while the call was in flight) was
  ;; classified transient and the same tokens were billed up to max-attempts
  ;; times, with the superseded attempts recording no usage. An oversized body
  ;; surfaces inside the transport call, so it is re-raised by tag rather than
  ;; retried; everything after a completed POST now fails to the caller the
  ;; first time.
  (define (invoke-openai! store state provider request-bytes endpoint api-key
                          timeout-ms response-maximum cancellation?
                          max-attempts retry-base-ms)
    (guard
        [condition
         [(http-cancelled? condition) (cancelled-execution provider)]]
      (let attempt ([number 1])
        (let ([outcome
               (guard
                   [condition
                    ;; A cancellation is never retried, and neither is an
                    ;; oversized response -- the endpoint will send the same
                    ;; body again -- nor the last attempt's failure: re-raising
                    ;; leaves the transport error to become the adapter error
                    ;; it would have been anyway.
                    [(http-cancelled? condition) (raise condition)]
                    [(http-oversized? condition) (raise condition)]
                    [(< number max-attempts) 'retry]
                    [else (raise condition)]]
                 (let ([response
                        (http-post-json
                         endpoint
                         (string-append "Authorization: Bearer " api-key)
                         request-bytes
                         timeout-ms
                         response-maximum
                         cancellation?)])
                   (if (and (< number max-attempts)
                            (transient-http-status?
                             (http-response-status response)))
                       ;; Carry the endpoint's own answer to "when should I
                       ;; come back" out of the guarded region with the
                       ;; retry decision, so the delay below can obey it.
                       (cons 'retry
                             (http-response-retry-after-ms response))
                       response)))])
          (cond
           [(http-response? outcome)
            (openai-response-execution!
             store
             state
             provider
             (http-response-status outcome)
             (http-response-body outcome)
             (http-response-duration-ms outcome)
             response-maximum)]
           [(wait-cancellable-delay
             (retry-wait-ms
              ;; A raised transient failure never reached a response, so
              ;; there is no hint to read; a transient STATUS carries one.
              (and (pair? outcome) (cdr outcome))
              retry-base-ms
              number)
             cancellation?)
            (attempt (+ number 1))]
           [else (cancelled-execution provider)])))))

  (define (adversarial-openai-scenario? value)
    (match-tagged-list
     value
     [(http delay-ms status latency-ms body)
      (and
       (integer? delay-ms)
       (>= delay-ms 0)
       (integer? status)
       (<= 100 status 599)
       (integer? latency-ms)
       (>= latency-ms 0)
       (string? body))]
     [(transport-error delay-ms message)
      (and
       (integer? delay-ms)
       (>= delay-ms 0)
       (string? message)
       (positive? (string-length message)))]
     [else #f]))

  (define (adversarial-openai-entry? value)
    (or
     (adversarial-openai-scenario? value)
     (match-tagged-list
      value
      [(for provider-id scenario)
       (and
        (valid-id? provider-id)
        (adversarial-openai-scenario? scenario))]
      [else #f])))

  (define (wait-cancellable-delay delay-ms cancellation?)
    (let loop ([remaining delay-ms])
      (cond
       [(cancellation?) #f]
       [(zero? remaining) #t]
       [else
        (let ([step (min remaining 10)])
          (sleep
           (make-time
            'time-duration
            (* step 1000000)
            0))
          (loop (- remaining step)))])))

  (define (adversarial-openai-execution
           store state provider scenario response-maximum cancellation?)
    (match-tagged-list
     scenario
     [(http delay-ms status latency-ms body)
      (if (wait-cancellable-delay delay-ms cancellation?)
          (openai-response-execution!
           store
           state
           provider
           status
           (string->utf8 body)
           latency-ms
           response-maximum)
          (make-provider-execution
           (entity-field provider 'adapter)
           '(terminal
             (cancelled adversarial-delay-cancelled)
             unknown)))]
     [(transport-error delay-ms message)
      (if (wait-cancellable-delay delay-ms cancellation?)
          (error 'adversarial-openai-provider message)
          (make-provider-execution
           (entity-field provider 'adapter)
           '(terminal
             (cancelled adversarial-delay-cancelled)
             unknown)))]
     [else
      (make-provider-execution
       (entity-field provider 'adapter)
       `(terminal
         (failed
          (invalid-adversarial-scenario ,scenario))
         unknown))]))

  (define (make-adversarial-openai-provider-adapter
           id entries response-maximum)
    (require-id 'make-adversarial-openai-provider-adapter id)
    (ensure 'make-adversarial-openai-provider-adapter
            (and
             (list? entries)
             (for-all adversarial-openai-entry? entries))
            "invalid adversarial OpenAI scenarios"
            entries)
    (ensure 'make-adversarial-openai-provider-adapter
            (and
             (integer? response-maximum)
             (positive? response-maximum))
            "invalid adversarial response bound"
            response-maximum)
    (let ([value (make-script entries (make-mutex))])
      (make-provider-adapter
       id
       "provider:adversarial-openai:v1"
       "deployment:local"
       #f
       #f
       (configuration-id
        'adversarial-openai
        `(,entries ,response-maximum))
       'adversarial-openai
       value
       (lambda (store state provider request-bytes cancellation?)
         (adversarial-openai-execution
          store
          state
          provider
          (script-pop! value (entity-id provider))
          response-maximum
          cancellation?)))))

  (define (make-openai-provider-adapter id implementation deployment endpoint
                                        api-key tenant region timeout-ms
                                        response-maximum . maybe-retry)
    (define max-attempts
      (if (null? maybe-retry) 3 (car maybe-retry)))
    (define retry-base-ms
      (if (or (null? maybe-retry) (null? (cdr maybe-retry)))
          250
          (cadr maybe-retry)))
    (for-each
     (lambda (value)
       (require-id 'make-openai-provider-adapter value))
     (list id implementation deployment))
    (when tenant (require-id 'make-openai-provider-adapter tenant))
    (when region (require-id 'make-openai-provider-adapter region))
    (ensure 'make-openai-provider-adapter
            (valid-openai-endpoint? endpoint)
            "invalid OpenAI-compatible endpoint"
            endpoint)
    (ensure 'make-openai-provider-adapter
            (and (string? api-key)
                 (positive? (string-length api-key)))
            "missing provider API key")
    (ensure 'make-openai-provider-adapter
            (and (integer? timeout-ms) (positive? timeout-ms)
                 (integer? response-maximum) (positive? response-maximum))
            "invalid provider transport bounds")
    (ensure 'make-openai-provider-adapter
            (and (integer? max-attempts) (positive? max-attempts)
                 (integer? retry-base-ms) (>= retry-base-ms 0))
            "invalid provider retry bounds"
            max-attempts
            retry-base-ms)
    (make-provider-adapter
     id implementation deployment tenant region
     ;; The retry bounds are deliberately absent here. Configuration identity
     ;; keys the prefix cache and survives restarts, and how many times the
     ;; same bytes are re-sent before giving up changes neither the request nor
     ;; the meaning of a response. Including them would throw away every cached
     ;; prefix whenever an operator tuned the retry count, and buy nothing.
     (configuration-id
      'openai
      `(,endpoint
        ,timeout-ms
        ,response-maximum
        ,tenant
        ,region
        ;; Never persist the credential itself. Its one-way scope prevents
        ;; cache, billing, and prepared-adapter identity from crossing
        ;; accounts after a restart with a different key.
        ,(string-append
          "credential:"
          (domain-hash
           'nom.provider-credential.v1
           (sha256-hex (string->utf8 api-key))))))
     'openai
     `(openai ,endpoint ,timeout-ms ,response-maximum)
     (lambda (store state provider request-bytes cancellation?)
       (invoke-openai!
        store state provider request-bytes
        endpoint api-key timeout-ms response-maximum cancellation?
        max-attempts retry-base-ms))))

  (define (invoke-provider! store state provider-id adapter
                            . maybe-cancellation)
    (ensure 'invoke-provider!
            (provider-adapter? adapter)
            "invalid provider adapter")
    (ensure 'invoke-provider!
            (or (null? maybe-cancellation)
                (and
                 (null? (cdr maybe-cancellation))
                 (procedure? (car maybe-cancellation))))
            "expected at most one cancellation check")
    (let ([provider
           (state-entity
            state 'provider-attempt provider-id)]
          [cancellation?
           (if (null? maybe-cancellation)
               (lambda () #f)
               (car maybe-cancellation))])
      (ensure 'invoke-provider!
              (and provider (eq? (entity-state provider) 'started))
              "provider is not durably started"
              provider-id)
      (ensure 'invoke-provider!
              (equal?
               (provider-adapter-identity adapter)
               (entity-field provider 'adapter))
              "live adapter identity differs from prepared identity"
              provider-id)
      (let ([request
             (read-artifact
              store (entity-field provider 'request-artifact))])
        ((provider-adapter-handler adapter)
         store state provider request cancellation?))))
  )
