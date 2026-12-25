#!r6rs
;; Whole-program build.
;;
;; The library list used to be written out by hand, in an order that had to
;; be a topological sort of the import graph and was not checked to be one.
;; It drifted: `policy' was compiled before `refine', which it imports, so
;; Chez loaded `(nom refine)' from source to satisfy policy and then
;; compiled it again on its own turn. The two compilation instances did not
;; match and the link failed with
;;
;;   refine.wpo does not define expected compilation instance of (nom refine)
;;
;; which takes down build, package, test-package, release-smoke and test.
;; A hand-maintained census rots (scheme-quality 12), so the order is now
;; DERIVED: the directory is the library set, each library's own import form
;; is the edge list, and the sort is checked for cycles.
(import (chezscheme))

(define source-directory "scheme")
(define object-directory "build/chez/lib")
(define library-directory "scheme/nom")

(define (library-source name)
  (string-append library-directory "/" name ".sls"))

(define (library-object name)
  (string-append "build/chez/lib/nom/" name ".so"))

(define (scheme-library-file? entry)
  (let ([n (string-length entry)])
    (and (> n 4)
         (string=? (substring entry (- n 4) n) ".sls"))))

(define (basename-without-extension entry)
  (substring entry 0 (- (string-length entry) 4)))

;; Every .sls in scheme/nom is part of the program. Discovering them beats
;; listing them: a new library that nobody remembered to add to a hand list
;; is silently left out of the image and only fails at run time.
(define library-names
  (sort
   string<?
   (map basename-without-extension
        (filter scheme-library-file? (directory-list library-directory)))))

;; `(library <name> (export ...) (import <spec> ...) body ...)'. Read the
;; datum rather than grepping the text: the reader already knows what a
;; comment is.
(define (library-imports name)
  (let ([datum
         (call-with-input-file (library-source name)
           (lambda (port) (read port)))])
    (unless (and (pair? datum) (eq? (car datum) 'library))
      (error 'build-nom "not a library form" (library-source name)))
    (let ([import-form (list-ref datum 3)])
      (unless (and (pair? import-form) (eq? (car import-form) 'import))
        (error 'build-nom "malformed import form" (library-source name)))
      (cdr import-form))))

;; An import spec is `(nom x)' directly, or wraps one: `(only (nom x) ...)',
;; `(prefix (nom x) p)', `(rename (nom x) ...)', `(except (nom x) ...)'.
;; Anything else -- (chezscheme), (matchable) -- is not ours to order.
(define (spec->nom-dependency spec)
  (cond
   [(not (pair? spec)) #f]
   [(and (eq? (car spec) 'nom)
         (pair? (cdr spec))
         (symbol? (cadr spec)))
    (symbol->string (cadr spec))]
   [(memq (car spec) '(only except prefix rename))
    (and (pair? (cdr spec)) (spec->nom-dependency (cadr spec)))]
   [else #f]))

(define (library-dependencies name)
  (let loop ([rest (library-imports name)] [found '()])
    (if (null? rest)
        (reverse found)
        (let ([dependency (spec->nom-dependency (car rest))])
          (loop (cdr rest)
                (if (and dependency (not (member dependency found)))
                    (cons dependency found)
                    found))))))

;; Depth-first topological sort. `visiting' is the current path, so a cycle
;; is reported as the path that closes it rather than as a hang.
(define (compilation-order names)
  (let ([emitted '()])
    (define (visit name visiting)
      (cond
       [(member name emitted) (void)]
       [(member name visiting)
        (error 'build-nom
               "circular library dependency"
               (reverse (cons name visiting)))]
       [else
        (unless (member name names)
          (error 'build-nom
                 "library imports a (nom ...) library that does not exist"
                 name
                 visiting))
        (for-each
         (lambda (dependency) (visit dependency (cons name visiting)))
         (library-dependencies name))
        (set! emitted (cons name emitted))]))
    (for-each (lambda (name) (visit name '())) names)
    (reverse emitted)))

(define ordered-libraries (compilation-order library-names))

(parameterize
    ([library-directories
      (cons
       (cons source-directory object-directory)
       (library-directories))]
     [generate-wpo-files #t]
     [compile-file-message #f]
     [optimize-level 2])
  (for-each
   (lambda (name)
     (compile-library
      (library-source name)
      (library-object name)))
   ordered-libraries)
  (compile-program
   "scheme/nom-cli.ss"
   "build/chez/nom-cli.so")
  (let ([remaining
         (compile-whole-program
          "build/chez/nom-cli.wpo"
          "build/chez/nom.so")])
    (unless (null? remaining)
      (error 'build-nom
             "whole program retained external Scheme libraries"
             remaining))))
