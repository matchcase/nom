;; -*- lexical-binding: t; -*-
;; scripts/check-indent.el -- is every file `make indent'-clean?
;;
;; Loaded by `make indent-check':
;;
;;   emacs --batch -l scripts/check-indent.el -- FILE ...
;;
;; It never writes. Each file is re-indented in a temp buffer with the same
;; mode and settings `make indent' uses and compared with what is on disk,
;; so one emacs process checks the whole tree and a clean run leaves the
;; working tree untouched.

(require 'scheme)
;; Emacs 31 added `guard' to scheme.el; pin it here so Emacs 30 and 31 agree.
(put 'guard 'scheme-indent-function 1)

(let ((paths (if (and (consp command-line-args-left)
                      (string= (car command-line-args-left) "--"))
                 (cdr command-line-args-left)
               command-line-args-left))
      (failed nil))
  (dolist (path paths)
    (let ((original
            (with-temp-buffer
              (insert-file-contents path)
              (buffer-string)))
          (indented
            (with-temp-buffer
              (insert-file-contents path)
              (scheme-mode)
              (setq indent-tabs-mode nil)
              (indent-region (point-min) (point-max))
              (buffer-string))))
      (unless (string= original indented)
        (message "indent-check: %s is not `make indent'-clean" path)
        (setq failed t))))
  (if failed
      (kill-emacs 1)
    (message "PASS indent-check: %d files" (length paths))))
