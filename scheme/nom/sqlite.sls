(library (nom sqlite)
  (export sqlite-version
          sqlite-open
          sqlite-close!
          sqlite-database?
          sqlite-path
          sqlite-execute!
          sqlite-query
          sqlite-query-one
          sqlite-with-transaction
          sqlite-changes
          sqlite-contention-error?
          sqlite-last-insert-rowid)
  (import (chezscheme) (nom base))

  (define (load-sqlite!)
    (let loop ([names
                '("libsqlite3.so.0"
                  "libsqlite3.so"
                  "libsqlite3.dylib"
                  "sqlite3.dll")])
      (cond
       [(null? names)
        (error 'nom/sqlite
               "could not load SQLite; tried standard shared-library names")]
       [else
        (guard
            [condition (else (loop (cdr names)))]
          (load-shared-object (car names))
          (car names))])))

  (define sqlite-library (load-sqlite!))

  (define sqlite3-libversion
    (foreign-procedure "sqlite3_libversion" () string))
  (define sqlite3-open-v2
    (foreign-procedure
     "sqlite3_open_v2"
     (string void* int string)
     int))
  (define sqlite3-close-v2
    (foreign-procedure "sqlite3_close_v2" (void*) int))
  (define sqlite3-errmsg
    (foreign-procedure "sqlite3_errmsg" (void*) string))
  (define sqlite3-extended-errcode
    (foreign-procedure "sqlite3_extended_errcode" (void*) int))
  (define sqlite3-extended-result-codes
    (foreign-procedure "sqlite3_extended_result_codes" (void* int) int))
  (define sqlite3-exec
    (foreign-procedure
     "sqlite3_exec"
     (void* string void* void* void*)
     int))
  (define sqlite3-prepare-v2
    (foreign-procedure
     "sqlite3_prepare_v2"
     (void* string int void* void*)
     int))
  (define sqlite3-bind-null
    (foreign-procedure "sqlite3_bind_null" (void* int) int))
  (define sqlite3-bind-int64
    (foreign-procedure "sqlite3_bind_int64" (void* int integer-64) int))
  (define sqlite3-bind-double
    (foreign-procedure "sqlite3_bind_double" (void* int double) int))
  (define sqlite3-bind-text
    (foreign-procedure
     "sqlite3_bind_text"
     (void* int void* int void*)
     int))
  (define sqlite3-bind-blob
    (foreign-procedure
     "sqlite3_bind_blob"
     (void* int void* int void*)
     int))
  (define sqlite3-step
    (foreign-procedure "sqlite3_step" (void*) int))
  (define sqlite3-finalize
    (foreign-procedure "sqlite3_finalize" (void*) int))
  (define sqlite3-column-count
    (foreign-procedure "sqlite3_column_count" (void*) int))
  (define sqlite3-column-type
    (foreign-procedure "sqlite3_column_type" (void* int) int))
  (define sqlite3-column-int64
    (foreign-procedure "sqlite3_column_int64" (void* int) integer-64))
  (define sqlite3-column-double
    (foreign-procedure "sqlite3_column_double" (void* int) double))
  (define sqlite3-column-text
    (foreign-procedure "sqlite3_column_text" (void* int) string))
  (define sqlite3-column-blob
    (foreign-procedure "sqlite3_column_blob" (void* int) void*))
  (define sqlite3-column-bytes
    (foreign-procedure "sqlite3_column_bytes" (void* int) int))
  (define sqlite3-changes64
    (foreign-procedure "sqlite3_changes64" (void*) integer-64))
  (define sqlite3-last-insert-rowid
    (foreign-procedure "sqlite3_last_insert_rowid" (void*) integer-64))

  (define SQLITE-OK 0)
  (define SQLITE-BUSY 5)
  (define SQLITE-LOCKED 6)
  (define SQLITE-ROW 100)
  (define SQLITE-DONE 101)
  (define SQLITE-OPEN-READWRITE #x00000002)
  (define SQLITE-OPEN-CREATE #x00000004)
  (define SQLITE-INTEGER 1)
  (define SQLITE-FLOAT 2)
  (define SQLITE-TEXT 3)
  (define SQLITE-BLOB 4)
  (define SQLITE-NULL 5)

  (define-record-type database
    (fields pointer path (mutable closed?) (mutable transaction-depth)))

  (define-record-type statement
    (fields pointer database (mutable allocations) (mutable finalized?)))

  (define (sqlite-version)
    (sqlite3-libversion))

  (define (sqlite-path database)
    (database-path database))

  (define (check-open who database)
    (ensure who
            (and (database? database)
                 (not (database-closed? database)))
            "database is closed or invalid"
            database))

  (define (raise-sqlite who database operation code)
    (error who
           "SQLite operation failed"
           operation
           code
           (sqlite3-extended-errcode (database-pointer database))
           (sqlite3-errmsg (database-pointer database))))

  ;; Contention is not an implementation detail to the caller: it is the one
  ;; SQLite failure that means "another nom process has this store", which the
  ;; caller can state in its own terms. The irritant layout is raise-sqlite's,
  ;; so the predicate that reads it belongs here rather than at the call site.
  (define (sqlite-contention-error? condition)
    (and (irritants-condition? condition)
         (let ([irritants (condition-irritants condition)])
           (and (>= (length irritants) 2)
                (memv (cadr irritants) (list SQLITE-BUSY SQLITE-LOCKED))
                #t))))

  (define (check-code who database operation code)
    (unless (= code SQLITE-OK)
      (raise-sqlite who database operation code)))

  (define (sqlite-open path)
    (ensure 'sqlite-open
            (and (string? path) (positive? (string-length path)))
            "expected a non-empty database path"
            path)
    (let ([slot (foreign-alloc (foreign-sizeof 'void*))])
      (dynamic-wind
          (lambda ()
            (foreign-set! 'void* slot 0 0))
          (lambda ()
            (let* ([code
                    (sqlite3-open-v2
                     path
                     slot
                     (bitwise-ior
                      SQLITE-OPEN-READWRITE
                      SQLITE-OPEN-CREATE)
                     #f)]
                   [pointer (foreign-ref 'void* slot 0)])
              (if (= code SQLITE-OK)
                  (let ([database (make-database pointer path #f 0)])
                    (check-code
                     'sqlite-open
                     database
                     'extended-result-codes
                     (sqlite3-extended-result-codes pointer 1))
                    database)
                  (let ([message
                         (if (= pointer 0)
                             "SQLite could not allocate a database handle"
                             (sqlite3-errmsg pointer))])
                    (unless (= pointer 0)
                      (sqlite3-close-v2 pointer))
                    (error 'sqlite-open
                           "could not open SQLite database"
                           path
                           code
                           message)))))
          (lambda () (foreign-free slot)))))

  (define (sqlite-close! database)
    (check-open 'sqlite-close! database)
    (ensure 'sqlite-close!
            (zero? (database-transaction-depth database))
            "cannot close during a transaction")
    (let ([code (sqlite3-close-v2 (database-pointer database))])
      (unless (= code SQLITE-OK)
        (raise-sqlite 'sqlite-close! database 'close code))
      (database-closed?-set! database #t)))

  (define (sqlite-database? value)
    (and (database? value) (not (database-closed? value))))

  (define (sqlite-exec-direct! who database sql)
    (check-open who database)
    (let ([code
           (sqlite3-exec
            (database-pointer database)
            sql
            0
            0
            0)])
      (unless (= code SQLITE-OK)
        (raise-sqlite who database sql code))))

  (define (prepare database sql)
    (check-open 'sqlite-prepare database)
    (ensure 'sqlite-prepare (string? sql) "expected SQL text" sql)
    (let ([slot (foreign-alloc (foreign-sizeof 'void*))])
      (dynamic-wind
          (lambda () (foreign-set! 'void* slot 0 0))
          (lambda ()
            (let ([code
                   (sqlite3-prepare-v2
                    (database-pointer database)
                    sql
                    -1
                    slot
                    0)])
              (unless (= code SQLITE-OK)
                (raise-sqlite 'sqlite-prepare database sql code))
              (make-statement
               (foreign-ref 'void* slot 0)
               database
               '()
               #f)))
          (lambda () (foreign-free slot)))))

  (define (allocate-bytes! statement bytes nul-terminate?)
    (let* ([length (bytevector-length bytes)]
           [allocation
            (foreign-alloc
             (max 1 (+ length (if nul-terminate? 1 0))))])
      (do ([index 0 (+ index 1)])
          ((= index length))
        (foreign-set!
         'unsigned-8
         allocation
         index
         (bytevector-u8-ref bytes index)))
      (when nul-terminate?
        (foreign-set! 'unsigned-8 allocation length 0))
      (statement-allocations-set!
       statement
       (cons allocation (statement-allocations statement)))
      allocation))

  (define (bind-one! statement index value)
    (let* ([pointer (statement-pointer statement)]
           [database (statement-database statement)]
           [code
            (cond
             [(eq? value #f)
              (sqlite3-bind-null pointer index)]
             [(and (integer? value) (exact? value))
              (ensure 'sqlite-bind!
                      (<= (- (expt 2 63)) value (- (expt 2 63) 1))
                      "integer is outside SQLite int64"
                      value)
              (sqlite3-bind-int64 pointer index value)]
             [(real? value)
              (sqlite3-bind-double pointer index value)]
             [(string? value)
              (let* ([bytes (string->utf8 value)]
                     [allocation
                      (allocate-bytes! statement bytes #t)])
                (sqlite3-bind-text
                 pointer
                 index
                 allocation
                 (bytevector-length bytes)
                 0))]
             [(bytevector? value)
              (let ([allocation
                     (allocate-bytes! statement value #f)])
                (sqlite3-bind-blob
                 pointer
                 index
                 allocation
                 (bytevector-length value)
                 0))]
             [else
              (error 'sqlite-bind!
                     "unsupported SQLite parameter"
                     value)])])
      (unless (= code SQLITE-OK)
        (raise-sqlite 'sqlite-bind!
                      database
                      `(parameter ,index)
                      code))))

  (define (bind-all! statement parameters)
    (ensure 'sqlite-bind!
            (list? parameters)
            "parameters must be a list"
            parameters)
    (let loop ([rest parameters] [index 1])
      (unless (null? rest)
        (bind-one! statement index (car rest))
        (loop (cdr rest) (+ index 1)))))

  (define (finalize! statement)
    (unless (statement-finalized? statement)
      (let ([code (sqlite3-finalize (statement-pointer statement))])
        (for-each foreign-free (statement-allocations statement))
        (statement-allocations-set! statement '())
        (statement-finalized?-set! statement #t)
        (unless (= code SQLITE-OK)
          (raise-sqlite 'sqlite-finalize
                        (statement-database statement)
                        'finalize
                        code)))))

  (define (copy-blob pointer length)
    (let ([result (make-bytevector length)])
      (do ([index 0 (+ index 1)])
          ((= index length) result)
        (bytevector-u8-set!
         result index
         (foreign-ref 'unsigned-8 pointer index)))))

  (define (column-value statement index)
    (let ([pointer (statement-pointer statement)])
      (case (sqlite3-column-type pointer index)
        [(1) (sqlite3-column-int64 pointer index)]
        [(2) (sqlite3-column-double pointer index)]
        [(3) (sqlite3-column-text pointer index)]
        [(4)
         (let ([length (sqlite3-column-bytes pointer index)])
           (if (zero? length)
               #vu8()
               (copy-blob
                (sqlite3-column-blob pointer index)
                length)))]
        [(5) #f]
        [else
         (error 'sqlite-column
                "unknown SQLite column type"
                (sqlite3-column-type pointer index))])))

  (define (current-row statement)
    (let ([count (sqlite3-column-count (statement-pointer statement))])
      (let loop ([index 0] [result '()])
        (if (= index count)
            (reverse result)
            (loop
             (+ index 1)
             (cons (column-value statement index) result))))))

  (define (sqlite-execute! database sql . maybe-parameters)
    (let ([parameters
           (if (null? maybe-parameters)
               '()
               (car maybe-parameters))])
      (ensure 'sqlite-execute!
              (or (null? maybe-parameters)
                  (null? (cdr maybe-parameters)))
              "expected at most one parameter list")
      (if (null? parameters)
          (sqlite-exec-direct! 'sqlite-execute! database sql)
          (let ([statement (prepare database sql)])
            ;; Binding belongs in the body, not the before thunk. A raise from
            ;; the before thunk never enters the dynamic extent, so the after
            ;; thunk does not run and the statement is never finalized. Because
            ;; close uses sqlite3_close_v2, an unfinalized statement defers
            ;; destruction indefinitely while close reports success, so the
            ;; connection keeps its EXCLUSIVE locking mode and the session file
            ;; stays unopenable for the life of the process.
            (dynamic-wind
                (lambda () (void))
                (lambda ()
                  (bind-all! statement parameters)
                  (let ([code (sqlite3-step (statement-pointer statement))])
                    (unless (= code SQLITE-DONE)
                      (if (= code SQLITE-ROW)
                          (error 'sqlite-execute!
                                 "statement unexpectedly returned rows"
                                 sql)
                          (raise-sqlite
                           'sqlite-execute!
                           database
                           sql
                           code)))))
                (lambda () (finalize! statement)))))))

  (define (sqlite-query database sql . maybe-parameters)
    (let ([parameters
           (if (null? maybe-parameters)
               '()
               (car maybe-parameters))])
      (ensure 'sqlite-query
              (or (null? maybe-parameters)
                  (null? (cdr maybe-parameters)))
              "expected at most one parameter list")
      (let ([statement (prepare database sql)])
        ;; See sqlite-execute!: a raise from the before thunk would leak the
        ;; statement and permanently retain the single-writer fence.
        (dynamic-wind
            (lambda () (void))
            (lambda ()
              (bind-all! statement parameters)
              (let loop ([rows '()])
                (let ([code (sqlite3-step (statement-pointer statement))])
                  (cond
                   [(= code SQLITE-ROW)
                    (loop (cons (current-row statement) rows))]
                   [(= code SQLITE-DONE) (reverse rows)]
                   [else
                    (raise-sqlite
                     'sqlite-query
                     database
                     sql
                     code)]))))
            (lambda () (finalize! statement))))))

  (define (sqlite-query-one database sql . maybe-parameters)
    (let ([rows
           (if (null? maybe-parameters)
               (sqlite-query database sql)
               (sqlite-query database sql (car maybe-parameters)))])
      (cond
       [(null? rows) #f]
       [(null? (cdr rows)) (car rows)]
       [else
        (error 'sqlite-query-one
               "query returned more than one row"
               sql)])))

  (define (sqlite-with-transaction database thunk)
    (check-open 'sqlite-with-transaction database)
    (ensure 'sqlite-with-transaction
            (procedure? thunk)
            "expected a thunk")
    (ensure 'sqlite-with-transaction
            (zero? (database-transaction-depth database))
            "nested transactions are not supported")
    (sqlite-exec-direct! 'sqlite-with-transaction
                         database
                         "BEGIN IMMEDIATE")
    (database-transaction-depth-set! database 1)
    (guard
        [condition
         (else
          (guard [rollback-condition (else (void))]
            (sqlite-exec-direct!
             'sqlite-with-transaction
             database
             "ROLLBACK"))
          (database-transaction-depth-set! database 0)
          (raise condition))]
      (let ([result (thunk)])
        (sqlite-exec-direct! 'sqlite-with-transaction database "COMMIT")
        (database-transaction-depth-set! database 0)
        result)))

  (define (sqlite-changes database)
    (check-open 'sqlite-changes database)
    (sqlite3-changes64 (database-pointer database)))

  (define (sqlite-last-insert-rowid database)
    (check-open 'sqlite-last-insert-rowid database)
    (sqlite3-last-insert-rowid (database-pointer database))))
