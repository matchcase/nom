(library (nom artifact)
  (export make-artifact-ref
          artifact-ref?
          artifact-ref-digest
          artifact-ref-length
          artifact-ref-mime)
  (import (chezscheme) (nom base))

  (define (valid-digest? value)
    (and (string? value)
         (= (string-length value) 64)
         (guard
             [condition (else #f)]
           (= (bytevector-length (hex->bytevector value)) 32))))

  (define (make-artifact-ref digest length mime)
    (ensure 'make-artifact-ref
            (valid-digest? digest)
            "invalid SHA-256 digest"
            digest)
    (ensure 'make-artifact-ref
            (and (integer? length) (>= length 0))
            "invalid artifact length"
            length)
    (ensure 'make-artifact-ref
            (and (string? mime)
                 (positive? (string-length mime))
                 (<= (string-length mime) 200))
            "invalid artifact MIME type"
            mime)
    `(artifact-ref ,digest ,length ,mime))

  (define (artifact-ref? value)
    (guard
        [condition (else #f)]
      (and (list? value)
           (= (length value) 4)
           (eq? (car value) 'artifact-ref)
           (equal?
            value
            (make-artifact-ref
             (cadr value)
             (caddr value)
             (cadddr value))))))

  (define (artifact-ref-digest value)
    (ensure 'artifact-ref-digest
            (artifact-ref? value)
            "invalid artifact reference"
            value)
    (cadr value))

  (define (artifact-ref-length value)
    (ensure 'artifact-ref-length
            (artifact-ref? value)
            "invalid artifact reference"
            value)
    (caddr value))

  (define (artifact-ref-mime value)
    (ensure 'artifact-ref-mime
            (artifact-ref? value)
            "invalid artifact reference"
            value)
    (cadddr value)))
