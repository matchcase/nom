#! /usr/bin/env chez --program
(import (chezscheme) (nom sqlite))

(define checks 0)

(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'sqlite-tests "check failed" label actual 'expected expected)))

(define database (sqlite-open ":memory:"))

(sqlite-execute!
 database
 "CREATE TABLE values_test (
     id INTEGER PRIMARY KEY,
     text_value TEXT NOT NULL,
     blob_value BLOB NOT NULL,
     nullable TEXT
   )")

(sqlite-execute!
 database
 "INSERT INTO values_test(text_value, blob_value, nullable)
   VALUES (?, ?, ?)"
 (list "héllo ' SQLite" #vu8(0 1 127 128 255) #f))

(check 'insert-id (sqlite-last-insert-rowid database) 1)
(check 'insert-changes (sqlite-changes database) 1)
(check
 'round-trip
 (sqlite-query-one
  database
  "SELECT id, text_value, blob_value, nullable FROM values_test")
 (list 1 "héllo ' SQLite" #vu8(0 1 127 128 255) #f))

(check
 'transaction-result
 (sqlite-with-transaction
  database
  (lambda ()
    (sqlite-execute!
     database
     "INSERT INTO values_test(text_value, blob_value, nullable)
         VALUES (?, ?, ?)"
     (list "committed" #vu8() "yes"))
    'committed))
 'committed)

(guard
    [condition (else (void))]
  (sqlite-with-transaction
   database
   (lambda ()
     (sqlite-execute!
      database
      "INSERT INTO values_test(text_value, blob_value, nullable)
         VALUES (?, ?, ?)"
      (list "rolled-back" #vu8() #f))
     (error 'sqlite-tests "inject rollback"))))

(check
 'rollback
 (sqlite-query-one
  database
  "SELECT COUNT(*) FROM values_test")
 '(2))

;; A rejected parameter must not leak its statement. Because close uses
;; sqlite3_close_v2, an unfinalized statement defers destruction while close
;; reports success, so the connection would keep the EXCLUSIVE locking mode that
;; the store installs as its single-writer fence, and the session file would
;; stay unopenable for the life of the process. This needs a file-backed
;; database: the fence is on the file, and only a write transaction observes it.
(define fenced-path (car (reverse (command-line))))
(define fenced (sqlite-open fenced-path))
(sqlite-execute! fenced "PRAGMA locking_mode = EXCLUSIVE")
(sqlite-execute! fenced "CREATE TABLE fenced_test (value TEXT)")
(guard
    [condition (else (void))]
  (sqlite-execute!
   fenced
   "INSERT INTO fenced_test(value) VALUES (?)"
   (list (expt 2 70)))
  (error 'sqlite-tests "expected an out-of-range bind to be rejected"))
(sqlite-close! fenced)
(check 'fence-released-after-rejected-bind
       (let ([reopened (sqlite-open fenced-path)])
         (sqlite-execute! reopened "BEGIN IMMEDIATE")
         (sqlite-execute! reopened "COMMIT")
         (sqlite-close! reopened)
         #t)
       #t)

(check 'sqlite-version-string (string? (sqlite-version)) #t)

(printf "PASS sqlite: ~d checks (~a)\n" checks (sqlite-version))
