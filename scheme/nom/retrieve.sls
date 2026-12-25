(library (nom retrieve)
  (export embed-text
          cosine-similarity
          retrieve-dimensions)
  (import (chezscheme)
          (nom base))

  ;; A deterministic lexical embedder:
  ;; lowercase word unigrams, word bigrams, and character trigrams are
  ;; feature-hashed into a fixed number of buckets through a sha256-derived
  ;; stable index, TF-weighted. Similarity is cosine -- the dot product over the
  ;; two L2 norms. Deterministic and dependency-free, which nom's replay and
  ;; offline-test requirements need; learned embeddings would break both.
  (define retrieve-dimensions 256)

  (define (alphanumeric? c)
    (or (char-alphabetic? c) (char-numeric? c)))

  (define (tokenize-words text)
    (let loop ([chars (string->list text)] [current '()] [words '()])
      (cond
       [(null? chars)
        (reverse
         (if (null? current)
             words
             (cons (list->string (reverse current)) words)))]
       [else
        (let ([c (char-downcase (car chars))])
          (if (alphanumeric? c)
              (loop (cdr chars) (cons c current) words)
              (loop
               (cdr chars)
               '()
               (if (null? current)
                   words
                   (cons (list->string (reverse current)) words)))))])))

  (define (word-bigrams words)
    (if (or (null? words) (null? (cdr words)))
        '()
        (let loop ([ws words] [out '()])
          (if (null? (cdr ws))
              (reverse out)
              (loop (cdr ws)
                    (cons (string-append (car ws) " " (cadr ws)) out))))))

  (define (compact-text text)
    (list->string
     (reverse
      (fold-left
       (lambda (acc c)
         (let ([d (char-downcase c)])
           (if (alphanumeric? d) (cons d acc) acc)))
       '()
       (string->list text)))))

  (define (char-trigrams text)
    (let* ([s (compact-text text)]
           [len (string-length s)])
      (if (< len 3)
          '()
          (let loop ([i 0] [out '()])
            (if (> (+ i 3) len)
                (reverse out)
                (loop (+ i 1)
                      (cons (substring s i (+ i 3)) out)))))))

  ;; First 8 hex digits of the feature's sha256, as an integer, mod the bucket
  ;; count. Bounded (8 hex digits) and stable across runs.
  (define (feature-bucket feature)
    (mod
     (string->number (substring (sha256-hex (string->utf8 feature)) 0 8) 16)
     retrieve-dimensions))

  (define (embed-text text)
    (let* ([words (tokenize-words text)]
           [features (append words (word-bigrams words) (char-trigrams text))]
           [vector (make-vector retrieve-dimensions 0)])
      (for-each
       (lambda (feature)
         (let ([bucket (feature-bucket feature)])
           (vector-set! vector bucket (+ 1 (vector-ref vector bucket)))))
       features)
      vector))

  (define (dot a b)
    (let loop ([i 0] [acc 0])
      (if (>= i retrieve-dimensions)
          acc
          (loop (+ i 1)
                (+ acc (* (vector-ref a i) (vector-ref b i)))))))

  (define (squared-norm v)
    (let loop ([i 0] [acc 0])
      (if (>= i retrieve-dimensions)
          acc
          (let ([x (vector-ref v i)])
            (loop (+ i 1) (+ acc (* x x)))))))

  (define (cosine-similarity a b)
    (let ([d (dot a b)]
          [na (squared-norm a)]
          [nb (squared-norm b)])
      (if (or (= na 0) (= nb 0))
          0.0
          (fl/ (exact->inexact d)
               (flsqrt (exact->inexact (* na nb))))))))
