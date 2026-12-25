#!r6rs
(library (nom cli)
  (export cli-main
          cli-commands
          mutating-cli-commands
          usage-text)
  (import (chezscheme)
          (nom base)
          (nom client)
          (nom context)
          (nom domain)
          (nom ledger)
          (nom platform)
          (nom policy)
          (nom oracle)
          (nom provider)
          (nom runtime)
          (nom store)
          (nom tools)
          (nom trajectory))


  (define usage-text
    (string-append
     "nom — durable headless AI coding harness\n\n"
     "Usage:\n"
     "  nom init DB SESSION WORKSPACE MODEL\n"
     "  nom send DB SESSION INPUT_ID TEXT [coding|research|verification]\n"
     "  nom fork DB SESSION INPUT_ID NODE TEXT [coding|research|verification]\n"
     "    NOM_FORK_WORLD=TREE_OID forks the filesystem too\n"
     "    NOM_FORK_ENVIRONMENT=#f|(environment ID)|(extend ID ...) sets premises\n"
     "  nom promote DB SESSION INPUT_ID CELL PROMOTION\n"
     "    moves the session's world to a terminal forked cell's outcome\n"
     "  nom assume DB SESSION INPUT_ID ASSUMPTION SCOPE TEXT\n"
     "  nom retract DB SESSION INPUT_ID ASSUMPTION TEXT\n"
     "  nom steer DB SESSION INPUT_ID TEXT [SCOPE [LINEAGE]]\n"
     "  nom revise-configuration DB SESSION INPUT_ID EXPECTED POLICY ROUTES\n"
     "  nom drive DB SESSION\n"
     "  nom recover DB SESSION\n"
     "  nom serve DB SESSION\n"
     "  nom status|chat|development|cost|pending|snapshot DB SESSION
  nom context DB SESSION [LINEAGE]\n"
     "  nom events DB SESSION [AFTER_SEQUENCE]\n"
     "  nom trajectory DB SESSION [AFTER_SEQUENCE]\n"
     "  nom ledger DB [AFTER_TASK_INDEX]\n"
     "  nom grant DB SESSION INPUT_ID APPROVAL EXECUTION_DIGEST\n"
     "  nom deny DB SESSION INPUT_ID APPROVAL REASON\n"
     "  nom respond DB SESSION INPUT_ID AWAIT QUESTION TEXT\n"
     "  nom cancel DB SESSION INPUT_ID SCOPE REASON\n"
     "  nom pin DB SESSION INPUT_ID PIN_ID SCOPE global|NODE TEXT\n"
     "  nom unpin DB SESSION INPUT_ID PIN_ID none|REPLACEMENT_PIN\n"
     "  nom retry-fold DB SESSION INPUT_ID FOLD\n"
     "  nom assess DB SESSION INPUT_ID SUBJECT|- JUDGE CRITERIA SCORE"
     " [EVIDENCE]\n"
     "  nom assessments DB SESSION\n"
     "  nom react DB SESSION INPUT_ID REACTION MESSAGE EMOJI\n"
     "  nom unreact DB SESSION INPUT_ID REACTION REASON\n"
     "  nom reconcile-effect DB SESSION INPUT_ID EFFECT\n"
     "  nom resolve-effect DB SESSION INPUT_ID EFFECT succeeded|failed REASON\n"
     "  nom reconcile-charge DB SESSION INPUT_ID RESERVATION MICROS\n"
     "  nom release-exposure DB SESSION INPUT_ID RESERVATION REASON\n"
     "  nom verify-store DB SESSION\n\n"
     "Provider launch variables: NOM_API_KEY, NOM_ENDPOINT, "
     "NOM_PROVIDER_IMPLEMENTATION, NOM_PROVIDER_DEPLOYMENT.\n"
     "Initialization requires the five price variables documented in "
     "README.md; set all to 0 for a genuinely free local endpoint. Under "
     "NOM_PROVIDER_MODE=scripted or adversarial-openai they default to 0, "
     "since a scripted provider cannot bill.\n\n"
     "Exit codes: 0 accepted, 1 error, 64 usage, 65 submission rejected.\n"))

  (define (usage)
    (display usage-text)
    (exit 64))

  (define (cli-environment name . maybe-default)
    (let ([value (getenv name)])
      (if (and value (positive? (string-length value)))
          value
          (if (null? maybe-default)
              (error 'nom-cli "missing environment variable" name)
              (car maybe-default)))))

  (define (cli-environment/optional name)
    (let ([value (getenv name)])
      (and value
           (positive? (string-length value))
           value)))

  (define (parse-integer who spelling)
    (let ([value (string->number spelling)])
      (ensure who
              (and value (integer? value) (exact? value))
              "expected integer"
              spelling)
      value))

  (define (cli-environment-integer name . maybe-default)
    (parse-integer
     'nom-cli
     (apply cli-environment name maybe-default)))

  ;; The posture is fixed when the session is created, not when it is driven, so
  ;; that the log records which one a session ran under. Refuse an unrecognised
  ;; name rather than falling back to a default: someone who misspells the
  ;; autonomous policy is asking for a session that never stops to ask, and
  ;; silently giving them the supervised one wastes a run.
  (define (environment-policy)
    (let ([name (cli-environment "NOM_POLICY" "default")])
      (cond
       [(string=? name "default") (make-default-policy)]
       [(string=? name "autonomous") (make-autonomous-policy)]
       [else
        (error 'nom-cli
               "NOM_POLICY must be \"default\" or \"autonomous\""
               name)])))

  (define (submission-datum submission)
    `(submission
      ,(submission-status submission)
      ,(submission-result submission)
      ,(and
        (submission-batch submission)
        (batch-id (submission-batch submission)))))

  ;; Returns what it emitted so `main' can settle the exit code on it. The
  ;; value is written before anything decides what to do about it: a caller
  ;; reading stdout gets the same datum whether the command succeeded or was
  ;; refused.
  (define (emit value)
    (display
     (if (canonical-datum? value)
         (canonical-string value)
         (canonical-string
          `(error noncanonical-cli-result ,(format "~s" value)))))
    (newline)
    (flush-output-port (current-output-port))
    value)

  ;; A rejected submission is not a raised condition -- the reducer answered,
  ;; and the answer was no -- but it does mean the command did not do what it
  ;; was asked. Exiting 0 on it makes every script that drives nom blind to
  ;; refusal: the bench runner reported `assessed=yes' for a submission the
  ;; reducer had rejected as `unknown-work-request', because a shell can only
  ;; read the exit code. Found by break-testing that runner's own new guard.
  ;;
  ;; 65 is EX_DATAERR: distinct from a raised condition (1) and from a usage
  ;; error (64), so a caller can tell "nom refused this" from "nom broke".
  (define submission-rejected-exit-code 65)

  (define (rejected-submission? value)
    (and
     (pair? value)
     (case (car value)
       [(submission) (and (pair? (cdr value)) (eq? (cadr value) 'rejected))]
       ;; `client-send' and `client-fork' report their status fifth rather than
       ;; wrapping a `submission', so a refusal from the two commands that OPEN
       ;; WORK exited 0 -- the exact failure the paragraph above describes, in
       ;; the two places it matters most. A caller that cannot see `nom send`
       ;; being refused proceeds as though work were running.
       [(client-send client-fork)
        (and (= (length value) 6) (eq? (list-ref value 4) 'rejected))]
       [else #f])))

  (define (provider-required-routes state)
    (let ([owned-route-ids
           (map
            (lambda (provider)
              (entity-field provider 'route))
            (filter
             (lambda (provider)
               (memq
                (entity-state provider)
                '(planned prepared)))
             (state-entities state 'provider-attempt)))])
      (filter
       (lambda (route)
         (or
          (eq? (entity-state route) 'active)
          (member (entity-id route) owned-route-ids)))
       (state-entities state 'route))))

  (define (unique-strings values)
    (let loop ([rest values] [seen '()] [result '()])
      (cond
       [(null? rest) (reverse result)]
       [(member (car rest) seen)
        (loop (cdr rest) seen result)]
       [else
        (loop
         (cdr rest)
         (cons (car rest) seen)
         (cons (car rest) result))])))

  (define (provider-mode)
    (cli-environment "NOM_PROVIDER_MODE" "openai"))

  ;; The scripted adapters answer from a canonical script inside this process.
  ;; They hold no endpoint, no credential and no account, so no request they serve
  ;; can cost anything. Everything else is assumed to bill until it says otherwise.
  (define (billed-provider-mode?)
    (not (member (provider-mode) '("scripted" "adversarial-openai" "cache"))))

  (define (environment-provider-adapter id)
    (let ([mode (provider-mode)])
      (cond
       [(string=? mode "cache")
        ;; Organ 1c wired for real: a route may run its cognition from the
        ;; session's own record. Identical compiled requests are served at
        ;; zero cost; anything else fails as a typed miss and the correction
        ;; path reports it -- replay/soak gets reuse for free while fresh
        ;; tasks fail loudly instead of billing silently.
        (make-decision-cache-adapter
         id
         "provider:decision-cache:v1"
         "deployment:local"
         (cli-environment/optional "NOM_TENANT_SCOPE")
         (cli-environment/optional "NOM_REGION"))]

       [(string=? mode "scripted")
        (let ([entries
               (read-canonical
                (cli-environment "NOM_SCRIPT"))])
          (ensure 'nom-cli
                  (list? entries)
                  "NOM_SCRIPT must decode to a list")
          (make-scripted-provider-adapter id entries))]
       [(string=? mode "adversarial-openai")
        (let ([entries
               (read-canonical
                (cli-environment "NOM_SCRIPT"))])
          (ensure 'nom-cli
                  (list? entries)
                  "NOM_SCRIPT must decode to a list")
          (make-adversarial-openai-provider-adapter
           id
           entries
           (cli-environment-integer
            "NOM_PROVIDER_RESPONSE_MAX" "16777216")))]
       [(string=? mode "openai")
        (make-openai-provider-adapter
         id
         (cli-environment
          "NOM_PROVIDER_IMPLEMENTATION"
          "provider:openai-compatible:v1")
         (cli-environment
          "NOM_PROVIDER_DEPLOYMENT"
          "deployment:local")
         (cli-environment
          "NOM_ENDPOINT"
          "https://api.openai.com/v1/chat/completions")
         (cli-environment "NOM_API_KEY")
         (cli-environment/optional "NOM_TENANT_SCOPE")
         (cli-environment/optional "NOM_REGION")
         (cli-environment-integer
          "NOM_PROVIDER_TIMEOUT_MS" "120000")
         (cli-environment-integer
          "NOM_PROVIDER_RESPONSE_MAX" "16777216")
         ;; Total attempts, not extra ones: 1 disables retrying.
         (cli-environment-integer
          "NOM_PROVIDER_MAX_ATTEMPTS" "3")
         (cli-environment-integer
          "NOM_PROVIDER_RETRY_BASE_MS" "250"))]
       [else
        (error 'nom-cli
               "unknown NOM_PROVIDER_MODE"
               mode)])))

  (define (provider-adapters-for store required?)
    (let* ([routes (provider-required-routes (store-state store))]
           [provider-ids
            (unique-strings
             (map
              (lambda (route)
                (entity-field route 'provider))
              routes))])
      (if (or (not required?) (null? provider-ids))
          '()
          (map environment-provider-adapter provider-ids))))

  (define (open-runtime database session providers?)
    (let ([store (open-store database session)])
      (make-runtime
       store
       (provider-adapters-for store providers?))))

  (define (root-scope state)
    (let ([scope
           (find
            (lambda (scope)
              (not (entity-field scope 'parent)))
            (state-entities state 'scope))])
      (ensure 'nom-cli scope "session has no root scope")
      (entity-id scope)))

  (define (default-init-text)
    (cli-environment
     "NOM_INIT"
     (string-append
      "Work as a precise repository coding system. Inspect before changing, "
      "keep changes scoped to the request, use exact preconditions, run the "
      "declared verification, report uncertainty, and never claim an effect "
      "that lacks a tool receipt.")))

  ;; A price has no safe default: guessing one and being wrong understates what a
  ;; session is spending, which is the failure the budget exists to prevent. So
  ;; every price stays mandatory -- for a provider that can charge.
  ;;
  ;; Under a scripted mode none can, and demanding five rates for a provider with
  ;; no account attached is ceremony that guards nothing. It also taught the wrong
  ;; lesson: the fastest way past five required variables is to set them all to
  ;; zero, and someone who learns that habit against a script carries it to an
  ;; endpoint that does bill.
  (define (price name)
    (if (billed-provider-mode?)
        (cli-environment-integer name)
        (cli-environment-integer name "0")))

  (define (default-context-policy)
    (make-context-policy
     "context:default"
     ;; Bytes, not tokens, and the distinction is worth the comment because
     ;; the old default of 128000 was a token figure wearing a byte's units.
     ;; A byte-level BPE base vocabulary puts the floor at one token per byte,
     ;; so counting bytes bounds tokens from above no matter the tokenizer --
     ;; but a live DeepSeek request measured 3.65 bytes per token, so 128000
     ;; bytes guarded about 35k tokens of a 128k-token window. Sessions were
     ;; dying at a quarter of the model's capacity. 400000 bytes is roughly
     ;; 110k tokens at that ratio and still a hard floor below 128k.
     (cli-environment-integer "NOM_CONTEXT_WINDOW" "400000")
     (cli-environment-integer "NOM_FOLD_NUMERATOR" "1")
     (cli-environment-integer "NOM_FOLD_DENOMINATOR" "2")
     (make-fold-limits
      ;; At or above the route's segment limit, which the capacity check
      ;; requires: a source bound under one segment cannot fold a history whose
      ;; first foldable node is a full-size tool result, and the fold then
      ;; reports nothing to do no matter how long that history gets.
      ;;
      ;; This and the rebase bound below now also set how much a single tool
      ;; call may return. `route-segment-limit` is solved from
      ;; `source + rebase >= ceiling + 2 * turn` -- the condition for a fold to
      ;; have a legal split point at all -- so raising them buys segment size
      ;; and lowering them spends it. At 150000/152400 the solution is 32768
      ;; bytes per call, two calls to a turn. The old 96000/96000 solved to a
      ;; negative number: that route could not fold every history it was able
      ;; to accumulate, and a live audit found the history where it stopped.
      (cli-environment-integer "NOM_FOLD_SOURCE_BYTES" "150000")
      (cli-environment-integer "NOM_FOLD_CANDIDATE_BYTES" "32768")
      ;; What the fold has to rebase is whatever the session appended while its
      ;; summary was being generated. Between requests that is nothing, which
      ;; is why 16000 was survivable; a request that folds mid-flight can add a
      ;; whole segment in that window, so the bound has to be able to hold one.
      ;; Undersizing it is not fatal -- the fold is refused as stale and a
      ;; fresh source is chosen next step -- but it wastes a summary each time.
      ;;
      ;; It is also the right-hand half of the split window described above, so
      ;; it is no longer free to be set on its own account.
      ;;
      ;; There were node counts beside both byte bounds -- 32 sources, 16
      ;; rebases -- partitioning the path's nodes as these partition its bytes,
      ;; and nothing made that partition total. A live audit produced a
      ;; 71-node path, 32 + 16 could not cover it, and every fold in the
      ;; session was refused while both byte bounds sat under half. They are
      ;; gone: bytes are what a window holds, and a node count cannot be
      ;; derived from a byte budget in the first place. `NOM_FOLD_COVERED_PINS`
      ;; went with them -- a global pin is covered by every source, so past the
      ;; cap nothing was foldable, and the bytes it stood for are refused at
      ;; `nom pin` by the capacity preflight rather than at the fold.
      (cli-environment-integer "NOM_FOLD_REBASE_BYTES" "152400"))))

  (define all-tools
    '(read-file list-files search-files write-file apply-patch run-process
                git-status))

  (define (default-pricing)
    `(pricing
      ,(price "NOM_INPUT_MICROS_PER_MILLION")
      ,(price "NOM_CACHE_READ_MICROS_PER_MILLION")
      ,(price "NOM_CACHE_WRITE_MICROS_PER_MILLION")
      ,(price "NOM_OUTPUT_MICROS_PER_MILLION")
      ,(price "NOM_FIXED_MICROS_PER_REQUEST")))

  (define (make-cli-route id kind provider adapter model context-policy split)
    (make-route
     id
     kind
     provider
     adapter
     (cli-environment "NOM_ENDPOINT_SCOPE" "endpoint:default")
     model
     "openai-chat-v1"
     context-policy
     all-tools
     (cli-environment-integer "NOM_OUTPUT_LIMIT" "8192")
     (default-pricing)
     split
     1))

  (define (initial-routes provider adapter model)
    (let* ([context-policy (default-context-policy)]
           [threshold (cli-environment/optional "NOM_SPLIT_THRESHOLD")]
           [coding-split
            (if threshold
                `(cellular
                  1
                  ,(parse-integer 'nom-cli threshold)
                  (research verification)
                  ,(cli-environment-integer
                    "NOM_SPLIT_MAX_COST_NUMERATOR" "3")
                  ,(cli-environment-integer
                    "NOM_SPLIT_MAX_COST_DENOMINATOR" "1"))
                '(never))])
      (list
       (make-cli-route
        "route:coding"
        'coding
        provider
        adapter
        model
        context-policy
        coding-split)
       (make-cli-route
        "route:research"
        'research
        provider
        adapter
        model
        context-policy
        '(never))
       (make-cli-route
        "route:verification"
        'verification
        provider
        adapter
        model
        context-policy
        '(never)))))

  (define (verification-contract)
    (let ([value (cli-environment "NOM_VERIFICATION" "none")])
      (cond
       [(string=? value "tests") '(verification-contract tests)]
       [(string=? value "none") '(verification-contract none)]
       [else (read-canonical value)])))

  (define (needs-recovery? state)
    (or
     (exists
      (lambda (provider)
        (eq? (entity-state provider) 'started))
      (state-entities state 'provider-attempt))
     (exists
      (lambda (effect)
        (eq? (entity-state effect) 'started))
      (state-entities state 'effect-attempt))
     (exists
      (lambda (verification)
        (eq? (entity-state verification) 'running))
      (state-entities state 'verification))))

  (define (drive-session runtime)
    (when (needs-recovery? (runtime-state runtime))
      (runtime-recover! runtime))
    (let loop ([rounds 0] [last '(not-started)])
      (ensure 'nom-cli (< rounds 10000) "drive round bound exceeded")
      (let ([result (runtime-drive-until-blocked! runtime 10000)])
        (cond
         [(runtime-wait! runtime 1000)
          (loop (+ rounds 1) result)]
         [else
          `(drive
            ,rounds
            ,result
            ,(client-pending runtime)
            ,(client-cost runtime))]))))

  (define (with-open-runtime database session providers? procedure)
    (let ([runtime (open-runtime database session providers?)])
      (dynamic-wind
          (lambda () (void))
          (lambda () (procedure runtime))
          (lambda ()
            (runtime-close! runtime)))))

  (define (command-init args)
    (unless (= (length args) 4) (usage))
    (let* ([database (list-ref args 0)]
           [session (list-ref args 1)]
           [workspace
            (canonical-directory (list-ref args 2))]
           [model (list-ref args 3)]
           [provider
            (cli-environment "NOM_PROVIDER_ID" "provider:openai")]
           [adapter (environment-provider-adapter provider)]
           ;; Resolve every fallible configuration value before creating the
           ;; durable session. The open-or-create path also recovers an empty
           ;; row left by a process death during bootstrap.
           [init-text (default-init-text)]
           [policy (environment-policy)]
           [routes
            (initial-routes
             provider
             (provider-adapter-identity adapter)
             model)]
           [budget
            (make-budget
             "budget:session"
             (cli-environment-integer
              "NOM_SESSION_BUDGET_MICROS" "10000000")
             'usd-micros)]
           [store (open-or-create-store database session)]
           [runtime (make-runtime store '())])
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (submission-datum
             (client-initialize!
              runtime
              "input:initialize"
              workspace
              init-text
              policy
              routes
              budget
              "lineage:main"
              "scope:root")))
          (lambda () (runtime-close! runtime)))))

  ;; `send' and `fork' open work; everything after the text -- the scope, the
  ;; verification contract, both budget reads and the complexity estimate --
  ;; is the same for both, because it is the same act. OPEN! receives the
  ;; runtime and the text and calls the client it belongs to. The library layer
  ;; factored this as `client-open!'; the CLI layer had a second copy.
  (define (open-work-command args text-index open!)
    (let ([text (list-ref args text-index)])
      (with-open-runtime
       (list-ref args 0) (list-ref args 1) #f
       (lambda (runtime)
         (open!
          runtime
          (list-ref args 2)
          (root-scope (runtime-state runtime))
          text
          (if (> (length args) (+ text-index 1))
              (string->symbol (list-ref args (+ text-index 1)))
              'coding)
          (verification-contract)
          (cli-environment-integer
           "NOM_REQUEST_CEILING_MICROS" "5000000")
          (cli-environment-integer
           "NOM_ATTEMPT_ALLOCATION_MICROS" "2500000")
          (bytevector-length (string->utf8 text)))))))

  (define (command-send args)
    (unless (or (= (length args) 4) (= (length args) 5)) (usage))
    (open-work-command
     args 3
     (lambda (runtime input-id . rest)
       (apply client-send! runtime input-id rest))))

  ;; A fork is `send' from a node rather than from the frontier. NODE comes
  ;; from `nom context', which lists the frame and its path.
  ;; WORLD is a tree oid this session's log records producing -- the `world`
  ;; field of a receipt, which `nom events` shows. Absent, the fork runs in the
  ;; session's own workspace, which is what a fork over conversation wants. A
  ;; fork over EDITS wants a world, or both branches write to one tree and the
  ;; second is correctly and uselessly refused by its own precondition.
  ;; research/WORLD-AUTHORITY.md.
  (define (command-fork args)
    (unless (or (= (length args) 5) (= (length args) 6)) (usage))
    (let ([node (list-ref args 3)]
          [world (cli-environment "NOM_FORK_WORLD" "")]
          [environment (cli-environment "NOM_FORK_ENVIRONMENT" "")])
      (open-work-command
       args 4
       (lambda (runtime input-id . rest)
         (apply
          client-fork! runtime input-id node
          (append rest
                  (list (if (string=? world "")
                            #f
                            `(world ,world)))
                  (list (if (string=? environment "")
                            #f
                            (read-canonical environment)))))))))

  ;; CELL is a terminal forked cell whose receipts name a world; PROMOTION is the
  ;; id the decision is recorded under. Unlike `fork', this changes the SESSION's
  ;; world, which is why it is a principal command and why the runtime must still
  ;; observe the workspace before applying. research/PROMOTE-AUTHORITY.md.
  (define (command-promote args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-promote!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4))))))

  ;; ASSUMPTION is a premise recorded by a principal; SCOPE is the scope it
  ;; is held under. research/ASSUMPTION-AUTHORITY.md.
  (define (command-assume args)
    (unless (= (length args) 6) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-assume!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4)
         (list-ref args 5))))))

  ;; TEXT is the reason the premise is withdrawn.
  (define (command-retract args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-retract!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4))))))

  ;; LINEAGE is the frame to correct; absent, the session's own. A delegated or
  ;; forked cell runs in a frame of its own and does not compile the session's,
  ;; so steering one without naming its frame put the correction where that cell
  ;; would never read it. `nom context' lists the frames.
  (define (command-steer args)
    (unless (and (>= (length args) 4) (<= (length args) 6)) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (apply
         client-steer!
         runtime
         (list-ref args 2)
         (if (>= (length args) 5)
             (list-ref args 4)
             (root-scope (runtime-state runtime)))
         (list-ref args 3)
         (if (= (length args) 6)
             (list (list-ref args 5))
             '()))))))

  (define (command-revise-configuration args)
    (unless (= (length args) 6) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-revise-configuration!
         runtime
         (list-ref args 2)
         (parse-integer 'nom-cli (list-ref args 3))
         (read-canonical (list-ref args 4))
         (read-canonical (list-ref args 5)))))))

  ;; Value-Order Correlation over the session's assessments, surfaced in
  ;; `nom status' so the progress signal is something an operator sees rather
  ;; than a library function nobody calls. 'insufficient-data is honest until
  ;; two scored assessments exist.
  (define (voc-line runtime)
    (let ([state (runtime-state runtime)])
      `(voc ,(voc-progress state)
            (assessments ,(length (state-entities state 'assessment))))))

  (define (command-projection name args)
    ;; `context' takes an optional third argument, the frame to walk. Every
    ;; other projection is session-wide and takes exactly two.
    (unless (or (= (length args) 2)
                (and (= (length args) 3) (eq? name 'context)))
      (usage))
    (with-open-runtime
     (car args) (cadr args) #f
     (lambda (runtime)
       (case name
         [(status)
          (let ([datum (client-status runtime)])
            ;; VOC rides after the datum: a separate line an operator can grep.
            (write (voc-line runtime))
            (newline)
            datum)]
         [(assessments) (client-assessments runtime)]
         [(chat) (client-chat runtime)]
         [(development) (client-development runtime)]
         [(context)
          (if (= (length args) 3)
              (client-context runtime (caddr args))
              (client-context runtime))]
         [(cost) (client-cost runtime)]
         [(pending) (client-pending runtime)]
         [(snapshot) (client-snapshot runtime)]))))

  ;; The outcome projection, paged by the same cursor as `nom events`. A
  ;; trajectory that can only be reached from inside a Scheme process is an
  ;; internal record rather than an evaluable object (ASSUMPTIONS.md A10); this
  ;; is what hands it to a verifier, a benchmark, or a person. Read-only.
  (define (command-trajectory args)
    (unless (or (= (length args) 2) (= (length args) 3)) (usage))
    (with-open-runtime
     (car args) (cadr args) #f
     (lambda (runtime)
       (client-trajectory
        runtime
        (if (= (length args) 3)
            (parse-integer 'nom-cli (caddr args))
            0)))))

  (define (command-ledger args)
    ;; Aggregation is the one read that spans sessions, so it opens each one in
    ;; turn through the ordinary path -- `open-store` verifies, replays and
    ;; closes -- rather than reaching into the database behind the store. That
    ;; makes it slow in proportion to the store, and correct for the same reason
    ;; every other read is: it sees exactly what a session's own reader sees.
    ;;
    ;; Sessions are opened one at a time and closed before the next. Holding all
    ;; of them open at once would multiply the resident state of the whole store
    ;; by nothing useful, since only the trajectory survives the fold.
    (unless (or (= (length args) 1) (= (length args) 2)) (usage))
    (let ([database (car args)]
          [after (if (= (length args) 2)
                     (parse-integer 'nom-cli (cadr args))
                     0)])
      (ledger->datum
       (ledger-of
        (map
         (lambda (row)
           (let ([store (open-store database (car row))])
             (dynamic-wind
                 (lambda () (void))
                 (lambda () (trajectory-of (store-state store)))
                 (lambda () (close-store! store)))))
         (store-sessions database)))
       after)))

  (define (command-events args)
    (unless (or (= (length args) 2) (= (length args) 3)) (usage))
    (with-open-runtime
     (car args) (cadr args) #f
     (lambda (runtime)
       (client-events
        runtime
        (if (= (length args) 3)
            (parse-integer 'nom-cli (caddr args))
            0)))))

  (define (command-drive args)
    (unless (= (length args) 2) (usage))
    (with-open-runtime
     (car args) (cadr args) #t drive-session))

  (define (command-recover args)
    (unless (= (length args) 2) (usage))
    (with-open-runtime
     (car args) (cadr args) #f runtime-recover!))

  (define (command-grant args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-grant!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4))))))

  (define (command-deny args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-deny!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4))))))

  (define (command-respond args)
    (unless (= (length args) 6) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-respond!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4)
         (list-ref args 5))))))

  (define (command-cancel args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-cancel!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4))))))

  (define (command-pin args)
    (unless (= (length args) 7) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-pin!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4)
         (if (string=? (list-ref args 5) "global")
             '(global)
             `(node ,(list-ref args 5)))
         (list-ref args 6))))))

  (define (command-unpin args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-unpin!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (if (string=? (list-ref args 4) "none")
             #f
             (list-ref args 4)))))))

  (define (command-retry-fold args)
    (unless (= (length args) 4) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-retry-fold!
         runtime
         (list-ref args 2)
         (list-ref args 3))))))

  ;; SUBJECT is a work-request id or `-` for the session as a whole. CRITERIA
  ;; and SCORE are canonical data (quote them for the shell); EVIDENCE, when
  ;; given, is free text published as an artifact the assessment cites. The
  ;; judged trajectory prefix is pinned at the store's current head sequence:
  ;; the operator is judging what the store holds at the moment they say so.
  (define (command-assess args)
    (unless (memv (length args) '(7 8)) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (let* ([subject
               (let ([value (list-ref args 3)])
                 (if (string=? value "-") #f value))]
              [evidence
               (and (= (length args) 8)
                    (runtime-publish-text! runtime (list-ref args 7)))])
         (submission-datum
          (client-record-assessment!
           runtime
           (list-ref args 2)
           (string-append "assessment:" (list-ref args 2))
           subject
           (state-head-sequence (runtime-state runtime))
           (list-ref args 4)
           (read-canonical (list-ref args 5))
           (read-canonical (list-ref args 6))
           evidence))))))

  (define (command-react args)
    (unless (= (length args) 6) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-react!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4)
         (list-ref args 5))))))

  (define (command-unreact args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-remove-reaction!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4))))))

  (define (command-reconcile-effect args)
    (unless (= (length args) 4) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (let ([candidate
              (reconcile-effect-candidate!
               (runtime-store runtime)
               (runtime-state runtime)
               (list-ref args 3))])
         (if (not candidate)
             `(reconciliation-unavailable ,(list-ref args 3))
             (submission-datum
              (client-reconcile-effect!
               runtime
               (list-ref args 2)
               (list-ref args 3)
               (reconciliation-candidate-classification candidate)
               (reconciliation-candidate-receipt candidate))))))))

  (define (command-resolve-effect args)
    (unless (= (length args) 6) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (let* ([classification
               (string->symbol (list-ref args 4))]
              [_classification
               (ensure 'nom-cli
                       (memq classification '(succeeded failed))
                       "effect resolution must be succeeded or failed")]
              [evidence
               (runtime-publish-text!
                runtime
                (string-append
                 "Manual effect reconciliation: "
                 (list-ref args 5)))]
              [receipt
               `(receipt
                 ,evidence
                 #f
                 ()
                 ()
                 ()
                 manual-decision #f)])
         (submission-datum
          (client-reconcile-effect!
           runtime
           (list-ref args 2)
           (list-ref args 3)
           classification
           receipt))))))

  (define (command-reconcile-charge args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-reconcile-charge!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (parse-integer 'nom-cli (list-ref args 4))
         '(cli-billing-reconciliation))))))

  (define (command-release-exposure args)
    (unless (= (length args) 5) (usage))
    (with-open-runtime
     (list-ref args 0) (list-ref args 1) #f
     (lambda (runtime)
       (submission-datum
        (client-release-exposure!
         runtime
         (list-ref args 2)
         (list-ref args 3)
         (list-ref args 4))))))

  (define (command-verify-store args)
    (unless (= (length args) 2) (usage))
    (let ([store (open-store (car args) (cadr args))])
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (store-verify! store)
            `(store-valid
              ,(store-session-id store)
              ,(state-head-sequence (store-state store))))
          (lambda () (close-store! store)))))

  ;; The TUI needs steering and cancellation to race live provider/tool work
  ;; inside one runtime, not from another process holding a stale replay head.
  ;; This small line protocol keeps one Scheme runtime as the session writer
  ;; while leaving rendering and key handling replaceable.
  (define-record-type service-request
    (fields id command arguments error))

  (define-record-type service-state
    (fields lock
            (mutable requests)
            (mutable eof?)
            (mutable driving?)))

  (define service-poll-duration
    (make-time 'time-duration 10000000 0))

  (define (parse-service-request line)
    (guard
        [condition
         (else
          (make-service-request
           #f #f '() (condition-message condition)))]
      (let ([value (read-canonical line)])
        (if (and (list? value) (>= (length value) 3))
            (match-tagged-list
             (take-up-to 3 value)
             [(request id command)
              (ensure 'nom-service
                      (and (string? id)
                           (positive? (string-length id)))
                      "request ID must be a non-empty string")
              (ensure 'nom-service
                      (symbol? command)
                      "request command must be a symbol")
              (make-service-request
               id command (drop-up-to 3 value) #f)]
             [else
              (make-service-request
               #f #f '()
               "expected (request ID COMMAND ARGUMENT ...)")])
            (make-service-request
             #f #f '() "expected (request ID COMMAND ARGUMENT ...)")))))

  ;; The queue is the other unbounded resource on this boundary. BONE-7 bounded
  ;; one line; nothing bounded how many lines could be waiting behind it, and a
  ;; client that pipelines faster than the loop dispatches grows the process by up
  ;; to a line bound per request.
  ;;
  ;; Backpressure rather than refusal: stop reading, let the pipe fill, let the
  ;; writer block. Nothing is lost and the protocol does not grow an error the
  ;; client would have to understand. It cannot deadlock, because the main loop
  ;; pops before it does anything else on every iteration and never needs a new
  ;; request to make progress -- so a full queue is always a queue that is about
  ;; to be drained.
  (define service-queue-limit 64)

  (define (service-enqueue! state request)
    (let loop ()
      (mutex-acquire (service-state-lock state))
      (if (< (length (service-state-requests state)) service-queue-limit)
          (begin
            (service-state-requests-set!
             state
             (append (service-state-requests state) (list request)))
            (mutex-release (service-state-lock state)))
          (begin
            (mutex-release (service-state-lock state))
            (sleep service-poll-duration)
            (loop)))))

  (define (service-mark-eof! state)
    (mutex-acquire (service-state-lock state))
    (service-state-eof?-set! state #t)
    (mutex-release (service-state-lock state)))

  (define (service-pop! state)
    (mutex-acquire (service-state-lock state))
    (let ([requests (service-state-requests state)])
      (if (null? requests)
          (begin
            (mutex-release (service-state-lock state))
            #f)
          (let ([request (car requests)])
            (service-state-requests-set! state (cdr requests))
            (mutex-release (service-state-lock state))
            request))))

  (define (service-observed-eof? state)
    (mutex-acquire (service-state-lock state))
    (let ([value (service-state-eof? state)])
      (mutex-release (service-state-lock state))
      value))

  ;; The protocol's line bound, enforced where the line is read rather than after
  ;; it is whole.
  ;;
  ;; `read-canonical` bounds what it will parse, but by then the reader has
  ;; already allocated the entire line, so the bound only applies to input that
  ;; was going to terminate anyway. Feeding `nom serve` 100 MB with no newline in
  ;; it took the process to 3 GB resident without the bound being consulted once,
  ;; and the process that dies to the OOM killer is the one holding the exclusive
  ;; write lease. A bound that only holds for well-formed input is not a bound.
  (define (character-utf8-length character)
    (let ([code-point (char->integer character)])
      (cond
       [(< code-point #x80) 1]
       [(< code-point #x800) 2]
       [(< code-point #x10000) 3]
       [else 4])))

  (define (read-service-line input)
    (let loop ([characters '()] [count 0])
      (let ([character (get-char input)])
        (cond
         [(eof-object? character)
          (if (null? characters)
              character
              (list->string (reverse characters)))]
         [(char=? character #\newline)
          (list->string (reverse characters))]
         ;; Counted in the encoded bytes the client actually sent, because the
         ;; limit is a byte bound: counting characters let a line of four-byte
         ;; characters grow to four times the bound the comment above promises.
         [(>= count canonical-byte-limit) 'overlong]
         [else
          (loop
           (cons character characters)
           (+ count (character-utf8-length character)))]))))

  ;; Resynchronize on the next line rather than closing the connection. An
  ;; overlong line is a protocol violation, but it is the same *kind* of violation
  ;; as an unparseable one, which already answers with an error and carries on.
  ;; Draining allocates nothing, so a client that never sends a newline gets a
  ;; busy reader and not a growing one.
  (define (skip-service-line input)
    (let loop ()
      (let ([character (get-char input)])
        (cond
         [(eof-object? character) #f]
         [(char=? character #\newline) #t]
         [else (loop)]))))

  (define (service-reader state input)
    (let loop ()
      (let ([line (read-service-line input)])
        (cond
         [(eof-object? line) (service-mark-eof! state)]
         [(eq? line 'overlong)
          (service-enqueue!
           state
           (make-service-request
            #f #f '() "request line exceeds the protocol byte bound"))
          (if (skip-service-line input)
              (loop)
              (service-mark-eof! state))]
         [else
          (service-enqueue! state (parse-service-request line))
          (loop)]))))

  (define (service-require-string who value)
    (ensure who (string? value) "expected string" value)
    value)

  (define (service-require-kind value)
    (ensure 'nom-service
            (memq value '(coding research verification))
            "invalid work kind"
            value)
    value)

  (define (service-dispatch runtime state command arguments)
    (match-tagged-list
     (cons command arguments)
     [(snapshot)
      `(session-snapshot
        ,(service-state-driving? state)
        ,(client-snapshot runtime))]
     [(drive)
      (when (needs-recovery? (runtime-state runtime))
        (runtime-recover! runtime))
      (service-state-driving?-set! state #t)
      '(driving)]
     [(recover)
      (runtime-recover! runtime)]
     [(verify-store)
      (store-verify! (runtime-store runtime))
      `(store-valid
        ,(store-session-id (runtime-store runtime))
        ,(state-head-sequence (runtime-state runtime)))]
     [(input-status input-id)
      (client-input-status
       runtime
       (service-require-string 'nom-service input-id))]
     [(send input-id text kind)
      (service-require-string 'nom-service input-id)
      (service-require-string 'nom-service text)
      (service-require-kind kind)
      (client-send!
       runtime
       input-id
       (root-scope (runtime-state runtime))
       text
       kind
       (verification-contract)
       (cli-environment-integer
        "NOM_REQUEST_CEILING_MICROS" "5000000")
       (cli-environment-integer
        "NOM_ATTEMPT_ALLOCATION_MICROS" "2500000")
       (bytevector-length (string->utf8 text)))]
     [(steer input-id text)
      (submission-datum
       (client-steer!
        runtime
        (service-require-string 'nom-service input-id)
        (root-scope (runtime-state runtime))
        (service-require-string 'nom-service text)))]
     [(react input-id reaction-id message-id emoji)
      (submission-datum
       (client-react!
        runtime
        (service-require-string 'nom-service input-id)
        (service-require-string 'nom-service reaction-id)
        (service-require-string 'nom-service message-id)
        (service-require-string 'nom-service emoji)))]
     [(unreact input-id reaction-id)
      (submission-datum
       (client-remove-reaction!
        runtime
        (service-require-string 'nom-service input-id)
        (service-require-string 'nom-service reaction-id)
        "user-removed"))]
     [(grant input-id approval-id digest)
      (submission-datum
       (client-grant!
        runtime
        (service-require-string 'nom-service input-id)
        (service-require-string 'nom-service approval-id)
        (service-require-string 'nom-service digest)))]
     [(deny input-id approval-id reason)
      (submission-datum
       (client-deny!
        runtime
        (service-require-string 'nom-service input-id)
        (service-require-string 'nom-service approval-id)
        (service-require-string 'nom-service reason)))]
     [(respond input-id await-id question-id text)
      (submission-datum
       (client-respond!
        runtime
        (service-require-string 'nom-service input-id)
        (service-require-string 'nom-service await-id)
        (service-require-string 'nom-service question-id)
        (service-require-string 'nom-service text)))]
     [(cancel input-id scope reason)
      (submission-datum
       (client-cancel!
        runtime
        (service-require-string 'nom-service input-id)
        (service-require-string 'nom-service scope)
        (service-require-string 'nom-service reason)))]
     [else
      (error 'nom-service
             "unknown or malformed service request"
             command
             arguments)]))

  (define (service-respond runtime state request)
    (if (service-request-error request)
        (emit
         `(response
           ,(service-request-id request)
           error
           ,(service-request-error request)))
        (guard
            [condition
             (else
              (emit
               `(response
                 ,(service-request-id request)
                 error
                 ,(condition-message condition))))]
          (emit
           `(response
             ,(service-request-id request)
             ok
             ,(service-dispatch
               runtime
               state
               (service-request-command request)
               (service-request-arguments request)))))))

  (define (serve-runtime runtime input)
    (let* ([state (make-service-state (make-mutex) '() #f #f)]
           [reader (fork-thread (lambda () (service-reader state input)))])
      (emit `(nom-service 1 ,(store-session-id (runtime-store runtime))))
      (let loop ()
        (cond
         [(service-pop! state)
          => (lambda (request)
               (service-respond runtime state request)
               (loop))]
         [(service-state-driving? state)
          (let ([result (runtime-drive-until-blocked! runtime 100)])
            (if (or
                 (and (pair? result)
                      (eq? (car result) 'drive-limit))
                 (runtime-wait! runtime 0))
                (sleep service-poll-duration)
                (service-state-driving?-set! state #f))
            (loop))]
         [(service-observed-eof? state)
          (thread-join reader)
          '(service-stopped)]
         [else
          (sleep service-poll-duration)
          (loop)]))))

  (define (command-serve args)
    (unless (= (length args) 2) (usage))
    ;; Chez may fill-buffer its process standard input and therefore wait for
    ;; EOF before returning one short pipe line.  The service needs each command
    ;; immediately, so duplicate /dev/stdin as an explicitly unbuffered port.
    (let ([input
           (open-file-input-port
            "/dev/stdin"
            (file-options)
            (buffer-mode none)
            (native-transcoder))])
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (with-exclusive-file-lease
             (car args)
             (lambda ()
               (with-open-runtime
                (car args)
                (cadr args)
                #t
                (lambda (runtime) (serve-runtime runtime input))))))
          (lambda () (close-port input)))))

  ;; The command table is the one source of truth about what the CLI can do:
  ;; the verb, its handler, and whether it takes the exclusive write lease.
  ;; `cli-commands' and `mutating-cli-commands' are DERIVED from it. The hand
  ;; list this replaced could silently omit a new mutating verb -- `promote'
  ;; was absent from it and no test could tell -- and a derived list cannot.
  ;;
  ;; `init' is not leased here: `cli-main' special-cases it because on a first
  ;; run the database does not exist for the lease's `canonical-path' to
  ;; resolve.
  (define (projection-command name)
    (lambda (args) (command-projection name args)))

  (define (command-table)
    (list
     (list 'init command-init #f)
     (list 'send command-send #t)
     (list 'fork command-fork #t)
     (list 'promote command-promote #t)
     (list 'assume command-assume #t)
     (list 'retract command-retract #t)
     (list 'steer command-steer #t)
     (list 'revise-configuration command-revise-configuration #t)
     (list 'drive command-drive #t)
     (list 'recover command-recover #t)
     (list 'serve command-serve #f)
     (list 'status (projection-command 'status) #f)
     (list 'assessments (projection-command 'assessments) #f)
     (list 'chat (projection-command 'chat) #f)
     (list 'development (projection-command 'development) #f)
     (list 'context (projection-command 'context) #f)
     (list 'cost (projection-command 'cost) #f)
     (list 'pending (projection-command 'pending) #f)
     (list 'snapshot (projection-command 'snapshot) #f)
     (list 'events command-events #f)
     (list 'trajectory command-trajectory #f)
     (list 'ledger command-ledger #f)
     (list 'grant command-grant #t)
     (list 'deny command-deny #t)
     (list 'respond command-respond #t)
     (list 'cancel command-cancel #t)
     (list 'pin command-pin #t)
     (list 'unpin command-unpin #t)
     (list 'retry-fold command-retry-fold #t)
     (list 'assess command-assess #t)
     (list 'react command-react #t)
     (list 'unreact command-unreact #t)
     (list 'reconcile-effect command-reconcile-effect #t)
     (list 'resolve-effect command-resolve-effect #t)
     (list 'reconcile-charge command-reconcile-charge #t)
     (list 'release-exposure command-release-exposure #t)
     (list 'verify-store command-verify-store #f)))

  (define (entry-verb entry) (car entry))
  (define (entry-handler entry) (car (cdr entry)))
  (define (entry-mutating? entry) (car (cdr (cdr entry))))

  (define cli-commands
    (map entry-verb (command-table)))

  (define mutating-cli-commands
    (map entry-verb (filter entry-mutating? (command-table))))

  (define (dispatch-command command args)
    (let ([entry (assq command (command-table))])
      (if entry
          ((entry-handler entry) args)
          (usage))))

  ;; ARGUMENTS comes from the program, not from `(command-line)', so a test
  ;; can load this library without running the CLI.
  (define (cli-main arguments)
    (guard
        [condition
         (else
          (emit
           `(error
             ,(condition-message condition)
             ,(if (irritants-condition? condition)
                  (filter
                   canonical-datum?
                   (condition-irritants condition))
                  '())))
          (exit 1))]
      ;; The exit happens out here, never inside a dispatch: mutating commands
      ;; run under `with-exclusive-file-lease', whose dynamic-wind releases the
      ;; mutex on the way out, and `exit' does not unwind.
      (let ()
        (when (null? arguments) (usage))
        (let ([command (string->symbol (car arguments))]
              [args (cdr arguments)])
          (define (run)
            (cond
             [(eq? command 'serve)
              (command-serve args)]
             ;; `init' mutates -- `command-init' performs a durable
             ;; `store-submit!' on the open-or-create path -- so it was writing
             ;; to a database while another `nom serve' held the lease. It
             ;; cannot simply join the mutating list, because the lease
             ;; resolves its target with `canonical-path' and on a first run
             ;; the database does not exist yet.
             ;;
             ;; The lease is therefore taken exactly when there is something
             ;; to race with. If the file is absent no `serve' can be holding a
             ;; lease on it, and two simultaneous first runs are already
             ;; serialized by the store's own exclusive-locking fence; if the
             ;; file is present, this is the re-initialization path the defect
             ;; was reported against.
             [(eq? command 'init)
              (when (null? args) (usage))
              (if (file-exists? (car args))
                  (with-exclusive-file-lease
                   (car args)
                   (lambda () (emit (dispatch-command command args))))
                  (emit (dispatch-command command args)))]
             [(memq command mutating-cli-commands)
              (when (null? args) (usage))
              (with-exclusive-file-lease
               (car args)
               (lambda ()
                 (emit (dispatch-command command args))))]
             [else
              (emit (dispatch-command command args))]))
          (let ([result (run)])
            (when (rejected-submission? result)
              (exit submission-rejected-exit-code)))))))
  )
