(library (nom human-oracle)
  (export make-human-oracle-adapter
          line->outcome
          json-member-string
          json-member-array)
  (import (chezscheme)
          (matchable)
          (nom artifact)
          (nom base)
          (nom domain)
          (nom json)
          (nom provider)
          (nom reducer)
          (nom store))

  ;; Human-in-the-loop as an oracle adapter, not a special case. The question
  ;; mechanism already proves a human can drive the protocol -- but only as
  ;; a provider OUTCOME, which can ask and never act. This adapter makes the
  ;; human the oracle itself: dispatched like any provider, reading one line
  ;; of instruction per turn, emitting through the same five outcomes a
  ;; model has. Nothing downstream knows who answered; receipts cite the
  ;; adapter identity, and malformed output meets the uniform oracle gate's
  ;; corrective turn exactly as a model's would.
  ;;
  ;; The wire is deliberately tiny. A bare line is an answer that ends the
  ;; work; a leading slash names an outcome with JSON arguments:
  ;;
  ;;   /tool read-file {"path": "a.rs", "max_bytes": 4096}
  ;;   /delegate research {"prompt": "..."}
  ;;   /question {"text": "which key?"}
  ;;
  ;; Blocking is inherent: the handler runs on nom's dispatch thread and
  ;; does not return until the port yields a line.
  ;;
  ;; Ports are TEXTUAL and bound by the CONSTRUCTOR, not parameters: dispatch
  ;; runs on worker threads forked before any caller could rebind a dynamic
  ;; parameter, and Chez parameters are thread-local, so a binding set on the
  ;; driving thread never reaches them. A closure over two ports is safe for
  ;; the serialized dispatch nom already guarantees. Defaults wrap Chez's
  ;; binary std ports in the native transcoder.

  ;; ------------------------------------------------------------------
  ;; Small JSON helpers: members arrive as ("key" value) two-element lists
  ;; inside a json-object record.
  ;; ------------------------------------------------------------------

  (define (member-for object key)
    (let loop ([rest (json-object-members object)])
      (cond
       [(null? rest)
        (error 'human-oracle-wire
               (string-append "missing JSON member: " key))]
       [(string=? (car (car rest)) key) (car rest)]
       [else (loop (cdr rest))])))

  (define (json-member-string object key)
    (let ([member (member-for object key)])
      (let ([value (list-ref member 1)])
        (unless (string? value)
          (error 'human-oracle-wire
                 (string-append "JSON member must be a string: " key)))
        value)))

  (define (json-member-array object key)
    (let ([member (member-for object key)])
      (let ([value (list-ref member 1)])
        (unless (json-array? value)
          (error 'human-oracle-wire
                 (string-append "JSON member must be an array: " key)))
        (map
         (lambda (item)
           (unless (string? item)
             (error 'human-oracle-wire
                    (string-append
                     "array members must be strings: " key)))
           item)
         (json-array-values value)))))

  ;; ------------------------------------------------------------------
  ;; Line parsing.
  ;; ------------------------------------------------------------------

  ;; Chez has no string-trim; the oracle wire is one line, so spaces and
  ;; tabs suffice.
  (define (line-trim text)
    (define (blank? c) (or (char=? c #\space) (char=? c #\tab)))
    (let* ([n (string-length text)]
           [start
            (let loop ([i 0])
              (if (and (< i n) (blank? (string-ref text i)))
                  (loop (+ i 1))
                  i))]
           [end
            (let loop ([i (- n 1)])
              (if (and (>= i start) (blank? (string-ref text i)))
                  (loop (- i 1))
                  (+ i 1)))])
      (substring text start end)))

  (define (index-of-whitespace text from)
    (let loop ([i from])
      (cond
       [(>= i (string-length text)) #f]
       [(char-whitespace? (string-ref text i)) i]
       [else (loop (+ i 1))])))

  (define (plain-answer store provider-id text)
    `(answer ,(derived-id 'message provider-id)
             ,(publish-artifact!
               store "text/plain; charset=utf-8" (string->utf8 text))
             ()))

  ;; One line in -> one protocol outcome. Malformed structured lines return
  ;; AS REFUSAL TEXT inside an answer: the human sees their syntax error in
  ;; the next prompt, the same feedback loop a model gets from a corrective
  ;; turn.
  (define (line->outcome store provider-id line)
    (let* ([text (line-trim line)]
           [structured
            (and (> (string-length text) 1)
                 (char=? (string-ref text 0) #\/))])
      (if (not structured)
          (plain-answer store provider-id text)
          (let* ([split (index-of-whitespace text 1)]
                 [kind
                  (if split
                      (substring text 1 split)
                      (substring text 1 (string-length text)))]
                 [rest
                  (if split
                      (line-trim
                       (substring text split (string-length text)))
                      "")])
            (cond
             [(not split)
              (plain-answer
               store provider-id
               "[oracle-wire] command needs arguments")]
             [(string=? kind "tool")
              (parse-tool-outcome store provider-id rest)]
             [(string=? kind "delegate")
              (parse-delegate-outcome store provider-id rest)]
             [(string=? kind "question")
              (parse-question-outcome store provider-id rest)]
             [else
              (plain-answer
               store provider-id
               (string-append
                "[oracle-wire] unknown command /" kind
                "; use /tool /delegate /question or plain text"))])))))

  ;; Projected OpenAI turn for a tool call: the same shape the wire records
  ;; for a model's call, so replay and native replay see no difference.
  (define (projected-tool-turn store provider-id name args-text)
    (publish-artifact!
     store "application/json"
     (json-write-bytes
      (make-json-object
       (list
        (list "role" "assistant")
        (list "content" "")
        (list "tool_calls"
              (make-json-array
               (list
                (make-json-object
                 (list
                  (list "id" (derived-id 'call provider-id))
                  (list "type" "function")
                  (list "function"
                        (make-json-object
                         (list (list "name" name)
                               (list "arguments" args-text))))))))))))))

  ;; JSON object -> ((symbol . value) ...) argument alist.
  (define (json->argument-alist args-text)
    (let ([parsed (json-read args-text)])
      (if (json-object? parsed)
          (map
           (lambda (member)
             ;; Canonical arguments are two-element lists, not pairs.
             (list (string->symbol (car member))
                   (list-ref member 1)))
           (json-object-members parsed))
          (error 'human-oracle-wire
                 "tool arguments must be a JSON object" args-text))))

  (define (refusal-answer store provider-id detail message)
    (plain-answer store provider-id
                  (string-append "[oracle-wire] " detail " -- " message)))

  (define (parse-tool-outcome store provider-id rest)
    (guard
        [condition
         (else
          (when (getenv "NOM_DEBUG_HUMAN")
            (fprintf (current-error-port)
                     "DBG /tool refused: msg=~s~n"
                     (condition-message condition)))
          (refusal-answer store provider-id "/tool"
                          (condition-message condition)))]
      (let* ([split (index-of-whitespace rest 0)]
             [_ (unless split
                  (error 'parse-tool-outcome "expected: name {json args}"))]
             [name (substring rest 0 split)]
             [args-text
              (substring rest split (string-length rest))])
        `(tool ,(derived-id 'proposal provider-id)
               ,(string->symbol name)
               1
               ,(projected-tool-turn store provider-id name args-text)
               ,(json->argument-alist args-text)))))

  (define (parse-question-outcome store provider-id rest)
    (guard
        [condition
         (else
          (refusal-answer store provider-id "/question"
                          (condition-message condition)))]
      (let* ([text (json-member-string (json-read rest) "text")])
        `(question
          ,(derived-id 'question provider-id)
          ,(derived-id 'await provider-id)
          ,(publish-artifact!
            store "text/plain; charset=utf-8" (string->utf8 text))))))

  (define (kind-symbol name)
    (cond
     [(string=? name "coding") 'coding]
     [(string=? name "research") 'research]
     [(string=? name "verification") 'verification]
     [else (error 'human-oracle-wire
                  "delegated cell kinds are coding research verification"
                  name)]))

  (define (parse-delegate-outcome store provider-id rest)
    (guard
        [condition
         (else
          (refusal-answer store provider-id "/delegate"
                          (condition-message condition)))]
      (let* ([parsed (json-read rest)]
             [kinds
              (map kind-symbol
                   (json-member-array parsed "kinds"))]
             [prompt (json-member-string parsed "prompt")])
        `(delegate
          ,(derived-id 'join provider-id)
          ,(publish-artifact!
            store "text/plain; charset=utf-8" (string->utf8 prompt))
          ,kinds))))

  ;; ------------------------------------------------------------------
  ;; The adapter.
  ;; ------------------------------------------------------------------

  (define textual-transcoder (native-transcoder))

  (define (default-input-port)
    (transcoded-port (standard-input-port) textual-transcoder))

  (define (default-output-port)
    (transcoded-port (standard-output-port) textual-transcoder))

  ;; The oracle sees what a model would: the compiled request bytes are the
  ;; durable record of the turn; a header names the attempt so an operator
  ;; driving several sessions can tell turns apart.
  (define (show-prompt! out provider request-bytes)
    (fprintf out "~n[human-oracle ~a] respond, or /tool /delegate /question~n"
             (entity-id provider))
    (put-string out (utf8->string request-bytes))
    (newline out)
    (flush-output-port out))

  (define (make-human-oracle-adapter id implementation deployment
                                     tenant region . maybe-ports)
    ;; (make-human-oracle-adapter id impl deployment tenant region
    ;;                            [input-port output-port])
    ;; Ports default to stdin/stdout; tests pass string ports so a run is
    ;; fully scripted.
    (let-values ([(in out)
                  (match maybe-ports
                    [() (values (default-input-port) (default-output-port))]
                    [(in) (values in (default-output-port))]
                    [(in out) (values in out)]
                    [else
                     (error 'make-human-oracle-adapter
                            "expected at most input and output ports"
                            maybe-ports)])])
      (validate-adapter-registration
       'make-human-oracle-adapter id implementation deployment tenant region)
      (make-callback-provider-adapter
       id implementation deployment tenant region
       (lambda (store state provider request-bytes cancellation?)
         (show-prompt! out provider request-bytes)
         (let ([line (get-line in)])
           (when (or (eof-object? line) (equal? line ""))
             ;; A script/stdin that ends mid-conversation fails loudly:
             ;; an empty answer would reuse the derived message id on
             ;; any repeat dispatch.
             (error 'human-oracle-wire
                    "oracle input ended before the turn resolved"))
           (make-provider-execution
            (entity-field provider 'adapter)
            `(terminal
              (completed
               ,(line->outcome store (entity-id provider) line))
              unknown)))))))
  )
