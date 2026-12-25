#!r6rs
;; The command table's own tripwire. `(nom cli)' derives `cli-commands' and
;; `mutating-cli-commands' from one table, so a new mutating verb cannot be
;; silently left off the lease list the way `promote' was. What a derived
;; list cannot decide is whether a verb was CLASSIFIED correctly, so the
;; classification is pinned here: adding a command moves a cardinality, and
;; moving a command between classes rewrites the explicit list. Either is a
;; review, not an omission.
(import (chezscheme) (nom cli))

(define checks 0)

(define (check label actual expected)
  (set! checks (+ checks 1))
  (unless (equal? actual expected)
    (error 'cli-vocabulary-tests
           "check failed" label actual 'expected expected)))

(define (string-contains? haystack needle)
  (let ([limit (- (string-length haystack) (string-length needle))])
    (let loop ([index 0])
      (and
       (<= index limit)
       (or
        (string=?
         needle
         (substring haystack index (+ index (string-length needle))))
        (loop (+ index 1)))))))

(define (verb-documented? verb)
  (let ([name (symbol->string verb)])
    (or (string-contains? usage-text (string-append "nom " name))
        (string-contains? usage-text (string-append "|" name)))))

(define (duplicates values)
  (let loop ([rest values] [seen '()] [found '()])
    (cond
     [(null? rest) (reverse found)]
     [(memq (car rest) seen)
      (loop (cdr rest) seen (cons (car rest) found))]
     [else (loop (cdr rest) (cons (car rest) seen) found)])))

(check 'cli-commands-cardinality
       (length cli-commands)
       37)

(check 'mutating-cli-commands-cardinality
       (length mutating-cli-commands)
       23)

;; The explicit list is the classification, spelled out. A command that
;; starts taking the lease has to be added here on purpose.
(check 'and-the-classification-is-explicit
       mutating-cli-commands
       '(send fork promote assume retract steer revise-configuration drive
              recover grant deny respond cancel pin unpin retry-fold assess
              react unreact reconcile-effect resolve-effect reconcile-charge
              release-exposure))

;; `init' is special-cased in `cli-main': on a first run the database does
;; not exist yet and the lease could not resolve it. If it ever lands here,
;; first-run init breaks.
(check 'and-init-is-not-in-the-generic-lease-list
       (memq 'init mutating-cli-commands)
       #f)

(check 'and-no-verb-is-declared-twice
       (duplicates cli-commands)
       '())

(check 'and-every-mutating-verb-is-a-known-verb
       (filter
        (lambda (verb) (not (memq verb cli-commands)))
        mutating-cli-commands)
       '())

;; A verb that dispatches but is absent from the usage text is undiscoverable.
(check 'and-every-verb-is-documented
       (filter
        (lambda (verb) (not (verb-documented? verb)))
        cli-commands)
       '())

(printf "PASS cli-vocabulary: ~d checks\n" checks)
