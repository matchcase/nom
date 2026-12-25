#!r6rs
;; scripts/lint-scheme.ss -- the CI-side paren and accessor ratchet.
;;
;; SUMMARY4's tooling item. Chez's reader enforces same-kind brackets and no
;; editor checker does (Emacs `check-parens' accepts `(a]'), so CI gets its
;; own. Three checks per file:
;;
;;   1. exact-kind bracket balance, aware of strings, `;' comments, `#|...|#'
;;      block comments, `#;' datum comments, `#\\x' character literals, and a
;;      leading `#!' line. Reports the unmatched opener's line.
;;   2. the Chez reader accepts every form -- the authority, not the scanner.
;;      A `.sls' file must read as exactly one `(library ...)' form. The
;;      incident that motivated this: an extra closer ended a library form
;;      mid-file, the reader parsed the stray definitions happily, and
;;      expansion failed with "unbound identifier" for a definition visibly
;;      present 300 lines earlier.
;;   3. the accessor ratchet: multi-level `cadr'/`caddr'/`cddr'-family uses
;;      are pinned per file in scripts/accessor-baseline.sexp and may only
;;      shrink. Plain `car'/`cdr' in named-let walks stays idiomatic.
;;
;; The ratchet counts READ FORMS, so quoted data counts too: it pins text,
;; not semantics. That is the honest bound for a check a machine can make.
;;
;; Usage, from the repository root:
;;   chez --program scripts/lint-scheme.ss             # check everything
;;   chez --program scripts/lint-scheme.ss FILE ...    # check named files
;;   chez --program scripts/lint-scheme.ss --update-baseline
;;
;; Exit is 0 only when every check passes. `--update-baseline' is the one
;; mode that writes; it refuses to write over a file that fails checks 1-2.

(import (chezscheme))

;; --- small helpers --------------------------------------------------------

(define (has-suffix? text suffix)
  (let ([t (string-length text)] [s (string-length suffix)])
    (and (>= t s) (string=? suffix (substring text (- t s) t)))))

(define (eprintf fmt . args)
  (apply fprintf (current-error-port) fmt args)
  (newline (current-error-port)))

(define (note fmt . args)
  (apply printf fmt args)
  (newline))

(define (file-text path)
  (call-with-input-file path
    (lambda (port)
      (get-string-all port))))

(define (line-of-offset text offset)
  (let loop ([i 0] [line 1])
    (cond
     [(>= i (string-length text)) line]
     [(>= i offset) line]
     [else
      (loop (+ i 1)
            (if (char=? (string-ref text i) #\newline)
                (+ line 1)
                line))])))

(define (line-text text line)
  (let loop ([i 0] [current 1] [start 0])
    (cond
     [(>= i (string-length text)) (substring text start i)]
     [(>= current line)
      (let end ([j i])
        (if (or (>= j (string-length text))
                (char=? (string-ref text j) #\newline))
            (substring text start j)
            (end (+ j 1))))]
     [else
      (loop (+ i 1)
            (if (char=? (string-ref text i) #\newline)
                (+ current 1)
                current)
            (if (char=? (string-ref text i) #\newline)
                (+ i 1)
                start))])))

;; --- 1. the exact-kind bracket scan ---------------------------------------

(define (skip-line text i)
  (let loop ([i i])
    (if (or (>= i (string-length text))
            (char=? (string-ref text i) #\newline))
        i
        (loop (+ i 1)))))

;; Returns two values: the index after the closing quote, and the newlines
;; crossed inside the string. A backslash-newline is a line continuation
;; (R6RS 4.2.7); it still ends the line for numbering, or every reported
;; line after it is off by one.
(define (skip-string text i)
  (let loop ([i i] [lines 0])
    (cond
     [(>= i (string-length text)) (values i lines)]
     [(char=? (string-ref text i) #\\)
      (if (and (< (+ i 1) (string-length text))
               (char=? (string-ref text (+ i 1)) #\newline))
          (loop (+ i 2) (+ lines 1))
          (loop (+ i 2) lines))]
     [(char=? (string-ref text i) #\") (values (+ i 1) lines)]
     [(char=? (string-ref text i) #\newline) (loop (+ i 1) (+ lines 1))]
     [else (loop (+ i 1) lines)])))

;; A `|...|' identifier is not structure: brackets, `;' and `#|' inside it are
;; symbol characters. Chez refuses `\|' inside bars, so the next bar ends it.
(define (skip-bar-symbol text i)
  (let loop ([i i] [lines 0])
    (cond
     [(>= i (string-length text)) (values i lines)]
     [(char=? (string-ref text i) #\|) (values (+ i 1) lines)]
     [(char=? (string-ref text i) #\newline) (loop (+ i 1) (+ lines 1))]
     [else (loop (+ i 1) lines)])))

;; i is just past the opening `#|'; returns the index after the matching
;; `|#' and the line count.
(define (skip-block-comment text i line)
  (let loop ([i i] [depth 1] [line line])
    (cond
     [(>= i (string-length text)) (values i line)]
     [(and (< (+ i 1) (string-length text))
           (char=? (string-ref text i) #\#)
           (char=? (string-ref text (+ i 1)) #\|))
      (loop (+ i 2) (+ depth 1) line)]
     [(and (< (+ i 1) (string-length text))
           (char=? (string-ref text i) #\|)
           (char=? (string-ref text (+ i 1)) #\#))
      (if (= depth 1)
          (values (+ i 2) line)
          (loop (+ i 2) (- depth 1) line))]
     [(char=? (string-ref text i) #\newline) (loop (+ i 1) depth (+ line 1))]
     [else (loop (+ i 1) depth line)])))

;; i points just past `#\'. A named or hex character literal runs to a
;; non-alphanumeric; a single character literal is one more character, and a
;; bracket there -- `#\)' -- must not be seen as structure.
(define (skip-char-literal text i)
  (if (>= i (string-length text))
      i
      (let ([c (string-ref text i)])
        (if (or (char-alphabetic? c) (char-numeric? c))
            (let loop ([j i])
              (if (and (< j (string-length text))
                       (let ([c (string-ref text j)])
                         (or (char-alphabetic? c) (char-numeric? c))))
                  (loop (+ j 1))
                  j))
            (+ i 1)))))

(define (scan-brackets path text)
  (let ([n (string-length text)])
    (let loop ([i 0] [line 1] [stack '()] [findings '()])
      (if (>= i n)
          (reverse
           (if (null? stack)
               findings
               (let ([open (car (last-pair stack))])
                 (cons
                  (format "~a:~a: unmatched ~a opened at line ~a~a"
                          path line (car open) (cdr open)
                          (if (null? (cdr stack))
                              ""
                              (format " (~a unmatched openers)"
                                      (length stack))))
                  findings))))
          (let ([c (string-ref text i)])
            (cond
             [(char=? c #\newline) (loop (+ i 1) (+ line 1) stack findings)]
             [(char=? c #\;) (loop (skip-line text (+ i 1)) line stack findings)]
             [(char=? c #\")
              (let-values ([(j lines) (skip-string text (+ i 1))])
                (loop j (+ line lines) stack findings))]
             [(char=? c #\|)
              (let-values ([(j lines) (skip-bar-symbol text (+ i 1))])
                (loop j (+ line lines) stack findings))]
             [(char=? c #\#)
              (if (>= (+ i 1) n)
                  (loop (+ i 1) line stack findings)
                  (let ([next (string-ref text (+ i 1))])
                    (cond
                     [(char=? next #\\)
                      (loop (skip-char-literal text (+ i 2))
                            line stack findings)]
                     [(char=? next #\|)
                      (let-values ([(j l)
                                    (skip-block-comment
                                     text (+ i 2) line)])
                        (loop j l stack findings))]
                     [(char=? next #\;)
                      ;; a datum comment: the datum itself is scanned
                      ;; normally, because it must still read
                      (loop (+ i 2) line stack findings)]
                     [(and (= i 0)
                           (char=? next #\!)
                           (< (+ i 2) n)
                           (let ([after (string-ref text (+ i 2))])
                             (or (char=? after #\/)
                                 (char=? after #\space))))
                      ;; Only a real shebang line is a comment. `#!r6rs' is
                      ;; the reader's directive, and code may follow it on
                      ;; the same line (see `shebang-end').
                      (loop (skip-line text i) line stack findings)]
                     [else (loop (+ i 1) line stack findings)])))]
             [(or (char=? c #\() (char=? c #\[))
              (loop (+ i 1) line (cons (cons c line) stack) findings)]
             [(or (char=? c #\)) (char=? c #\]))
              (cond
               [(null? stack)
                (reverse
                 (cons
                  (format "~a:~a: unmatched ~a" path line c)
                  findings))]
               [else
                (let ([open (car stack)])
                  (if (char=? (car open)
                              (if (char=? c #\)) #\( #\[))
                      (loop (+ i 1) line (cdr stack) findings)
                      (reverse
                       (cons
                        (format "~a:~a: ~a closes ~a opened at line ~a"
                                path line c (car open) (cdr open))
                        findings))))])]
             [else (loop (+ i 1) line stack findings)]))))))

;; --- 2. the Chez reader as authority --------------------------------------

;; Only `#! /usr/bin/env ...' and `#!/...' are comment lines. `#!r6rs' is a
;; reader directive, the reader handles it, and code may follow it on the same
;; line -- dropping that line loses forms, brackets, and accessor uses.
(define (shebang-end text)
  (if (and (>= (string-length text) 3)
           (char=? (string-ref text 0) #\#)
           (char=? (string-ref text 1) #\!)
           (let ([c (string-ref text 2)])
             (or (char=? c #\/) (char=? c #\space))))
      (let loop ([i 0])
        (cond
         [(>= i (string-length text)) i]
         [(char=? (string-ref text i) #\newline) (+ i 1)]
         [else (loop (+ i 1))]))
      0))

;; Returns `(forms . LIST)' or `(error . OFFSET)'. The failure object is
;; private: `read-error' is a symbol a file may legally contain, and matching
;; it by name reported valid forms as refused.
(define read-failed (list 'read-failed))

(define (read-forms text)
  (let* ([start (shebang-end text)]
         [port
          (open-input-string
           (substring text start (string-length text)))])
    (let loop ([forms '()])
      (let ([where (file-position port)])
        (let ([form (guard (c (else read-failed)) (read port))])
          (cond
           [(eq? form read-failed) (cons 'error (+ start where))]
           [(eof-object? form) (cons 'forms (reverse forms))]
           [else (loop (cons form forms))]))))))

;; --- 3. the accessor ratchet ----------------------------------------------

(define (accessor-name? name)
  (let ([n (string-length name)])
    (and (>= n 4)
         (char=? (string-ref name 0) #\c)
         (char=? (string-ref name (- n 1)) #\r)
         (let loop ([i 1])
           (or (= i (- n 1))
               (let ([c (string-ref name i)])
                 (and (or (char=? c #\a) (char=? c #\d))
                      (loop (+ i 1)))))))))

(define (count-accessors forms)
  (let ([seen (make-eq-hashtable)])
    (let walk ([datum forms] [count 0])
      (cond
       [(pair? datum)
        (if (hashtable-ref seen datum #f)
            count
            (begin
              (hashtable-set! seen datum #t)
              (let ([head (car datum)])
                (walk head
                      (walk (cdr datum)
                            (if (and (symbol? head)
                                     (accessor-name?
                                      (symbol->string head)))
                                (+ count 1)
                                count))))))]
       ;; Vectors carry the same cycle guard: `#0=#(#0#)' is a datum the
       ;; reader will hand back, and a walk without this hangs on it.
       [(vector? datum)
        (if (hashtable-ref seen datum #f)
            count
            (begin
              (hashtable-set! seen datum #t)
              (let loop ([i 0] [count count])
                (if (>= i (vector-length datum))
                    count
                    (loop (+ i 1)
                          (walk (vector-ref datum i) count))))))]
       [else count]))))

;; --- the baseline ---------------------------------------------------------

(define baseline-path "scripts/accessor-baseline.sexp")

(define (entry-path entry) (car entry))
(define (entry-count entry) (car (cdr entry)))

(define (read-baseline)
  (if (file-exists? baseline-path)
      (call-with-input-file baseline-path
        (lambda (port)
          (let ([datum (read port)])
            (if (and (list? datum)
                     (for-all
                      (lambda (entry)
                        (and (list? entry)
                             (= (length entry) 2)
                             (string? (entry-path entry))
                             (integer? (entry-count entry))))
                      datum))
                datum
                '()))))
      '()))

;; One entry per line, because the baseline is read by humans in diffs.
(define (write-baseline entries)
  (when (file-exists? baseline-path) (delete-file baseline-path))
  (let ([port (open-output-file baseline-path)])
    (write-char #\( port)
    (newline port)
    (for-each
     (lambda (entry)
       (write-char #\space port)
       (write-char #\space port)
       (write entry port)
       (newline port))
     entries)
    (write-char #\) port)
    (newline port)
    (close-port port)))

;; --- the file set ---------------------------------------------------------

(define (scheme-files dir)
  (let walk ([dir dir])
    (let loop ([names (directory-list dir)] [files '()])
      (cond
       [(null? names) files]
       [else
        (let* ([name (car names)]
               [path (string-append dir "/" name)])
          (cond
           [(file-directory? path)
            (loop (cdr names) (append (walk path) files))]
           [(or (has-suffix? name ".sls")
                (has-suffix? name ".ss"))
            (loop (cdr names) (cons path files))]
           [else (loop (cdr names) files)]))]))))

(define (all-files)
  (list-sort
   string<?
   (cons
    "research/poc-winder-reentry.ss"
    (cons "scripts/lint-scheme.ss" (scheme-files "scheme")))))

;; `FILE' arguments are looked up in the baseline by repository-relative path,
;; so `./scheme/x.ss' and an absolute path under the working directory must
;; land on the same key rather than reporting an unpinned file.
(define (normalize-lint-path path)
  (let ([prefix
         (let ([cwd (current-directory)])
           (if (has-suffix? cwd "/") cwd (string-append cwd "/")))])
    (cond
     [(and (>= (string-length path) 2)
           (string=? "./" (substring path 0 2)))
      (normalize-lint-path
       (substring path 2 (string-length path)))]
     [(and (>= (string-length path) (string-length prefix))
           (string=? prefix
                     (substring path 0 (string-length prefix))))
      (substring path (string-length prefix) (string-length path))]
     [else path])))

;; --- main -----------------------------------------------------------------

(define (main)
  (let* ([args (cdr (command-line))]
         [update? (and (pair? args)
                       (string=? (car args) "--update-baseline"))]
         [files
          (map
           normalize-lint-path
           (cond
            [update? (all-files)]
            [(pair? args) (list-sort string<? args)]
            [else (all-files)]))]
         [full? (or update? (null? args))]
         [baseline (read-baseline)]
         [pinned (make-hashtable string-hash string=?)]
         [counts '()]
         [failed? #f]
         [checked 0])
    (for-each
     (lambda (entry)
       (hashtable-set! pinned (entry-path entry) (entry-count entry)))
     baseline)
    (for-each
     (lambda (path)
       (set! checked (+ checked 1))
       (if (or (not (file-exists? path)) (file-directory? path))
           (begin
             (eprintf "lint: ~a: not a file" path)
             (set! failed? #t))
           (let* ([text (file-text path)]
                  [bracket-findings (scan-brackets path text)])
             (for-each
              (lambda (finding)
                (eprintf "lint: ~a" finding)
                (set! failed? #t))
              bracket-findings)
             ;; When the brackets are already wrong the reader error is
             ;; noise; the finding names the line, and that is what the
             ;; report is for.
             (if (pair? bracket-findings)
                 (void)
                 (let ([read-result (read-forms text)])
                   (if (eq? (car read-result) 'error)
                       (let* ([offset (cdr read-result)]
                              [line (line-of-offset text offset)])
                         (eprintf
                          "lint: ~a:~a: the Chez reader refused: ~a"
                          path line (line-text text line))
                         (set! failed? #t))
                       (let ([forms (cdr read-result)])
                         (when (and (has-suffix? path ".sls")
                                    (not
                                     (and (= (length forms) 1)
                                          (pair? (car forms))
                                          (eq? (car (car forms))
                                               'library))))
                           (eprintf
                            "lint: ~a: a library must read as exactly one (library ...) form; read ~a"
                            path (length forms))
                           (set! failed? #t))
                         (let ([count (count-accessors forms)])
                           (set! counts (cons (list path count) counts))
                           (unless update?
                             (let ([allowed (hashtable-ref pinned path #f)])
                               (cond
                                [(and allowed (> count allowed))
                                 (eprintf
                                  "lint: ~a: ~a multi-level accessor uses (pinned ~a, +~a)"
                                  path count allowed (- count allowed))
                                 (set! failed? #t)]
                                [(and (not allowed) (> count 0))
                                 (eprintf
                                  "lint: ~a: ~a multi-level accessor uses, none pinned; run --update-baseline"
                                  path count)
                                 (set! failed? #t)]
                                [(and allowed (< count allowed))
                                 (note
                                  "lint: ~a: ~a uses, pinned ~a -- tighten with --update-baseline"
                                  path count allowed)])))))))))))
     files)
    (if update?
        (if failed?
            (begin
              (eprintf
               "FAIL lint: refusing to write a baseline over a failing file")
              (exit 1))
            (begin
              (write-baseline
               (list-sort
                (lambda (left right)
                  (string<? (entry-path left) (entry-path right)))
                (filter
                 (lambda (entry) (> (entry-count entry) 0))
                 counts)))
              (note "lint: baseline written to ~a" baseline-path)
              (exit 0)))
        (begin
          (when full?
            (for-each
             (lambda (entry)
               (unless (and (member (entry-path entry) files) #t)
                 (note
                  "lint: baseline names ~a, which is no longer linted; removed by --update-baseline"
                  (entry-path entry))))
             baseline))
          (let ([total
                 (let loop ([rest counts] [sum 0])
                   (if (null? rest)
                       sum
                       (loop (cdr rest)
                             (+ sum (entry-count (car rest))))))])
            (if failed?
                (begin
                  (eprintf "FAIL lint: ~a files checked" checked)
                  (exit 1))
                (begin
                  (note
                   "PASS lint: ~a files, ~a multi-level accessor uses pinned"
                   checked total)
                  (exit 0))))))))

(main)
