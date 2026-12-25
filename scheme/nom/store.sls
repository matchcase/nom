(library (nom store)
  (export open-store
          create-store
          open-or-create-store
          close-store!
          store?
          store-path
          store-session-id
          store-state
          store-closed?
          store-submit!
          store-submit/fault!
          submission?
          submission-status
          submission-result
          submission-state
          submission-batch
          store-input-binding
          store-batches
          store-verify!
          store-rebuild-outbox!
          publish-artifact!
          artifact-ref?
          artifact-ref-digest
          artifact-ref-length
          artifact-ref-mime
          artifact-exists?
          read-artifact
          store-schema-version
          store-sessions)
  (import (chezscheme)
          (nom base)
          (nom artifact)
          (nom domain)
          (nom sqlite))

  ;; Bumped to 3 when `work-attempt` gained `lineage` (the cell's frame).
  ;;
  ;; Bumped to 8 when `work-attempt` gained `environment` (the cell's premise
  ;; set), the third position beside `lineage` and `world`. The versions in
  ;; between tracked other durable-field changes; only these two are recorded
  ;; here, where the reason is load-bearing.
  ;;
  ;; `normalize-fields' compares an entity's field set against the schema
  ;; EXACTLY, so every `entity-created work-attempt' event written before
  ;; that change is refused at decode. Leaving the version at 2 meant such a
  ;; database was accepted at open and then failed mid-replay with a raw
  ;; normalize-fields error naming a field list -- instead of the honest
  ;; "this database predates a schema change" the version check exists to
  ;; give. Any future change to a durable entity's field set belongs here
  ;; too; the check is cheap and the alternative is a confusing crash deep
  ;; inside a replay.
  (define current-schema-version 8)

  (define-record-type store
    (fields database
            path
            session-id
            (mutable state)
            (mutable closed?)
            lock))

  (define-record-type submission
    (fields status result state batch))

  (define (store-schema-version)
    current-schema-version)

  (define schema-sql
    "CREATE TABLE IF NOT EXISTS nom_metadata (
       key TEXT PRIMARY KEY,
       value TEXT NOT NULL
     );
     CREATE TABLE IF NOT EXISTS nom_sessions (
       session_id TEXT PRIMARY KEY,
       schema_version INTEGER NOT NULL,
       head_sequence INTEGER NOT NULL
     );
     CREATE TABLE IF NOT EXISTS nom_inputs (
       session_id TEXT NOT NULL,
       input_id TEXT NOT NULL,
       identity TEXT NOT NULL,
       input_schema INTEGER NOT NULL,
       payload TEXT NOT NULL,
       input_digest TEXT NOT NULL,
       result TEXT NOT NULL,
       first_sequence INTEGER NOT NULL,
       last_sequence INTEGER NOT NULL,
       batch_id TEXT,
       PRIMARY KEY(session_id, input_id),
       FOREIGN KEY(session_id) REFERENCES nom_sessions(session_id)
     );
     CREATE TABLE IF NOT EXISTS nom_batches (
       session_id TEXT NOT NULL,
       batch_id TEXT NOT NULL,
       input_id TEXT NOT NULL,
       first_sequence INTEGER NOT NULL,
       event_count INTEGER NOT NULL,
       result TEXT NOT NULL,
       PRIMARY KEY(session_id, batch_id),
       UNIQUE(session_id, first_sequence),
       FOREIGN KEY(session_id, input_id)
         REFERENCES nom_inputs(session_id, input_id)
         DEFERRABLE INITIALLY DEFERRED
     );
     CREATE TABLE IF NOT EXISTS nom_events (
       session_id TEXT NOT NULL,
       sequence INTEGER NOT NULL,
       event_id TEXT NOT NULL,
       batch_id TEXT NOT NULL,
       batch_index INTEGER NOT NULL,
       batch_count INTEGER NOT NULL,
       digest TEXT NOT NULL,
       datum TEXT NOT NULL,
       PRIMARY KEY(session_id, sequence),
       UNIQUE(session_id, event_id),
       FOREIGN KEY(session_id, batch_id)
         REFERENCES nom_batches(session_id, batch_id)
         DEFERRABLE INITIALLY DEFERRED
     );
     CREATE TABLE IF NOT EXISTS nom_outbox (
       session_id TEXT NOT NULL,
       obligation_id TEXT NOT NULL,
       cause_event_id TEXT NOT NULL,
       kind TEXT NOT NULL,
       payload TEXT NOT NULL,
       state TEXT NOT NULL CHECK(state IN ('ready', 'consumed')),
       created_sequence INTEGER NOT NULL,
       consumed_sequence INTEGER,
       PRIMARY KEY(session_id, obligation_id)
     );
     CREATE INDEX IF NOT EXISTS nom_outbox_ready
       ON nom_outbox(session_id, state, created_sequence, obligation_id);
     CREATE TABLE IF NOT EXISTS nom_artifacts (
       digest TEXT PRIMARY KEY,
       length INTEGER NOT NULL,
       mime TEXT NOT NULL,
       bytes BLOB NOT NULL
     );")

  (define (check-store who value)
    (ensure who
            (and (store? value) (not (store-closed? value)))
            "store is closed or invalid"
            value))

  (define (with-store-lock store thunk)
    (mutex-acquire (store-lock store))
    (dynamic-wind
        (lambda () (void))
        thunk
        (lambda () (mutex-release (store-lock store)))))

  (define (configure-database! database)
    (sqlite-execute! database "PRAGMA foreign_keys = ON")
    (sqlite-execute! database "PRAGMA busy_timeout = 0")
    ;; The result is checked, not discarded. SQLite answers a `journal_mode`
    ;; request with the mode actually in force, and it can decline -- a
    ;; read-only directory or an unsupported filesystem silently leaves the
    ;; database in rollback-journal mode. That is a durability posture the rest
    ;; of this file assumes it has, so discovering it here beats not
    ;; discovering it.
    (let ([mode (sqlite-query-one database "PRAGMA journal_mode = WAL")])
      (ensure 'open-store
              (and mode
                   (pair? mode)
                   (string-ci=? (car mode) "wal"))
              "SQLite did not enter WAL journal mode"
              mode))
    (sqlite-execute! database "PRAGMA synchronous = FULL")
    ;; EXCLUSIVE locking mode is retained by this connection across commits.
    ;; It is the local single-writer fence; another runtime fails closed.
    (let ([mode
              (sqlite-query-one database "PRAGMA locking_mode = EXCLUSIVE")])
      (ensure 'open-store
              (and mode
                   (pair? mode)
                   (string-ci=? (car mode) "exclusive"))
              "SQLite did not enter exclusive locking mode"
              mode))
    ;; Force acquisition now rather than discovering a competing writer at
    ;; first semantic dispatch.
    (sqlite-with-transaction database (lambda () (void))))

  (define (migrate! database)
    (let* ([row (sqlite-query-one database "PRAGMA user_version")]
           [version (if row (car row) 0)])
      (cond
       [(zero? version)
        (sqlite-with-transaction
         database
         (lambda ()
           (sqlite-execute! database schema-sql)
           (sqlite-execute!
            database
            (string-append
             "PRAGMA user_version = "
             (number->string current-schema-version)))
           (sqlite-execute!
            database
            "INSERT OR REPLACE INTO nom_metadata(key, value)
                VALUES ('schema', ?)"
            (list (number->string current-schema-version)))))]
       [(= version current-schema-version)
        (sqlite-execute! database schema-sql)]
       [(> version current-schema-version)
        (error 'open-store
               "database schema is newer than this runtime"
               version
               current-schema-version)]
       [else
        (error 'open-store
               "database requires an unavailable migration"
               version
               current-schema-version)])))

  (define (load-batches database session-id)
    (let* ([batch-rows
            (sqlite-query
             database
             "SELECT batch_id, input_id, first_sequence, event_count, result
                  FROM nom_batches
                 WHERE session_id = ?
                 ORDER BY first_sequence"
             (list session-id))]
           [known-batches (make-hashtable string-hash string=?)]
           [events-by-batch (make-hashtable string-hash string=?)])
      (for-each
       (lambda (row)
         (hashtable-set! known-batches (list-ref row 0) #t))
       batch-rows)
      ;; One ordered event scan avoids an N+1 query per reducer input at
      ;; startup.  Grouping is local and bounded by the rows already stored.
      (for-each
       (lambda (event-row)
         (let* ([batch-id-value (list-ref event-row 2)]
                [event
                 (datum->event
                  (read-canonical (list-ref event-row 6)))])
           (ensure 'open-store
                   (and
                    (hashtable-ref known-batches batch-id-value #f)
                    (event? event)
                    (string=? (event-session event) session-id)
                    (= (event-sequence event) (list-ref event-row 0))
                    (string=?
                     (event-id event) (list-ref event-row 1))
                    (string=?
                     (event-batch-id event) batch-id-value)
                    (= (event-batch-index event) (list-ref event-row 3))
                    (= (event-batch-count event) (list-ref event-row 4))
                    (string=?
                     (event-digest event) (list-ref event-row 5)))
                   "event columns disagree with canonical datum"
                   event-row)
           (hashtable-set!
            events-by-batch
            batch-id-value
            (cons
             event
             (hashtable-ref
              events-by-batch batch-id-value '())))))
       (sqlite-query
        database
        "SELECT sequence, event_id, batch_id, batch_index,
                  batch_count, digest, datum
             FROM nom_events
            WHERE session_id = ?
            ORDER BY sequence"
        (list session-id)))
      (map
       (lambda (row)
         (let* ([batch-id-value (list-ref row 0)]
                [input-id (list-ref row 1)]
                [first-sequence (list-ref row 2)]
                [count (list-ref row 3)]
                [result (read-canonical (list-ref row 4))]
                [events
                 (reverse
                  (hashtable-ref
                   events-by-batch batch-id-value '()))])
           (ensure 'open-store
                   (and
                    (string=?
                     batch-id-value
                     (string-append
                      session-id
                      ":b"
                      (number->string first-sequence)))
                    (positive? count)
                    (= count (length events))
                    (for-all
                     (lambda (event index)
                       (and
                        (= (event-sequence event)
                           (+ first-sequence index))
                        (= (event-batch-index event) index)
                        (= (event-batch-count event) count)
                        (string=?
                         (event-batch-id event) batch-id-value)))
                     events
                     (iota count))
                    (exists
                     (lambda (event)
                       (member
                        `(input ,input-id)
                        (event-causes event)))
                     events))
                   "stored batch columns or event interval disagree"
                   batch-id-value
                   count
                   (length events))
           (datum->batch
            `(batch 1 ,batch-id-value ,result ,events))))
       batch-rows)))

  ;; A writer holds the store under `locking_mode = EXCLUSIVE` with no busy
  ;; timeout, so every other process -- including a read-only `nom status` --
  ;; fails at open. That is the intended posture, and it is why `nom serve`
  ;; exists. What was not intended is the diagnosis: contention surfaced as the
  ;; raw `SQLite operation failed ("PRAGMA journal_mode = WAL" 5 5 "database is
  ;; locked")`, while the write path answers the very same contention with
  ;; "session is held by another nom writer". An operator running `nom status`
  ;; in a second terminal during a drive got the leak, not the remedy.
  (define (open-database path)
    (let ([database (sqlite-open path)])
      (guard
          [condition
           (else
            (guard [close-condition (else (void))]
              (sqlite-close! database))
            (if (sqlite-contention-error? condition)
                (error 'open-store
                       "store is held by another nom process; read it through nom serve"
                       path)
                (raise condition)))]
        (configure-database! database)
        (migrate! database)
        database)))

  ;; The one read in this library that is not about a single session.
  ;;
  ;; Every other entry point here takes a session id, because everything nom
  ;; does happens inside one. Aggregation does not: `(nom ledger)` reads a
  ;; population, and a population has to be enumerable before it can be folded.
  ;; This is deliberately the whole of that addition -- ids and head sequences,
  ;; no state, no batches, no replay. The caller opens whichever sessions it
  ;; actually wants, through the ordinary `open-store` path with the ordinary
  ;; verification, so nothing here becomes a second way to read a session.
  ;;
  ;; Ordered by id rather than by insertion, so a listing is stable across
  ;; processes and comparable between two copies of a store.
  (define (store-sessions path)
    (let ([database (open-database path)])
      (guard
          [condition
           (else
            (guard [close-condition (else (void))]
              (sqlite-close! database))
            (raise condition))]
        ;; Decoded before the close, and closed exactly once. Closing first
        ;; and mapping afterwards leaves the handler above able to close a
        ;; second time if anything in the decode raises, which is a double
        ;; free on the sqlite handle reached by an error path no test covers.
        (let* ([rows
                (sqlite-query
                 database
                 "SELECT session_id, schema_version, head_sequence
                      FROM nom_sessions
                     ORDER BY session_id ASC")]
               [decoded
                (map
                 (lambda (row) (list (car row) (cadr row) (caddr row)))
                 rows)])
          (sqlite-close! database)
          decoded))))

  (define (create-store path session-id)
    (require-id 'create-store session-id)
    (let ([database (open-database path)])
      (guard
          [condition
           (else
            (guard [close-condition (else (void))]
              (sqlite-close! database))
            (raise condition))]
        (sqlite-with-transaction
         database
         (lambda ()
           (ensure 'create-store
                   (not
                    (sqlite-query-one
                     database
                     "SELECT 1 FROM nom_sessions WHERE session_id = ?"
                     (list session-id)))
                   "session already exists"
                   session-id)
           (sqlite-execute!
            database
            "INSERT INTO nom_sessions
                 (session_id, schema_version, head_sequence)
               VALUES (?, ?, 0)"
            (list session-id current-schema-version))))
        (make-store
         database
         path
         session-id
         (make-empty-state session-id)
         #f
         (make-mutex)))))

  (define (open-store path session-id)
    (require-id 'open-store session-id)
    (let ([database (open-database path)])
      (guard
          [condition
           (else
            (guard [close-condition (else (void))]
              (sqlite-close! database))
            (raise condition))]
        (let ([session-row
               (sqlite-query-one
                database
                "SELECT schema_version, head_sequence
                     FROM nom_sessions
                    WHERE session_id = ?"
                (list session-id))])
          (ensure 'open-store
                  session-row
                  "session does not exist"
                  session-id)
          (ensure 'open-store
                  (= (car session-row) current-schema-version)
                  "session schema version mismatch"
                  session-row)
          (let* ([batches (load-batches database session-id)]
                 [state (replay-batches session-id batches)])
            (ensure 'open-store
                    (= (state-head-sequence state) (cadr session-row))
                    "session head does not match replay"
                    (state-head-sequence state)
                    (cadr session-row))
            (let ([store
                   (make-store
                    database path session-id state #f (make-mutex))])
              (store-verify! store)
              store))))))

  ;; Bootstrap is intentionally retry-safe. Configuration is validated by the
  ;; caller before this function, and an earlier process that died after
  ;; inserting the empty session row can be resumed instead of permanently
  ;; poisoning the session identifier.
  (define (open-or-create-store path session-id)
    (require-id 'open-or-create-store session-id)
    (let ([database (open-database path)])
      (guard
          [condition
           (else
            (guard [close-condition (else (void))]
              (sqlite-close! database))
            (raise condition))]
        (sqlite-with-transaction
         database
         (lambda ()
           (sqlite-execute!
            database
            "INSERT OR IGNORE INTO nom_sessions
                 (session_id, schema_version, head_sequence)
               VALUES (?, ?, 0)"
            (list session-id current-schema-version))))
        (let ([session-row
               (sqlite-query-one
                database
                "SELECT schema_version, head_sequence
                     FROM nom_sessions
                    WHERE session_id = ?"
                (list session-id))])
          (ensure 'open-or-create-store
                  (and session-row
                       (= (car session-row) current-schema-version))
                  "session schema version mismatch"
                  session-row)
          (let* ([batches (load-batches database session-id)]
                 [state (replay-batches session-id batches)])
            (ensure 'open-or-create-store
                    (= (state-head-sequence state) (cadr session-row))
                    "session head does not match replay"
                    (state-head-sequence state)
                    (cadr session-row))
            (let ([store
                   (make-store
                    database path session-id state #f (make-mutex))])
              (store-verify! store)
              store))))))

  ;; Closing takes the same lock the artifact and verify paths take. Without
  ;; it, closing while another thread is mid-query hands that thread a closed
  ;; connection, which is a use-after-free in the SQLite bindings rather than a
  ;; clean error.
  (define (close-store! store)
    (check-store 'close-store! store)
    (with-store-lock
     store
     (lambda ()
       (sqlite-close! (store-database store))
       (store-closed?-set! store #t))))

  (define (publish-artifact/unlocked! store mime bytes maybe-limit)
    (ensure 'publish-artifact!
            (and (string? mime)
                 (positive? (string-length mime))
                 (<= (string-length mime) 200))
            "invalid artifact MIME type"
            mime)
    (ensure 'publish-artifact!
            (bytevector? bytes)
            "artifact must be a bytevector"
            bytes)
    (let ([limit
           (if (null? maybe-limit)
               (* 16 1024 1024)
               (car maybe-limit))])
      (ensure 'publish-artifact!
              (and (or (null? maybe-limit)
                       (null? (cdr maybe-limit)))
                   (integer? limit)
                   (>= limit 0))
              "invalid artifact size limit"
              maybe-limit)
      (let* ([length (bytevector-length bytes)]
             [digest (sha256-hex bytes)]
             [database (store-database store)])
        (ensure 'publish-artifact!
                (<= length limit)
                "artifact exceeds publication bound"
                length
                limit)
        (sqlite-with-transaction
         database
         (lambda ()
           (sqlite-execute!
            database
            "INSERT OR IGNORE INTO nom_artifacts
                 (digest, length, mime, bytes)
               VALUES (?, ?, ?, ?)"
            (list digest length mime bytes))
           (let ([row
                  (sqlite-query-one
                   database
                   "SELECT length, mime, bytes
                         FROM nom_artifacts
                        WHERE digest = ?"
                   (list digest))])
             (ensure 'publish-artifact!
                     (and row
                          (= (car row) length)
                          (bytes-equal? (caddr row) bytes))
                     "content-address collision or artifact corruption"
                     digest)
             ;; MIME is descriptive and is fixed by the first publication.
             ;; The durable reference carries the stored value.
             (make-artifact-ref digest length (cadr row))))))))

  (define (publish-artifact! store mime bytes . maybe-limit)
    (check-store 'publish-artifact! store)
    (with-store-lock
     store
     (lambda ()
       (publish-artifact/unlocked!
        store mime bytes maybe-limit))))

  (define (artifact-exists/unlocked? store reference)
    (ensure 'artifact-exists?
            (artifact-ref? reference)
            "invalid artifact reference"
            reference)
    (let ([row
           (sqlite-query-one
            (store-database store)
            "SELECT length, mime
                 FROM nom_artifacts
                WHERE digest = ?"
            (list (artifact-ref-digest reference)))])
      (and row
           (= (car row) (artifact-ref-length reference))
           (string=? (cadr row) (artifact-ref-mime reference)))))

  (define (artifact-exists? store reference)
    (check-store 'artifact-exists? store)
    (with-store-lock
     store
     (lambda ()
       (artifact-exists/unlocked? store reference))))

  (define (read-artifact/unlocked store reference)
    (ensure 'read-artifact
            (artifact-ref? reference)
            "invalid artifact reference"
            reference)
    (let ([row
           (sqlite-query-one
            (store-database store)
            "SELECT length, mime, bytes
                 FROM nom_artifacts
                WHERE digest = ?"
            (list (artifact-ref-digest reference)))])
      (ensure 'read-artifact row "artifact is unavailable" reference)
      (ensure 'read-artifact
              (and (= (car row) (artifact-ref-length reference))
                   (string=? (cadr row) (artifact-ref-mime reference))
                   (= (bytevector-length (caddr row))
                      (artifact-ref-length reference))
                   (string=? (sha256-hex (caddr row))
                             (artifact-ref-digest reference)))
              "artifact integrity check failed"
              reference)
      (caddr row)))

  (define (read-artifact store reference)
    (check-store 'read-artifact store)
    (with-store-lock
     store
     (lambda ()
       (read-artifact/unlocked store reference))))

  (define (collect-artifact-refs value)
    (let visit ([value value] [result '()])
      (cond
       [(artifact-ref? value) (cons value result)]
       [(pair? value)
        (let loop ([rest value] [result result])
          (if (null? rest)
              result
              (loop (cdr rest) (visit (car rest) result))))]
       [else result])))

  (define (validate-artifact-references! store batch)
    (for-each
     (lambda (reference)
       (ensure 'store-submit!
               (artifact-exists/unlocked? store reference)
               "event references an unpublished artifact"
               reference))
     (collect-artifact-refs
      (map event-payload (batch-events batch)))))

  (define (binding-row->datum row)
    (and row
         `(input-binding
           ,(list-ref row 0)
           ,(read-canonical (list-ref row 1))
           ,(list-ref row 2)
           ,(read-canonical (list-ref row 3))
           ,(list-ref row 4)
           ,(read-canonical (list-ref row 5))
           ,(list-ref row 6)
           ,(list-ref row 7)
           ,(list-ref row 8))))

  ;; Reads take the store lock like everything else. They did not, and no
  ;; concurrent caller exists today -- but the lock is what keeps a reader off
  ;; the connection while `store-submit!` is inside a transaction on it, and
  ;; "there is no second caller yet" is a property of the callers rather than of
  ;; this file. `client-input-status` made this one reachable from the service
  ;; loop, which is exactly the kind of caller that arrives later.
  (define (store-input-binding store input-id)
    (check-store 'store-input-binding store)
    (require-id 'store-input-binding input-id)
    (with-store-lock
     store
     (lambda ()
       (binding-row->datum
        (sqlite-query-one
         (store-database store)
         "SELECT input_id, identity, input_schema, payload, input_digest, result,
                first_sequence, last_sequence, batch_id
           FROM nom_inputs
          WHERE session_id = ? AND input_id = ?"
         (list (store-session-id store) input-id))))))

  (define (binding-matches? binding identity schema payload digest)
    (and (equal? (list-ref binding 2) identity)
         (= (list-ref binding 3) schema)
         (equal? (list-ref binding 4) payload)
         (string=? (list-ref binding 5) digest)))

  (define (binding-result binding)
    (list-ref binding 6))

  (define (insert-event! database session-id event)
    (sqlite-execute!
     database
     "INSERT INTO nom_events
         (session_id, sequence, event_id, batch_id, batch_index,
          batch_count, digest, datum)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
     (list session-id
           (event-sequence event)
           (event-id event)
           (event-batch-id event)
           (event-batch-index event)
           (event-batch-count event)
           (event-digest event)
           (canonical-string (event->datum event)))))

  (define (index-outbox-event! database session-id event)
    (let ([payload (event-payload event)])
      (case (and (pair? payload) (car payload))
        [(obligation-created)
         (sqlite-execute!
          database
          "INSERT INTO nom_outbox
              (session_id, obligation_id, cause_event_id, kind, payload,
               state, created_sequence, consumed_sequence)
            VALUES (?, ?, ?, ?, ?, 'ready', ?, NULL)"
          (list session-id
                (cadr payload)
                (caddr payload)
                (symbol->string (list-ref payload 4))
                (canonical-string (list-ref payload 5))
                (event-sequence event)))]
        [(obligation-consumed)
         (sqlite-execute!
          database
          "UPDATE nom_outbox
               SET state = 'consumed', consumed_sequence = ?
             WHERE session_id = ? AND obligation_id = ? AND state = 'ready'"
          (list (event-sequence event) session-id (cadr payload)))
         (ensure 'store-submit!
                 (= (sqlite-changes database) 1)
                 "outbox consumption index mismatch"
                 (cadr payload))]
        [else (void)])))

  (define (commit-rejection! store input-id identity schema payload digest
                             result)
    (let* ([database (store-database store)]
           [head (state-head-sequence (store-state store))])
      (sqlite-with-transaction
       database
       (lambda ()
         (sqlite-execute!
          database
          "INSERT INTO nom_inputs
               (session_id, input_id, identity, input_schema, payload,
                input_digest,
                result, first_sequence, last_sequence, batch_id)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)"
          (list (store-session-id store)
                input-id
                (canonical-string identity)
                schema
                (canonical-string payload)
                digest
                (canonical-string result)
                head
                head))))
      (make-submission 'rejected result (store-state store) #f)))

  (define (commit-transition! store input-id identity schema payload digest
                              transition)
    (let* ([database (store-database store)]
           [old-state (store-state store)]
           [batch (materialize-transition old-state input-id transition)]
           [new-state (apply-batch old-state batch)]
           [events (batch-events batch)]
           [first (event-sequence (car events))]
           [last (event-sequence (car (reverse events)))]
           [result (batch-result batch)])
      (validate-artifact-references! store batch)
      (sqlite-with-transaction
       database
       (lambda ()
         (let ([head-row
                (sqlite-query-one
                 database
                 "SELECT head_sequence
                       FROM nom_sessions
                      WHERE session_id = ?"
                 (list (store-session-id store)))])
           (ensure 'store-submit!
                   (and head-row
                        (= (car head-row)
                           (state-head-sequence old-state)))
                   "optimistic session head mismatch"
                   head-row
                   (state-head-sequence old-state)))
         (sqlite-execute!
          database
          "INSERT INTO nom_inputs
               (session_id, input_id, identity, input_schema, payload,
                input_digest,
                result, first_sequence, last_sequence, batch_id)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
          (list (store-session-id store)
                input-id
                (canonical-string identity)
                schema
                (canonical-string payload)
                digest
                (canonical-string result)
                first
                last
                (batch-id batch)))
         (sqlite-execute!
          database
          "INSERT INTO nom_batches
               (session_id, batch_id, input_id, first_sequence,
                event_count, result)
             VALUES (?, ?, ?, ?, ?, ?)"
          (list (store-session-id store)
                (batch-id batch)
                input-id
                first
                (length events)
                (canonical-string result)))
         (for-each
          (lambda (event)
            (insert-event! database (store-session-id store) event)
            (index-outbox-event!
             database
             (store-session-id store)
             event))
          events)
         (sqlite-execute!
          database
          "UPDATE nom_sessions
                SET head_sequence = ?
              WHERE session_id = ? AND head_sequence = ?"
          (list last
                (store-session-id store)
                (state-head-sequence old-state)))
         (ensure 'store-submit!
                 (= (sqlite-changes database) 1)
                 "session head compare-and-swap failed")))
      (store-state-set! store new-state)
      (make-submission 'accepted result new-state batch)))

  (define (store-submit/fault/unlocked! store input-id identity schema payload
                                        reducer fault)
    (check-store 'store-submit! store)
    (require-id 'store-submit! input-id)
    (ensure 'store-submit!
            (canonical-datum? identity)
            "identity is not canonical"
            identity)
    (ensure 'store-submit!
            (and (integer? schema) (positive? schema))
            "invalid input schema"
            schema)
    (ensure 'store-submit!
            (canonical-datum? payload)
            "input payload is not canonical"
            payload)
    (ensure 'store-submit! (procedure? reducer) "expected reducer procedure")
    (ensure 'store-submit!
            (memq fault '(none before-commit after-commit))
            "unknown fault mode"
            fault)
    (let* ([digest
            (domain-hash
             'nom.input.v1
             (store-session-id store)
             identity
             schema
             payload)]
           [binding (store-input-binding store input-id)])
      (cond
       [binding
        (if (binding-matches? binding identity schema payload digest)
            (make-submission
             'duplicate
             (binding-result binding)
             (store-state store)
             #f)
            (make-submission
             'idempotency-conflict
             `(rejected idempotency-conflict ,input-id)
             (store-state store)
             #f))]
       [(eq? fault 'before-commit)
        (make-submission
         'crashed-before-commit
         '(crashed before-commit)
         (store-state store)
         #f)]
       [else
        (let ([decision (reducer (store-state store) payload)])
          (ensure 'store-submit!
                  (or (transition? decision)
                      (canonical-datum? decision))
                  "reducer returned neither transition nor canonical rejection"
                  decision)
          (let ([submission
                 (if (transition? decision)
                     (commit-transition!
                      store input-id identity schema payload digest decision)
                     (commit-rejection!
                      store input-id identity schema payload digest
                      decision))])
            (if (eq? fault 'after-commit)
                (make-submission
                 'crashed-after-commit
                 '(crashed after-commit)
                 (submission-state submission)
                 (submission-batch submission))
                submission)))])))

  (define (store-submit/fault! store input-id identity schema payload reducer
                               fault)
    (check-store 'store-submit! store)
    (with-store-lock
     store
     (lambda ()
       (store-submit/fault/unlocked!
        store input-id identity schema payload reducer fault))))

  (define (store-submit! store input-id identity schema payload reducer)
    (store-submit/fault!
     store input-id identity schema payload reducer 'none))

  (define (store-batches store)
    (check-store 'store-batches store)
    (with-store-lock
     store
     (lambda ()
       (load-batches (store-database store) (store-session-id store)))))

  (define (expected-outbox-rows store)
    (map
     (lambda (obligation)
       (list
        (obligation-id obligation)
        (obligation-cause obligation)
        (symbol->string (obligation-kind obligation))
        (canonical-string (obligation-payload obligation))
        (symbol->string (obligation-state obligation))
        (obligation-created-sequence obligation)
        (obligation-consumed-sequence obligation)))
     (list-sort
      (lambda (left right)
        (string<? (obligation-id left) (obligation-id right)))
      (append
       (ready-obligations (store-state store))
       (filter
        (lambda (obligation)
          (eq? (obligation-state obligation) 'consumed))
        (filter-map
         (lambda (event)
           (let ([payload (event-payload event)])
             (and (pair? payload)
                  (eq? (car payload) 'obligation-created)
                  (state-obligation
                   (store-state store)
                   (cadr payload)))))
         (state-events (store-state store))))))))

  (define (actual-outbox-rows store)
    (sqlite-query
     (store-database store)
     "SELECT obligation_id, cause_event_id, kind, payload, state,
              created_sequence, consumed_sequence
         FROM nom_outbox
        WHERE session_id = ?
        ORDER BY obligation_id"
     (list (store-session-id store))))

  (define (verify-input-bindings! store batches)
    (let* ([session-id (store-session-id store)]
           [head (state-head-sequence (store-state store))]
           [rows
            (sqlite-query
             (store-database store)
             "SELECT input_id, identity, input_schema, payload,
                       input_digest, result, first_sequence, last_sequence,
                       batch_id
                  FROM nom_inputs
                 WHERE session_id = ?
                 ORDER BY input_id"
             (list session-id))]
           [seen-batches '()])
      (for-each
       (lambda (row)
         (let* ([input-id (list-ref row 0)]
                [identity (read-canonical (list-ref row 1))]
                [schema (list-ref row 2)]
                [payload (read-canonical (list-ref row 3))]
                [digest (list-ref row 4)]
                [result (read-canonical (list-ref row 5))]
                [first (list-ref row 6)]
                [last (list-ref row 7)]
                [batch-id-value (list-ref row 8)]
                [expected-digest
                 (domain-hash
                  'nom.input.v1
                  session-id
                  identity
                  schema
                  payload)])
           (ensure 'store-verify!
                   (and
                    (valid-id? input-id)
                    (canonical-datum? identity)
                    (integer? schema)
                    (positive? schema)
                    (canonical-datum? payload)
                    (string=? digest expected-digest)
                    (canonical-datum? result)
                    (integer? first)
                    (integer? last)
                    (<= 0 first last head))
                   "input binding is corrupt"
                   input-id)
           (if batch-id-value
               (let ([batch
                      (find
                       (lambda (candidate)
                         (string=?
                          (batch-id candidate) batch-id-value))
                       batches)])
                 (ensure 'store-verify!
                         (and
                          (not (member batch-id-value seen-batches))
                          batch
                          (equal? result (batch-result batch))
                          (= first
                             (event-sequence
                              (car (batch-events batch))))
                          (= last
                             (event-sequence
                              (car
                               (reverse
                                (batch-events batch)))))
                          (exists
                           (lambda (event)
                             (member
                              `(input ,input-id)
                              (event-causes event)))
                           (batch-events batch)))
                         "input-to-batch binding is inconsistent"
                         input-id
                         batch-id-value)
                 (set! seen-batches
                       (cons batch-id-value seen-batches)))
               (ensure 'store-verify!
                       (= first last)
                       "rejected input has an invalid sequence frontier"
                       input-id
                       first
                       last))))
       rows)
      (ensure 'store-verify!
              (= (length seen-batches) (length batches))
              "a batch has no unique input binding"
              seen-batches
              (map batch-id batches))
      #t))

  ;; What this checks, and what it cannot.
  ;;
  ;; It is a real re-derivation: every batch is replayed from its stored events,
  ;; the resulting canonical state is compared against the in-memory one, the
  ;; outbox projection is compared against the event projection, every input
  ;; digest is recomputed, and every referenced artifact is re-hashed. That
  ;; catches accidental corruption comprehensively -- a flipped bit, a truncated
  ;; write, a partially applied change, any single-row mutation.
  ;;
  ;; It is *not* tamper evidence, and no amount of work inside this file would
  ;; make it so. Every digest here is unkeyed and every anchor -- the head
  ;; sequence, the batch index, the digests themselves -- lives in the same
  ;; database as the events it attests to. An adversary who can write the file
  ;; can recompute all of them, so a history rewritten consistently verifies
  ;; clean by construction. Adding a hash chain over the events does not change
  ;; this: a chain detects insertion and reordering, both of which replay
  ;; already catches, and against a consistently rewritten suffix it has nothing
  ;; to compare its final value to.
  ;;
  ;; Closing that gap needs an anchor the writer of this file does not control:
  ;; a head signed by a key held elsewhere, an external witness that records
  ;; head sequences over time, or append-only storage. Each is a real design
  ;; decision about where trust lives, not a change to this function, so this
  ;; function says what it is instead of implying more.
  (define (store-verify/unlocked! store)
    (let* ([batches (store-batches store)]
           [replayed
            (replay-batches
             (store-session-id store)
             batches)]
           [current (store-state store)])
      (ensure 'store-verify!
              (string=? (canonical-state replayed)
                        (canonical-state current))
              "in-memory projection differs from database replay")
      (ensure 'store-verify!
              (equal? (expected-outbox-rows store)
                      (actual-outbox-rows store))
              "outbox index differs from event projection"
              (expected-outbox-rows store)
              (actual-outbox-rows store))
      (verify-input-bindings! store batches)
      (for-each
       (lambda (reference)
         ;; Reading performs length, MIME, byte-length, and SHA-256 checks.
         (read-artifact/unlocked store reference))
       (collect-artifact-refs
        (map event-payload
             (apply append
                    (map batch-events batches)))))
      #t))

  (define (store-verify! store)
    (check-store 'store-verify! store)
    (with-store-lock
     store
     (lambda () (store-verify/unlocked! store))))

  (define (store-rebuild-outbox! store)
    (check-store 'store-rebuild-outbox! store)
    (with-store-lock
     store
     (lambda ()
       (sqlite-with-transaction
        (store-database store)
        (lambda ()
          (sqlite-execute!
           (store-database store)
           "DELETE FROM nom_outbox WHERE session_id = ?"
           (list (store-session-id store)))
          (for-each
           (lambda (row)
             (sqlite-execute!
              (store-database store)
              "INSERT INTO nom_outbox
                     (session_id, obligation_id, cause_event_id, kind, payload,
                      state, created_sequence, consumed_sequence)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
              (cons (store-session-id store) row)))
           (expected-outbox-rows store))))
       (store-verify/unlocked! store))))

  ;; Chez does not standardize bytevector equality under equal? across every
  ;; implementation mode, so artifact integrity compares bytes explicitly.
  (define (bytes-equal? left right)
    (and (= (bytevector-length left) (bytevector-length right))
         (let loop ([index 0])
           (or (= index (bytevector-length left))
               (and (= (bytevector-u8-ref left index)
                       (bytevector-u8-ref right index))
                    (loop (+ index 1))))))))
