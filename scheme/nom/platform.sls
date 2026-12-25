(library (nom platform)
  (export getpid*
          platform-supported?
          canonical-directory
          workspace-contained?
          resolve-workspace-existing
          resolve-workspace-target
          read-bounded-file
          read-workspace-file
          list-workspace-entries
          atomic-write-file
          atomic-write-workspace-file
          workspace-file-mode
          file-condition
          workspace-file-condition
          with-exclusive-file-lease
          with-workspace-lease
          with-workspace-directory
          process-result?
          process-result-status
          process-result-exit-code
          process-result-signal
          process-result-stdout
          process-result-stderr
          process-result-truncated?
          process-result-duration-ms
          run-argv
          run-argv/cancellable)
  (import (chezscheme) (nom base))

  ;; Chez keeps the pure core portable. This authority boundary is deliberately
  ;; explicit: the first production adapter supports POSIX hosts (Linux/macOS)
  ;; and fails closed elsewhere instead of pretending equivalent containment.
  (define (try-load-libc!)
    (let loop ([names '("libc.so.6" "libSystem.B.dylib")])
      (cond
       [(null? names) #f]
       [else
        (guard [condition (else (loop (cdr names)))]
          (load-shared-object (car names))
          (car names))])))

  (define libc-name (try-load-libc!))

  (define (platform-supported?)
    (and libc-name #t))

  (define realpath*
    (and libc-name
         (foreign-procedure "realpath" (string void*) void*)))
  (define free*
    (and libc-name
         (foreign-procedure "free" (void*) void)))
  (define mkstemp*
    (and libc-name
         (foreign-procedure "mkstemp" (void*) int)))
  (define write*
    (and libc-name
         (foreign-procedure "write" (int void* size_t) iptr)))
  (define fsync*
    (and libc-name
         (foreign-procedure "fsync" (int) int)))
  (define close*
    (and libc-name
         (foreign-procedure "close" (int) int)))
  (define fchmod*
    (and libc-name
         (foreign-procedure "fchmod" (int unsigned-int) int)))
  (define open*
    (and libc-name
         (foreign-procedure "open" (string int) int)))
  (define openat*
    (and libc-name
         (foreign-procedure "openat" (int string int) int)))
  (define openat-create*
    (and libc-name
         (foreign-procedure
          "openat" (int string int unsigned-int) int)))
  (define read*
    (and libc-name
         (foreign-procedure "read" (int void* size_t) iptr)))
  (define dup*
    (and libc-name
         (foreign-procedure "dup" (int) int)))
  (define flock*
    (and libc-name
         (foreign-procedure "flock" (int int) int)))
  (define renameat*
    (and libc-name
         (foreign-procedure "renameat" (int string int string) int)))
  (define unlinkat*
    (and libc-name
         (foreign-procedure "unlinkat" (int string int) int)))
  (define fdopendir*
    (and libc-name
         (foreign-procedure "fdopendir" (int) void*)))
  (define readdir*
    (and libc-name
         (foreign-procedure "readdir" (void*) void*)))
  (define closedir*
    (and libc-name
         (foreign-procedure "closedir" (void*) int)))
  (define getpid*
    (and libc-name
         (foreign-procedure "getpid" () int)))
  (define rename*
    (and libc-name
         (foreign-procedure "rename" (string string) int)))
  (define unlink*
    (and libc-name
         (foreign-procedure "unlink" (string) int)))
  (define waitpid*
    (and libc-name
         (foreign-procedure "waitpid" (int void* int) int)))
  (define kill*
    (and libc-name
         (foreign-procedure "kill" (int int) int)))
  (define setpgid*
    (and libc-name
         (foreign-procedure "setpgid" (int int) int)))
  (define pipe*
    (and libc-name
         (foreign-procedure "pipe" (void*) int)))
  (define pipe2*
    (and
     libc-name
     (guard
         [condition (else #f)]
       (foreign-procedure "pipe2" (void* int) int))))
  (define fcntl*
    (and libc-name
         (foreign-procedure "fcntl" (int int int) int)))
  (define posix-spawn*
    (and
     libc-name
     (foreign-procedure
      "posix_spawn"
      (void* string void* void* void* void*)
      int)))
  (define spawn-actions-init*
    (and
     libc-name
     (foreign-procedure
      "posix_spawn_file_actions_init" (void*) int)))
  (define spawn-actions-destroy*
    (and
     libc-name
     (foreign-procedure
      "posix_spawn_file_actions_destroy" (void*) int)))
  (define spawn-actions-adddup2*
    (and
     libc-name
     (foreign-procedure
      "posix_spawn_file_actions_adddup2" (void* int int) int)))
  (define spawn-actions-addfchdir*
    (and
     libc-name
     (guard
         [condition
          (else
           (guard
               [condition (else #f)]
             (foreign-procedure
              "posix_spawn_file_actions_addfchdir"
              (void* int)
              int)))]
       (foreign-procedure
        "posix_spawn_file_actions_addfchdir_np"
        (void* int)
        int))))
  (define spawn-actions-addclosefrom*
    (and
     libc-name
     (guard
         [condition (else #f)]
       (foreign-procedure
        "posix_spawn_file_actions_addclosefrom_np"
        (void* int)
        int))))
  (define spawn-attr-init*
    (and libc-name
         (foreign-procedure "posix_spawnattr_init" (void*) int)))
  (define spawn-attr-destroy*
    (and libc-name
         (foreign-procedure "posix_spawnattr_destroy" (void*) int)))
  (define spawn-attr-setflags*
    (and libc-name
         (foreign-procedure
          "posix_spawnattr_setflags" (void* short) int)))
  (define spawn-attr-setpgroup*
    (and libc-name
         (foreign-procedure
          "posix_spawnattr_setpgroup" (void* int) int)))
  (define errno-location*
    (and
     libc-name
     (guard
         [condition
          (else
           (guard
               [condition (else #f)]
             (foreign-procedure "__error" () void*)))]
       (foreign-procedure "__errno_location" () void*))))

  (define (errno-value)
    (and
     errno-location*
     (foreign-ref 'int (errno-location*) 0)))

  (define (require-platform who)
    (ensure who
            (platform-supported?)
            "this adapter requires a supported POSIX host"))

  (define (pointer->bytes pointer)
    (let loop ([offset 0] [bytes '()])
      (let ([byte (foreign-ref 'unsigned-8 pointer offset)])
        (if (zero? byte)
            (let* ([length (length bytes)]
                   [result (make-bytevector length)])
              (let fill ([rest (reverse bytes)] [index 0])
                (unless (null? rest)
                  (bytevector-u8-set! result index (car rest))
                  (fill (cdr rest) (+ index 1))))
              result)
            (loop (+ offset 1) (cons byte bytes))))))

  (define (pointer->string pointer)
    (utf8->string (pointer->bytes pointer)))

  ;; `utf8->string` substitutes U+FFFD for an invalid sequence rather than
  ;; refusing it, and a filename is bytes that need not be valid UTF-8. Anywhere
  ;; the decoded text is handed back out as an addressable name, the
  ;; substitution has to be detected instead of trusted.
  (define (decodes-losslessly? bytes)
    (guard [condition (else #f)]
      (bytevector=? (string->utf8 (utf8->string bytes)) bytes)))

  (define (bytes<? left right)
    (let ([left-length (bytevector-length left)]
          [right-length (bytevector-length right)])
      (let loop ([index 0])
        (cond
         [(= index left-length) (< left-length right-length)]
         [(= index right-length) #f]
         [else
          (let ([a (bytevector-u8-ref left index)]
                [b (bytevector-u8-ref right index)])
            (if (= a b) (loop (+ index 1)) (< a b)))]))))

  (define (canonical-path path)
    (require-platform 'canonical-path)
    (ensure 'canonical-path
            (and (string? path) (positive? (string-length path)))
            "expected non-empty path"
            path)
    (let ([pointer (realpath* path 0)])
      (ensure 'canonical-path
              (not (= pointer 0))
              "path does not exist or cannot be resolved"
              path)
      (dynamic-wind
          (lambda () (void))
          (lambda () (pointer->string pointer))
          (lambda () (free* pointer)))))

  (define (canonical-directory path)
    (let ([resolved (canonical-path path)])
      (ensure 'canonical-directory
              (file-directory? resolved)
              "path is not a directory"
              path)
      resolved))

  (define (path-join parent child)
    (if (string-suffix? "/" parent)
        (string-append parent child)
        (string-append parent "/" child)))

  (define (workspace-contained? workspace path)
    (and (string? workspace)
         (string? path)
         (or (string=? workspace path)
             (string-prefix?
              (string-append workspace "/")
              path))))

  ;; The git directory is never an ordinary workspace path. A write into
  ;; .git/config can define filter.<name>.clean, which git then executes during
  ;; the diff that git-status and apply-patch perform, so a path adapter that
  ;; accepted it would turn one approved write into an unapproved execution.
  (define (git-directory-component? part)
    (and (= (string-length part) 4)
         (string-ci=? part ".git")))

  (define (check-path-component who part path)
    (ensure who
            (and (positive? (string-length part))
                 (not (string=? part "."))
                 (not (string=? part "..")))
            "invalid workspace path component"
            path)
    (ensure who
            (not (git-directory-component? part))
            "workspace path component names the git directory"
            path))

  (define (relative-components path)
    (ensure 'relative-components
            (and (string? path)
                 (positive? (string-length path))
                 (not (char=? (string-ref path 0) #\/))
                 (not
                  (exists
                   (lambda (character)
                     (or (char=? character #\nul)
                         (char=? character #\\)))
                   (string->list path))))
            "expected a POSIX workspace-relative path"
            path)
    (let ([length (string-length path)])
      (let loop ([start 0] [index 0] [parts '()])
        (cond
         [(= index length)
          (let ([part (substring path start index)])
            (check-path-component 'relative-components part path)
            (reverse (cons part parts)))]
         [(char=? (string-ref path index) #\/)
          (let ([part (substring path start index)])
            (check-path-component 'relative-components part path)
            (loop (+ index 1) (+ index 1) (cons part parts)))]
         [else (loop start (+ index 1) parts)]))))

  (define (components->path parts)
    (string-join parts "/"))

  (define linux-host?
    (and libc-name (string-prefix? "libc.so" libc-name)))

  ;; POSIX open flags differ between Linux and Darwin.  The adapter chooses
  ;; only hosts whose libc name was loaded above and keeps every authority
  ;; traversal fd-relative with O_NOFOLLOW.
  (define O-RDONLY 0)
  (define O-WRONLY 1)
  (define O-CREAT (if linux-host? #o100 #x200))
  (define O-EXCL (if linux-host? #o200 #x800))
  (define O-NONBLOCK (if linux-host? #o4000 #x4))
  (define O-DIRECTORY (if linux-host? #o200000 #x100000))
  (define O-NOFOLLOW (if linux-host? #o400000 #x100))
  (define O-CLOEXEC (if linux-host? #o2000000 #x1000000))
  (define F-SETFD 2)
  (define F-GETFL 3)
  (define F-SETFL 4)
  (define FD-CLOEXEC 1)
  (define EAGAIN (if linux-host? 11 35))
  (define POSIX-SPAWN-SETPGROUP #x02)
  (define POSIX-SPAWN-CLOEXEC-DEFAULT #x4000)
  (define LOCK-EX 2)
  (define LOCK-NB 4)
  (define LOCK-UN 8)
  (define EINTR 4)
  (define ENOENT 2)
  (define ELOOP (if linux-host? 40 62))
  (define dirent-name-offset (if linux-host? 19 21))

  (define workspace-lease-lock (make-mutex))
  (define file-lease-lock (make-mutex))
  (define current-workspace-lease (make-parameter #f))
  (define next-temporary-id 1)

  (define-record-type directory-authority
    (fields descriptor))

  (define (descriptor-path descriptor)
    (string-append
     (if linux-host? "/proc/self/fd/" "/dev/fd/")
     (number->string descriptor)))

  (define (open-workspace-root workspace close-on-exec?)
    (let* ([root (canonical-directory workspace)]
           [flags
            (bitwise-ior
             O-RDONLY
             O-DIRECTORY
             O-NOFOLLOW
             (if close-on-exec? O-CLOEXEC 0))]
           [descriptor (open* root flags)])
      (ensure 'workspace-authority
              (>= descriptor 0)
              "could not open workspace root without following links"
              root
              (errno-value))
      (guard
          [condition
           (else
            (close* descriptor)
            (raise condition))]
        (ensure 'workspace-authority
                (and
                 (file-directory? (descriptor-path descriptor))
                 (string=?
                  (canonical-path (descriptor-path descriptor))
                  root))
                "workspace root changed while authority was acquired"
                root)
        (values root descriptor))))

  (define (with-workspace-lease workspace thunk)
    (ensure 'with-workspace-lease
            (procedure? thunk)
            "expected lease body")
    (let ([existing (current-workspace-lease)])
      (if existing
          (begin
            (ensure 'with-workspace-lease
                    (string=?
                     (car existing)
                     (canonical-directory workspace))
                    "nested authority attempted another workspace"
                    workspace)
            (thunk))
          (dynamic-wind
              (lambda () (mutex-acquire workspace-lease-lock))
              (lambda ()
                (let-values
                    ([(root descriptor)
                      (open-workspace-root workspace #t)])
                  (let ([locked? #f])
                    (dynamic-wind
                        (lambda ()
                          (ensure 'with-workspace-lease
                                  (= (flock*
                                      descriptor
                                      (bitwise-ior LOCK-EX LOCK-NB))
                                     0)
                                  "workspace is held by another nom authority"
                                  root
                                  (errno-value))
                          (set! locked? #t))
                        (lambda ()
                          (parameterize
                              ([current-workspace-lease
                                (cons root descriptor)])
                            (thunk)))
                        (lambda ()
                          (when locked? (flock* descriptor LOCK-UN))
                          (close* descriptor))))))
              (lambda () (mutex-release workspace-lease-lock))))))

  ;; A long-lived session runtime and a one-shot CLI mutation must never own
  ;; different replay heads concurrently. This advisory lease is deliberately
  ;; separate from workspace authority: it serializes the database writer
  ;; without holding the repository directory across provider thinking.
  (define (with-exclusive-file-lease path thunk)
    (require-platform 'with-exclusive-file-lease)
    (ensure 'with-exclusive-file-lease
            (procedure? thunk)
            "expected lease body")
    (let* ([resolved (canonical-path path)]
           [descriptor
            (open*
             resolved
             (bitwise-ior O-RDONLY O-CLOEXEC))])
      (ensure 'with-exclusive-file-lease
              (>= descriptor 0)
              "could not open lease target"
              resolved
              (errno-value))
      (dynamic-wind
          (lambda () (mutex-acquire file-lease-lock))
          (lambda ()
            (let ([locked? #f])
              (dynamic-wind
                  (lambda ()
                    (let ([status
                           (flock*
                            descriptor
                            (bitwise-ior LOCK-EX LOCK-NB))])
                      (let ([observed-errno (errno-value)])
                        (unless (= status 0)
                          (close* descriptor))
                        (ensure 'with-exclusive-file-lease
                                (= status 0)
                                "session is held by another nom writer"
                                resolved
                                observed-errno)
                        (set! locked? #t))))
                  thunk
                  (lambda ()
                    (when locked? (flock* descriptor LOCK-UN))
                    (close* descriptor)))))
          (lambda () (mutex-release file-lease-lock)))))

  (define (with-authority workspace thunk)
    (let ([lease (current-workspace-lease)])
      (if (and
           lease
           (string=?
            (car lease)
            (canonical-directory workspace)))
          (thunk lease)
          (with-workspace-lease
           workspace
           (lambda ()
             (thunk (current-workspace-lease)))))))

  (define (with-open-directory-at parent name close-on-exec? thunk)
    (let* ([flags
            (bitwise-ior
             O-RDONLY
             O-DIRECTORY
             O-NOFOLLOW
             (if close-on-exec? O-CLOEXEC 0))]
           [descriptor (openat* parent name flags)])
      (ensure 'workspace-authority
              (>= descriptor 0)
              "workspace directory component is unavailable or unsafe"
              name
              (errno-value))
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (ensure 'workspace-authority
                    (file-directory? (descriptor-path descriptor))
                    "workspace component is not a directory"
                    name)
            (thunk descriptor))
          (lambda () (close* descriptor)))))

  (define (with-parent-descriptor root parts thunk)
    (let walk ([descriptor root] [remaining (reverse (cdr (reverse parts)))])
      (if (null? remaining)
          (thunk descriptor (car (reverse parts)))
          (with-open-directory-at
           descriptor
           (car remaining)
           #t
           (lambda (child)
             (walk child (cdr remaining)))))))

  (define (with-directory-components root parts close-on-exec? thunk)
    (if (null? parts)
        (let ([copy (dup* root)])
          (ensure 'workspace-authority
                  (>= copy 0)
                  "could not duplicate workspace root descriptor")
          (dynamic-wind
              (lambda () (void))
              (lambda () (thunk copy))
              (lambda () (close* copy))))
        (let walk ([descriptor root] [remaining parts])
          (if (null? (cdr remaining))
              (with-open-directory-at
               descriptor
               (car remaining)
               close-on-exec?
               thunk)
              (with-open-directory-at
               descriptor
               (car remaining)
               #t
               (lambda (child)
                 (walk child (cdr remaining))))))))

  (define (with-workspace-directory-descriptor workspace relative thunk)
    (ensure 'with-workspace-directory
            (procedure? thunk)
            "expected directory body")
    (let ([parts
           (if (string=? relative ".")
               '()
               (relative-components relative))])
      (with-authority
       workspace
       (lambda (lease)
         (with-directory-components
          (cdr lease)
          parts
          #f
          (lambda (descriptor)
            (thunk descriptor)))))))

  (define (with-workspace-directory workspace relative thunk)
    (with-workspace-directory-descriptor
     workspace
     relative
     (lambda (descriptor)
       ;; The opaque value keeps path authority attached to the already-open
       ;; directory. Process launch consumes the descriptor through a spawn
       ;; file action; it never resolves this authority back into a pathname.
       (thunk (make-directory-authority descriptor)))))


  ;; Every foreign transfer buffer in this file is this size, and the write
  ;; loop chunks its input to the same number because that is how big the
  ;; buffer it copies into is. Written out six times as a literal, that
  ;; coupling was invisible: shrinking the allocation without shrinking the
  ;; chunk cap would have written past the end of it.
  (define io-buffer-bytes 8192)

  (define (read-descriptor-bounded descriptor maximum who)
    (ensure who
            (and (integer? maximum) (>= maximum 0))
            "invalid read bound"
            maximum)
    (ensure who
            (file-regular? (descriptor-path descriptor))
            "workspace target is not a regular file")
    (let ([buffer (foreign-alloc io-buffer-bytes)])
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (let loop ([chunks '()] [total 0])
              (let ([count (read* descriptor buffer io-buffer-bytes)])
                (cond
                 [(zero? count)
                  (chunks->bytevector chunks)]
                 [(negative? count)
                  (if (= (or (errno-value) -1) EINTR)
                      (loop chunks total)
                      (error who "workspace read failed" (errno-value)))]
                 [else
                  (ensure who
                          (<= (+ total count) maximum)
                          "file exceeds read bound"
                          (+ total count)
                          maximum)
                  (let ([bytes (make-bytevector count)])
                    (do ([index 0 (+ index 1)])
                        ((= index count))
                      (bytevector-u8-set!
                       bytes
                       index
                       (foreign-ref 'unsigned-8 buffer index)))
                    (loop (cons bytes chunks) (+ total count)))]))))
          (lambda () (foreign-free buffer)))))

  (define (read-workspace-file workspace relative maximum)
    (let ([parts (relative-components relative)])
      (with-authority
       workspace
       (lambda (lease)
         (with-parent-descriptor
          (cdr lease)
          parts
          (lambda (parent name)
            (let ([descriptor
                   (openat*
                    parent
                    name
                    (bitwise-ior
                     O-RDONLY O-NOFOLLOW O-NONBLOCK O-CLOEXEC))])
              (ensure 'read-workspace-file
                      (>= descriptor 0)
                      "workspace file is unavailable or unsafe"
                      relative
                      (errno-value))
              (dynamic-wind
                  (lambda () (void))
                  (lambda ()
                    (read-descriptor-bounded
                     descriptor maximum 'read-workspace-file))
                  (lambda () (close* descriptor))))))))))

  (define (file-condition-at parent name)
    (let ([descriptor
           (openat*
            parent
            name
            (bitwise-ior
             O-RDONLY O-NOFOLLOW O-NONBLOCK O-CLOEXEC))])
      (if (negative? descriptor)
          (case (or (errno-value) -1)
            [(2) '(absent)]
            [(40 62) '(not-regular)]
            [else
             (error 'workspace-file-condition
                    "could not observe workspace target"
                    name
                    (errno-value))])
          (dynamic-wind
              (lambda () (void))
              (lambda ()
                (if (file-regular? (descriptor-path descriptor))
                    `(sha256
                      ,(sha256-hex
                        (read-descriptor-bounded
                         descriptor
                         (* 16 1024 1024)
                         'workspace-file-condition)))
                    '(not-regular)))
              (lambda () (close* descriptor))))))

  ;; The mode a write should install, read through the parent descriptor that
  ;; already authorized the write. The previous implementation ran stat(1) on
  ;; the resolved path as a string, which re-resolves every component from the
  ;; filesystem root after containment had finished deciding, and which put a
  ;; subprocess in the middle of every write.
  ;;
  ;; The permission bits are preserved and the special bits are not: a write
  ;; may never carry a setuid, setgid, or sticky bit onto its result, so the
  ;; prior mode is masked to `#o777`. This used to collapse every mode to
  ;; exactly two (`#o644`/`#o755`, keyed on the owner-execute bit), which
  ;; bought predictability at a price the rationale never named: an operator
  ;; who had restricted a file to `0600` and then approved a `write-file` was
  ;; approving *content*, and the widening to world-readable was a second,
  ;; unrequested effect the approval did not name. The effect receipt now
  ;; names the installed mode, so what a write does to permissions is on the
  ;; record either way. A file that does not yet exist installs as `#o644`.
  (define (installed-mode-at parent name)
    (let ([descriptor
           (openat*
            parent
            name
            (bitwise-ior
             O-RDONLY O-NOFOLLOW O-NONBLOCK O-CLOEXEC))])
      (if (negative? descriptor)
          #o644
          (dynamic-wind
              (lambda () (void))
              (lambda ()
                (let ([mode
                          (guard
                              [condition (else #f)]
                            (get-mode (descriptor-path descriptor)))])
                  (if mode
                      (bitwise-and mode #o777)
                      #o644)))
              (lambda () (close* descriptor))))))

  ;; The mode a write to this path would install, for callers that must name
  ;; it -- the write-file receipt does -- read through the same authority walk
  ;; the write itself uses.
  (define (workspace-file-mode workspace relative)
    (let ([parts (relative-components relative)])
      (with-authority
       workspace
       (lambda (lease)
         (with-parent-descriptor
          (cdr lease)
          parts
          (lambda (parent name)
            (installed-mode-at parent name)))))))

  (define (workspace-file-condition workspace relative)
    (let ([parts (relative-components relative)])
      (with-authority
       workspace
       (lambda (lease)
         (with-parent-descriptor
          (cdr lease)
          parts
          (lambda (parent name)
            (file-condition-at parent name)))))))

  (define (fresh-temporary-name)
    (let ([ordinal next-temporary-id])
      (set! next-temporary-id (+ next-temporary-id 1))
      (string-append
       ".nom-write-"
       (number->string (getpid*))
       "-"
       (number->string ordinal))))

  (define (atomic-write-workspace-file workspace relative bytes expected
                                       . maybe-mode)
    (ensure 'atomic-write-workspace-file
            (bytevector? bytes)
            "write payload must be bytes")
    (ensure 'atomic-write-workspace-file
            (and
             (or (null? maybe-mode) (null? (cdr maybe-mode)))
             (or
              (null? maybe-mode)
              (and
               (integer? (car maybe-mode))
               (<= 0 (car maybe-mode) #o7777))))
            "invalid file mode"
            maybe-mode)
    (let ([parts (relative-components relative)])
      (with-authority
       workspace
       (lambda (lease)
         (with-parent-descriptor
          (cdr lease)
          parts
          (lambda (parent name)
            (let ([temporary #f]
                  [descriptor -1]
                  [installed? #f]
                  [mode
                      (if (null? maybe-mode)
                          (installed-mode-at parent name)
                          (car maybe-mode))])
              (dynamic-wind
                  (lambda () (void))
                  (lambda ()
                    (let create ()
                      (set! temporary (fresh-temporary-name))
                      (set! descriptor
                            (openat-create*
                             parent
                             temporary
                             (bitwise-ior
                              O-WRONLY O-CREAT O-EXCL O-NOFOLLOW O-CLOEXEC)
                             mode))
                      (when (and
                             (negative? descriptor)
                             (= (or (errno-value) -1) 17))
                        (create)))
                    (ensure 'atomic-write-workspace-file
                            (>= descriptor 0)
                            "could not create workspace temporary"
                            relative
                            (errno-value))
                    (write-all! descriptor bytes)
                    (ensure 'atomic-write-workspace-file
                            (= (fsync* descriptor) 0)
                            "could not sync workspace temporary"
                            relative)
                    (ensure 'atomic-write-workspace-file
                            (= (fchmod* descriptor mode) 0)
                            "could not set workspace temporary mode")
                    (ensure 'atomic-write-workspace-file
                            (= (close* descriptor) 0)
                            "could not close workspace temporary")
                    (set! descriptor -1)
                    (ensure 'atomic-write-workspace-file
                            (equal?
                             (file-condition-at parent name)
                             expected)
                            "workspace write precondition changed"
                            relative
                            expected)
                    (ensure 'atomic-write-workspace-file
                            (= (renameat*
                                parent temporary parent name)
                               0)
                            "could not install workspace write"
                            relative
                            (errno-value))
                    (set! installed? #t)
                    (ensure 'atomic-write-workspace-file
                            (= (fsync* parent) 0)
                            "could not sync workspace parent"
                            relative)
                    (file-condition-at parent name))
                  (lambda ()
                    (when (>= descriptor 0) (close* descriptor))
                    (when (and temporary (not installed?))
                      (unlinkat* parent temporary 0)))))))))))

  (define (resolve-workspace-existing workspace relative)
    (let* ([root (canonical-directory workspace)]
           [parts (relative-components relative)]
           [raw (path-join root (components->path parts))])
      (ensure 'resolve-workspace-existing
              (not (file-symbolic-link? raw))
              "final workspace path is a symbolic link"
              relative)
      (let ([resolved (canonical-path raw)])
        (ensure 'resolve-workspace-existing
                (workspace-contained? root resolved)
                "workspace path escapes the workspace"
                relative
                resolved)
        resolved)))

  (define (resolve-workspace-target workspace relative)
    (let* ([root (canonical-directory workspace)]
           [parts (relative-components relative)]
           [name (car (reverse parts))]
           [parents (reverse (cdr (reverse parts)))]
           [parent-raw
            (if (null? parents)
                root
                (path-join root (components->path parents)))]
           [parent (canonical-directory parent-raw)]
           [target (path-join parent name)])
      (ensure 'resolve-workspace-target
              (workspace-contained? root parent)
              "workspace target parent escapes the workspace"
              relative
              parent)
      (ensure 'resolve-workspace-target
              (not (file-symbolic-link? target))
              "workspace target is a symbolic link"
              relative)
      (when (file-exists? target)
        (let ([resolved (canonical-path target)])
          (ensure 'resolve-workspace-target
                  (workspace-contained? root resolved)
                  "workspace target escapes the workspace"
                  relative
                  resolved)))
      target))

  (define (read-bounded-file path maximum)
    (ensure 'read-bounded-file
            (and (integer? maximum) (>= maximum 0))
            "invalid read bound"
            maximum)
    (ensure 'read-bounded-file
            (and (file-exists? path)
                 (file-regular? path)
                 (not (file-symbolic-link? path)))
            "path is not a regular non-symlink file"
            path)
    (let ([port (open-file-input-port path (file-options) 'block #f)])
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (let ([length (file-length port)])
              (ensure 'read-bounded-file
                      (<= length maximum)
                      "file exceeds read bound"
                      path length maximum)
              (let ([bytes (get-bytevector-all port)])
                (if (eof-object? bytes) (make-bytevector 0) bytes))))
          (lambda () (close-port port)))))

  (define (relative-child relative name)
    (if (string=? relative ".")
        name
        (string-append relative "/" name)))

  (define (entry-kind path)
    (cond
     [(file-symbolic-link? path) 'symlink]
     [(file-directory? path) 'directory]
     [(file-regular? path) 'file]
     [else 'other]))

  (define (directory-names-at descriptor maximum)
    (let ([copy (dup* descriptor)]
          [directory 0])
      (ensure 'list-workspace-entries
              (>= copy 0)
              "could not duplicate directory descriptor")
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (set! directory (fdopendir* copy))
            (ensure 'list-workspace-entries
                    (not (= directory 0))
                    "could not stream directory entries"
                    (errno-value))
            (let loop ([result '()] [count 0])
              (when errno-location*
                (foreign-set! 'int (errno-location*) 0 0))
              (let ([entry (readdir* directory)])
                (if (= entry 0)
                    (begin
                      (ensure 'list-workspace-entries
                              (or (not errno-location*)
                                  (zero? (or (errno-value) 0)))
                              "directory stream failed"
                              (errno-value))
                      (list-sort bytes<? result))
                    (let* ([raw
                            (pointer->bytes
                             (+ entry dirent-name-offset))]
                           [name
                            (if (decodes-losslessly? raw)
                                (utf8->string raw)
                                "")])
                      (if (or
                           (string=? name ".")
                           (string=? name "..")
                           (string=? name ".git"))
                          (loop result count)
                          (begin
                            (ensure 'list-workspace-entries
                                    (< count maximum)
                                    "workspace listing exceeds bound"
                                    maximum)
                            (loop
                             (cons raw result)
                             (+ count 1)))))))))
          (lambda ()
            (if (= directory 0)
                (close* copy)
                (closedir* directory))))))

  (define (list-workspace-entries workspace root-relative maximum)
    (ensure 'list-workspace-entries
            (and (integer? maximum) (positive? maximum))
            "invalid listing bound"
            maximum)
    (with-workspace-lease
     workspace
     (lambda ()
       ;; A two-list queue gives O(1) enqueue. Directory entries themselves
       ;; are streamed through readdir and the global bound is checked before
       ;; another name is retained.
       (let walk ([front (list root-relative)]
                  [back '()]
                  [result '()]
                  [count 0])
         (cond
          [(null? front)
           (if (null? back)
               (list-sort
                (lambda (left right)
                  (string<? (cadr left) (cadr right)))
                result)
               (walk (reverse back) '() result count))]
          [else
           (let ([relative (car front)])
             (with-workspace-directory-descriptor
              workspace
              relative
              (lambda (descriptor)
                (let* ([directory-path (descriptor-path descriptor)]
                       [names
                        (directory-names-at
                         descriptor
                         (- maximum count))])
                  (let entries ([rest names]
                                [pending back]
                                [result result]
                                [next-count count])
                    (if (null? rest)
                        (walk
                         (cdr front)
                         pending
                         result
                         next-count)
                        (let* ([raw (car rest)]
                               ;; A name whose bytes are not valid UTF-8
                               ;; cannot be addressed at all: every path this
                               ;; adapter accepts is a Scheme string, and
                               ;; encoding one back produces different bytes.
                               ;; Reporting the U+FFFD substitution would name
                               ;; a file that does not exist -- or, where a
                               ;; genuine U+FFFD twin does exist, name the
                               ;; wrong file and report its kind. Emit a form
                               ;; that says so and that `workspace-path?`
                               ;; refuses, so the name cannot be echoed back
                               ;; as a tool argument.
                               [nameable? (decodes-losslessly? raw)]
                               [name
                                (if nameable?
                                    (utf8->string raw)
                                    (string-append
                                     ":unrepresentable:"
                                     (bytevector->hex raw)))]
                               [child-relative
                                (relative-child relative name)]
                               [_path-bound
                                (ensure
                                 'list-workspace-entries
                                 (<=
                                  (string-length child-relative)
                                  4096)
                                 "workspace path exceeds listing bound"
                                 child-relative)]
                               [kind
                                (if nameable?
                                    (entry-kind
                                     (string-append
                                      directory-path "/" name))
                                    'unrepresentable)]
                               [pending-next
                                (if (eq? kind 'directory)
                                    (cons child-relative pending)
                                    pending)])
                          (entries
                           (cdr rest)
                           pending-next
                           (cons
                            `(entry ,child-relative ,kind)
                            result)
                           (+ next-count 1)))))))))])))))

  (define (copy-bytes-to-foreign! bytes pointer)
    (do ([index 0 (+ index 1)])
        ((= index (bytevector-length bytes)))
      (foreign-set!
       'unsigned-8 pointer index (bytevector-u8-ref bytes index))))

  (define (foreign-c-string string)
    (let* ([bytes (string->utf8 string)]
           [length (bytevector-length bytes)]
           [pointer (foreign-alloc (+ length 1))])
      (copy-bytes-to-foreign! bytes pointer)
      (foreign-set! 'unsigned-8 pointer length 0)
      pointer))

  (define (write-all! descriptor bytes)
    (let* ([length (bytevector-length bytes)]
           [pointer (foreign-alloc (max length 1))])
      (dynamic-wind
          (lambda () (copy-bytes-to-foreign! bytes pointer))
          (lambda ()
            (let loop ([offset 0])
              (unless (= offset length)
                (let ([count
                       (write*
                        descriptor
                        (+ pointer offset)
                        (- length offset))])
                  (ensure 'atomic-write-file
                          (> count 0)
                          "write failed"
                          count)
                  (loop (+ offset count))))))
          (lambda () (foreign-free pointer)))))

  (define (sync-directory! directory)
    ;; O_RDONLY is zero on supported POSIX targets.
    (let ([descriptor (open* directory 0)])
      (ensure 'atomic-write-file
              (>= descriptor 0)
              "could not open containing directory for durability"
              directory)
      (let* ([synced? (= (fsync* descriptor) 0)]
             [closed? (= (close* descriptor) 0)])
        (ensure 'atomic-write-file
                synced?
                "could not sync containing directory"
                directory)
        (ensure 'atomic-write-file
                closed?
                "could not close containing directory"
                directory))))

  (define (atomic-write-file target bytes . maybe-mode)
    (require-platform 'atomic-write-file)
    (ensure 'atomic-write-file
            (bytevector? bytes)
            "write payload must be bytes"
            bytes)
    (ensure 'atomic-write-file
            (and (or (null? maybe-mode)
                     (null? (cdr maybe-mode)))
                 (or (null? maybe-mode)
                     (and
                      (integer? (car maybe-mode))
                      (<= 0 (car maybe-mode) #o7777))))
            "invalid atomic-write file mode"
            maybe-mode)
    (let* ([slash
            (let loop ([index (- (string-length target) 1)])
              (cond
               [(< index 0) #f]
               [(char=? (string-ref target index) #\/) index]
               [else (loop (- index 1))]))]
           [directory
            (if slash (substring target 0 slash) ".")]
           [template
            (path-join directory ".nom-write-XXXXXX")]
           [template-pointer (foreign-c-string template)]
           [descriptor -1]
           [temporary #f]
           [installed? #f])
      (dynamic-wind
          (lambda ()
            (set! descriptor (mkstemp* template-pointer))
            (ensure 'atomic-write-file
                    (>= descriptor 0)
                    "could not create atomic-write temporary"
                    directory)
            (set! temporary (pointer->string template-pointer))
            (ensure 'atomic-write-file
                    (=
                     (fchmod*
                      descriptor
                      (if (null? maybe-mode) #o644 (car maybe-mode)))
                     0)
                    "could not set atomic-write temporary mode"
                    temporary))
          (lambda ()
            (write-all! descriptor bytes)
            (ensure 'atomic-write-file
                    (= (fsync* descriptor) 0)
                    "could not sync atomic-write temporary"
                    temporary)
            (ensure 'atomic-write-file
                    (= (close* descriptor) 0)
                    "could not close atomic-write temporary"
                    temporary)
            (set! descriptor -1)
            (ensure 'atomic-write-file
                    (= (rename* temporary target) 0)
                    "could not install atomic write"
                    temporary target)
            (set! installed? #t)
            (sync-directory! directory)
            target)
          (lambda ()
            (when (>= descriptor 0) (close* descriptor))
            (when (and temporary (not installed?))
              (unlink* temporary))
            (foreign-free template-pointer)))))

  (define (file-condition path)
    (cond
     [(not (file-exists? path)) '(absent)]
     [(or (file-symbolic-link? path)
          (not (file-regular? path)))
      '(not-regular)]
     [else
      `(sha256
        ,(sha256-hex
          (read-bounded-file path (* 16 1024 1024))))]))

  (define-record-type process-result
    (fields status exit-code signal stdout stderr truncated? duration-ms))

  (define (monotonic-ms)
    (let ([time (current-time 'time-monotonic)])
      (+ (* (time-second time) 1000)
         (quotient (time-nanosecond time) 1000000))))

  (define poll-duration
    (make-time 'time-duration 10000000 0))

  ;; How long the reader keeps draining after the child has been reaped.
  ;; Long enough for bytes already written to a pipe to be read out, short
  ;; enough that an escaped descendant holding the pipes cannot use it to
  ;; extend the run.
  (define post-reap-drain-ms 50)

  (define current-run-cancellation?
    (make-parameter (lambda () #f)))

  (define (shell-quote string)
    (ensure 'run-argv
            (and (string? string)
                 (not
                  (exists
                   (lambda (character) (char=? character #\nul))
                   (string->list string))))
            "argv contains NUL"
            string)
    (let-values ([(port extract) (open-string-output-port)])
      (put-char port #\')
      (for-each
       (lambda (character)
         (if (char=? character #\')
             (put-string port "'\"'\"'")
             (put-char port character)))
       (string->list string))
      (put-char port #\')
      (extract)))

  (define (process-home)
    (let ([value (getenv "HOME")])
      (if (and (string? value) (positive? (string-length value)))
          value
          "/")))

  (define (process-path)
    ;; Do not inherit PATH verbatim: a relative or workspace entry would let a
    ;; repository replace the verifier's `make`, `cargo`, or another automatic
    ;; command. Keep the conventional system locations plus the two common
    ;; per-user executable directories needed by Rust and local installs.
    ;;
    ;; The per-user directories come last, and the order is the point. One
    ;; approved `run-process` can write anywhere the operator can, including
    ;; `~/.local/bin`; with those directories ahead of the system ones it could
    ;; leave a `git` there and be executed by every later *auto-approved*
    ;; `git-status`, turning a single approval into standing automatic
    ;; execution. Searching the system locations first means a shadowing copy
    ;; loses to the real binary while a tool that only exists per-user -- the
    ;; reason these entries are here at all -- still resolves.
    ;;
    ;; This narrows the vector rather than closing it: on a host where a
    ;; package prefix such as `/usr/local/bin` or `/opt/homebrew/bin` is
    ;; operator-writable, that directory is a shadowing site too, and it cannot
    ;; be dropped because on those same hosts it is where the real binary is.
    (let ([home (process-home)])
      (string-join
       (list
        "/usr/bin"
        "/bin"
        "/usr/local/bin"
        "/opt/homebrew/bin"
        "/usr/sbin"
        "/sbin"
        (string-append home "/.cargo/bin")
        (string-append home "/.local/bin"))
       ":")))

  (define (allowed-process-environment)
    (let ([optional
           (filter-map
            (lambda (name)
              (let ([value (getenv name)])
                (and
                 (string? value)
                 (positive? (string-length value))
                 (string-append name "=" value))))
            '("LANG" "LC_ALL"))])
      (append
       (list
        (string-append "PATH=" (process-path))
        (string-append "HOME=" (process-home))
        (string-append
         "TMPDIR="
         (let ([value (getenv "TMPDIR")])
           (if (and
                (string? value)
                (positive? (string-length value)))
               value
               "/tmp"))))
       optional)))

  (define (process-command program argv)
    ;; The initial read is a launch gate. The parent establishes a fresh process
    ;; group before releasing it, making timeout cancellation cover descendants.
    ;; `env -i` plus the explicit allowlist removes credentials such as
    ;; NOM_API_KEY from the child's environment. That stops accidental
    ;; leakage -- a verifier echoing its environment into output, a crash dump,
    ;; or a log line -- but it is not a containment boundary: the child runs
    ;; as the same uid and can read /proc/<nom-pid>/environ or any file the
    ;; operator can read. CONTRACT.md section 2 scopes the guarantee the same
    ;; way; do not strengthen this comment without an OS-level sandbox behind
    ;; it.
    (string-append
     "if IFS= read -r _nom_launch; then exec /usr/bin/env -i "
     (string-join
      (map shell-quote (allowed-process-environment))
      " ")
     " "
     (string-join
      (map shell-quote (cons program argv))
      " ")
     "; else exit 125; fi"))

  (define-record-type
      (foreign-string-array
       raw-make-foreign-string-array
       foreign-string-array?)
    (fields array pointers))

  (define (make-foreign-string-array strings)
    (let* ([pointer-size (foreign-sizeof 'void*)]
           [array
            (foreign-alloc
             (* pointer-size (+ (length strings) 1)))]
           [pointers (map foreign-c-string strings)])
      (let loop ([rest pointers] [index 0])
        (if (null? rest)
            (foreign-set!
             'void* array (* index pointer-size) 0)
            (begin
              (foreign-set!
               'void* array (* index pointer-size) (car rest))
              (loop (cdr rest) (+ index 1)))))
      (raw-make-foreign-string-array array pointers)))

  (define (free-foreign-string-array! value)
    (for-each foreign-free
              (foreign-string-array-pointers value))
    (foreign-free (foreign-string-array-array value)))

  (define-record-type
      (descriptor-pipe raw-make-descriptor-pipe descriptor-pipe?)
    (fields read write))

  (define (make-descriptor-pipe)
    (let ([storage
           (foreign-alloc (* 2 (foreign-sizeof 'int)))])
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (let ([result
                   (if pipe2*
                       (pipe2* storage O-CLOEXEC)
                       (pipe* storage))])
              (ensure 'run-argv
                      (= result 0)
                      "could not create process pipe"
                      result
                      (errno-value))
              (let ([read-end (foreign-ref 'int storage 0)]
                    [write-end
                     (foreign-ref
                      'int storage (foreign-sizeof 'int))])
                (unless pipe2*
                  (ensure 'run-argv
                          (and
                           (= (fcntl*
                               read-end F-SETFD FD-CLOEXEC)
                              0)
                           (= (fcntl*
                               write-end F-SETFD FD-CLOEXEC)
                              0))
                          "could not protect process pipe descriptors"))
                (raw-make-descriptor-pipe read-end write-end))))
          (lambda () (foreign-free storage)))))

  (define (close-descriptor! descriptor)
    (when (and (integer? descriptor) (>= descriptor 0))
      (close* descriptor)))

  (define (nonblocking-descriptor descriptor)
    (let ([flags (fcntl* descriptor F-GETFL 0)])
      (ensure 'run-argv
              (>= flags 0)
              "could not read process pipe flags"
              (errno-value))
      (ensure 'run-argv
              (zero?
               (fcntl*
                descriptor F-SETFL (bitwise-ior flags O-NONBLOCK)))
              "could not make the process pipe non-blocking"
              (errno-value)))
    descriptor)

  (define (spawn-action! who action . arguments)
    (let ([result (apply action arguments)])
      (ensure who
              (= result 0)
              "could not construct process spawn action"
              result)))

  (define (spawn-process-ports command directory-descriptor)
    (ensure 'run-argv
            (and
             posix-spawn*
             spawn-actions-init*
             spawn-actions-destroy*
             spawn-actions-adddup2*
             spawn-actions-addfchdir*
             spawn-attr-init*
             spawn-attr-destroy*
             spawn-attr-setflags*
             spawn-attr-setpgroup*
             (or spawn-actions-addclosefrom*
                 (not linux-host?)))
            "POSIX spawn lacks descriptor-relative containment support")
    (let ([stdin-pipe #f]
          [stdout-pipe #f]
          [stderr-pipe #f]
          [actions (foreign-alloc 1024)]
          [attributes (foreign-alloc 1024)]
          [pid-slot (foreign-alloc (foreign-sizeof 'int))]
          [argv #f]
          [environment #f]
          [actions-initialized? #f]
          [attributes-initialized? #f]
          [process-id #f]
          [stdin-descriptor #f]
          [stdout-descriptor #f]
          [stderr-descriptor #f]
          [ports-transferred? #f])
      (dynamic-wind
          (lambda () (void))
          (lambda ()
            (set! stdin-pipe (make-descriptor-pipe))
            (set! stdout-pipe (make-descriptor-pipe))
            (set! stderr-pipe (make-descriptor-pipe))
            (set! argv
                  (make-foreign-string-array
                   (list "sh" "-c" command)))
            ;; The shell receives no inherited environment. It immediately
            ;; replaces itself with `env -i` and the explicit allowlist.
            (set! environment (make-foreign-string-array '()))
            (spawn-action!
             'run-argv spawn-actions-init* actions)
            (set! actions-initialized? #t)
            (spawn-action!
             'run-argv
             spawn-actions-adddup2*
             actions
             (descriptor-pipe-read stdin-pipe)
             0)
            (spawn-action!
             'run-argv
             spawn-actions-adddup2*
             actions
             (descriptor-pipe-write stdout-pipe)
             1)
            (spawn-action!
             'run-argv
             spawn-actions-adddup2*
             actions
             (descriptor-pipe-write stderr-pipe)
             2)
            (spawn-action!
             'run-argv
             spawn-actions-addfchdir*
             actions
             directory-descriptor)
            (when spawn-actions-addclosefrom*
              (spawn-action!
               'run-argv
               spawn-actions-addclosefrom*
               actions
               3))
            (spawn-action!
             'run-argv spawn-attr-init* attributes)
            (set! attributes-initialized? #t)
            (spawn-action!
             'run-argv
             spawn-attr-setpgroup*
             attributes
             0)
            (spawn-action!
             'run-argv
             spawn-attr-setflags*
             attributes
             (bitwise-ior
              POSIX-SPAWN-SETPGROUP
              (if (and
                   (not linux-host?)
                   (not spawn-actions-addclosefrom*))
                  POSIX-SPAWN-CLOEXEC-DEFAULT
                  0)))
            (let ([result
                   (posix-spawn*
                    pid-slot
                    "/bin/sh"
                    actions
                    attributes
                    (foreign-string-array-array argv)
                    (foreign-string-array-array environment))])
              (ensure 'run-argv
                      (= result 0)
                      "descriptor-relative process spawn failed"
                      result)
              (let ([pid (foreign-ref 'int pid-slot 0)])
                (set! process-id pid)
                (close-descriptor!
                 (descriptor-pipe-read stdin-pipe))
                (close-descriptor!
                 (descriptor-pipe-write stdout-pipe))
                (close-descriptor!
                 (descriptor-pipe-write stderr-pipe))
                (set! stdin-pipe
                      (raw-make-descriptor-pipe
                       -1 (descriptor-pipe-write stdin-pipe)))
                (set! stdout-pipe
                      (raw-make-descriptor-pipe
                       (descriptor-pipe-read stdout-pipe) -1))
                (set! stderr-pipe
                      (raw-make-descriptor-pipe
                       (descriptor-pipe-read stderr-pipe) -1))
                (set! stdin-descriptor
                      (nonblocking-descriptor
                       (descriptor-pipe-write stdin-pipe)))
                (set! stdin-pipe
                      (raw-make-descriptor-pipe -1 -1))
                ;; The output ends stay raw descriptors, and non-blocking. A
                ;; reader that can block is a reader the caller cannot abandon,
                ;; and abandoning it at the deadline is the whole point: a
                ;; descendant that left the process group holds these pipes open
                ;; for as long as it likes.
                (set! stdout-descriptor
                      (nonblocking-descriptor
                       (descriptor-pipe-read stdout-pipe)))
                (set! stdout-pipe
                      (raw-make-descriptor-pipe -1 -1))
                (set! stderr-descriptor
                      (nonblocking-descriptor
                       (descriptor-pipe-read stderr-pipe)))
                (set! stderr-pipe
                      (raw-make-descriptor-pipe -1 -1))
                (set! ports-transferred? #t)
                (values
                 stdin-descriptor
                 stdout-descriptor
                 stderr-descriptor
                 pid))))
          (lambda ()
            (when actions-initialized?
              (spawn-actions-destroy* actions))
            (when attributes-initialized?
              (spawn-attr-destroy* attributes))
            (when argv (free-foreign-string-array! argv))
            (when environment
              (free-foreign-string-array! environment))
            (foreign-free actions)
            (foreign-free attributes)
            (foreign-free pid-slot)
            (unless ports-transferred?
              (close-descriptor! (or stdin-descriptor -1))
              (close-descriptor! (or stdout-descriptor -1))
              (close-descriptor! (or stderr-descriptor -1))
              (when stdin-pipe
                (close-descriptor!
                 (descriptor-pipe-read stdin-pipe))
                (close-descriptor!
                 (descriptor-pipe-write stdin-pipe)))
              (when stdout-pipe
                (close-descriptor!
                 (descriptor-pipe-read stdout-pipe))
                (close-descriptor!
                 (descriptor-pipe-write stdout-pipe)))
              (when stderr-pipe
                (close-descriptor!
                 (descriptor-pipe-read stderr-pipe))
                (close-descriptor!
                 (descriptor-pipe-write stderr-pipe)))
              (when process-id
                (guard [condition (else (void))]
                  (kill* (- process-id) 15))
                (guard [condition (else (void))]
                  (waitpid* process-id 0 0))))))))

  (define (bytevector-slice bytes count)
    (let ([result (make-bytevector count)])
      (bytevector-copy! bytes 0 result 0 count)
      result))

  (define (chunks->bytevector chunks)
    (let* ([ordered (reverse chunks)]
           [length
            (apply + 0 (map bytevector-length ordered))]
           [result (make-bytevector length)])
      (let loop ([rest ordered] [offset 0])
        (if (null? rest)
            result
            (let ([chunk (car rest)])
              (bytevector-copy!
               chunk 0 result offset (bytevector-length chunk))
              (loop
               (cdr rest)
               (+ offset (bytevector-length chunk))))))))

  ;; Three orthogonal facts, reported independently: why the wait ended, and
  ;; what the operating system actually said about the process.
  ;;
  ;; They used to collapse. On either interrupted path the real wait-status
  ;; was thrown away, the exit code reported as #f, and the signal reported
  ;; as 15 -- whether or not the process died of SIGTERM. So a process that
  ;; trapped SIGTERM, tidied up and exited 0 inside the grace window, and a
  ;; process that ignored SIGTERM and was killed with SIGKILL, produced
  ;; byte-identical results: `(timed-out #f 15)'. Two materially different
  ;; outcomes, indistinguishable, and at least one of them asserting a
  ;; signal that was never delivered. `process-summary' puts these fields
  ;; straight into a durable receipt, so that was a receipt stating a fact
  ;; nobody observed -- which is the one thing this harness is supposed not
  ;; to do.
  ;;
  ;; STATUS keeps its vocabulary, so `cut short' still reads at a glance and
  ;; the verifier gate that requires `exited' is unchanged: a run that was
  ;; interrupted cannot be classified as a clean success just because the
  ;; process it interrupted managed to exit 0 on the way out.
  ;; OBSERVED? is #f when no disposition was ever read -- the ECHILD case,
  ;; where another party reaped the child first. Then the exit code and the
  ;; signal are both unknown, and saying so is the only honest report.
  (define (status->result status timed-out? cancelled? . maybe-observed)
    (let* ([observed?
            (or (null? maybe-observed) (car maybe-observed))]
           [signal (bitwise-and status #x7f)]
           [exited? (and observed? (zero? signal))]
           ;; What the OS reported, regardless of why we stopped waiting.
           [observed-exit-code
            (and observed?
                 exited?
                 (bitwise-and
                  (bitwise-arithmetic-shift-right status 8)
                  #xff))]
           [observed-signal
            (and observed? (not exited?) signal)])
      (list
       (cond
        [cancelled? 'cancelled]
        [timed-out? 'timed-out]
        [(not observed?) 'unobserved]
        [exited? 'exited]
        [else 'signalled])
       observed-exit-code
       observed-signal)))

  (define (run-argv/descriptor program argv directory-descriptor timeout-ms
                               output-maximum . maybe-input)
    (require-platform 'run-argv)
    (ensure 'run-argv
            (and (string? program) (positive? (string-length program)))
            "invalid program"
            program)
    (ensure 'run-argv
            (and (list? argv) (for-all string? argv))
            "invalid argv"
            argv)
    (ensure 'run-argv
            (and
             (integer? directory-descriptor)
             (>= directory-descriptor 0)
             (file-directory?
              (descriptor-path directory-descriptor)))
            "invalid process directory authority"
            directory-descriptor)
    (ensure 'run-argv
            (and (integer? timeout-ms) (positive? timeout-ms))
            "invalid process timeout"
            timeout-ms)
    (ensure 'run-argv
            (and (integer? output-maximum) (positive? output-maximum))
            "invalid process output bound"
            output-maximum)
    (ensure 'run-argv
            (and (or (null? maybe-input)
                     (null? (cdr maybe-input)))
                 (or (null? maybe-input)
                     (bytevector? (car maybe-input))))
            "expected at most one bytevector stdin payload"
            maybe-input)
    (let-values
        ([(stdin stdout stderr pid)
          (spawn-process-ports
           (process-command program argv)
           directory-descriptor)])
      ;; The unwind region starts immediately after process creation. Every
      ;; later allocation and thread creation is inside it, so even a setup
      ;; exception closes the launch gate and reaps the child.
      (let ([status-slot #f]
            [read-buffer #f]
            [write-buffer #f]
            [group-established? #f]
            [reaped? #f]
            ;; Closing a raw descriptor twice can close whatever the number
            ;; was reused for, so the one place that may close stdin early
            ;; records it for the cleanup path.
            [stdin-closed? #f])
        (dynamic-wind
            (lambda () (void))
            (lambda ()
              (let* ([start (monotonic-ms)]
                     [deadline (+ start timeout-ms)]
                     [remaining output-maximum]
                     [truncated? #f]
                     [stdout-chunks '()]
                     [stderr-chunks '()]
                     [stdout-open? #t]
                     [stderr-open? #t]
                     [stdin-open? #t]
                     ;; The leading newline releases the launch gate the spawned
                     ;; shell blocks on; any caller payload follows it.
                     [pending-input
                      (let* ([payload
                              (if (pair? maybe-input)
                                  (car maybe-input)
                                  (make-bytevector 0))]
                             [length (bytevector-length payload)]
                             [combined (make-bytevector (+ 1 length))])
                        (bytevector-u8-set! combined 0 10)
                        (bytevector-copy! payload 0 combined 1 length)
                        combined)]
                     [input-offset 0]
                     [wait-status 0]
                     [status-observed? #t]
                     [timed-out? #f]
                     [cancelled? #f])
                (define (retain! bytes stdout?)
                  (let* ([length (bytevector-length bytes)]
                         [kept (min remaining length)])
                    (when (< kept length) (set! truncated? #t))
                    (when (> kept 0)
                      (let ([chunk
                             (if (= kept length)
                                 bytes
                                 (bytevector-slice bytes kept))])
                        (if stdout?
                            (set! stdout-chunks
                                  (cons chunk stdout-chunks))
                            (set! stderr-chunks
                                  (cons chunk stderr-chunks)))
                        (set! remaining (- remaining kept))))))
                ;; Reading happens on this thread, interleaved with waiting, so
                ;; there is no reader to abandon and no port for the cleanup path
                ;; to close underneath one. A descriptor with nothing to give
                ;; right now answers EAGAIN instead of blocking, which is what
                ;; lets the loop below reach its own deadline check.
                (define (drain! descriptor stdout?)
                  (let loop ([progress? #f])
                    (let ([count (read* descriptor read-buffer io-buffer-bytes)])
                      (cond
                       [(zero? count)
                        (if stdout?
                            (set! stdout-open? #f)
                            (set! stderr-open? #f))
                        #t]
                       [(negative? count)
                        (let ([code (or (errno-value) -1)])
                          (cond
                           [(= code EINTR) (loop progress?)]
                           [(= code EAGAIN) progress?]
                           [else
                            (error
                             'run-argv
                             "process output read failed"
                             code)]))]
                       [else
                        (let ([bytes (make-bytevector count)])
                          (do ([index 0 (+ index 1)])
                              ((= index count))
                            (bytevector-u8-set!
                             bytes
                             index
                             (foreign-ref
                              'unsigned-8 read-buffer index)))
                          (retain! bytes stdout?))
                        (loop #t)]))))
                (define (drain-both!)
                  (let ([stdout-progress?
                         (and stdout-open? (drain! stdout #t))]
                        [stderr-progress?
                         (and stderr-open? (drain! stderr #f))])
                    (or stdout-progress? stderr-progress?)))
                (define (close-input!)
                  (close-descriptor! stdin)
                  (set! stdin-closed? #t)
                  (set! stdin-open? #f))
                ;; stdin is fed from the same loop rather than written up front,
                ;; because a blocking write to a child that fills its stdout
                ;; before reading its stdin deadlocks the pair.
                (define (push-input!)
                  (cond
                   [(not stdin-open?) #f]
                   [(= input-offset (bytevector-length pending-input))
                    (close-input!)
                    #t]
                   [else
                    (let ([count
                           (min io-buffer-bytes
                                (- (bytevector-length pending-input)
                                   input-offset))])
                      (do ([index 0 (+ index 1)])
                          ((= index count))
                        (foreign-set!
                         'unsigned-8
                         write-buffer
                         index
                         (bytevector-u8-ref
                          pending-input (+ input-offset index))))
                      (let ([wrote (write* stdin write-buffer count)])
                        (cond
                         [(positive? wrote)
                          (set! input-offset (+ input-offset wrote))
                          #t]
                         [(and (negative? wrote)
                               (memv (or (errno-value) -1)
                                     (list EINTR EAGAIN)))
                          #f]
                         [else
                          ;; The child closed its stdin, which is its right.
                          ;; The rest of the payload has no reader.
                          (close-input!)
                          #t])))]))
                (set! status-slot
                      (foreign-alloc (foreign-sizeof 'int)))
                (foreign-set! 'int status-slot 0 0)
                (set! read-buffer (foreign-alloc io-buffer-bytes))
                (set! write-buffer (foreign-alloc io-buffer-bytes))
                ;; POSIX spawn establishes the group before `/bin/sh` executes,
                ;; so descendants are cancellable from their first instruction.
                (set! group-established? #t)
                (let wait-loop ()
                  (let ([moved?
                         (let* ([drained? (drain-both!)]
                                [pushed? (push-input!)])
                           (or drained? pushed?))]
                        [waited (waitpid* pid status-slot 1)]
                        [cancel-now?
                         (guard
                             [condition (else #t)]
                           ((current-run-cancellation?)))])
                    (cond
                     [(= waited pid)
                      (set! reaped? #t)
                      (set! wait-status
                            (foreign-ref 'int status-slot 0))]
                     [(and
                       (zero? waited)
                       (not cancel-now?)
                       (< (monotonic-ms) deadline))
                      (unless moved? (sleep poll-duration))
                      (wait-loop)]
                     [(zero? waited)
                      (set! cancelled? cancel-now?)
                      (set! timed-out? (not cancel-now?))
                      (kill* (- pid) 15)
                      (let terminate-loop
                          ([until (+ (monotonic-ms) 100)])
                        (let ([terminated
                               (waitpid* pid status-slot 1)])
                          (cond
                           [(= terminated pid)
                            (set! reaped? #t)
                            (set! wait-status
                                  (foreign-ref 'int status-slot 0))]
                           [(< (monotonic-ms) until)
                            ;; Keep reading while the group is being torn
                            ;; down. A child blocked writing into a full pipe
                            ;; cannot act on the signal until it is unblocked.
                            (unless (drain-both!)
                              (sleep poll-duration))
                            (terminate-loop until)]
                           [else
                            (kill* (- pid) 9)
                            (let ([final
                                   (waitpid*
                                    pid status-slot 0)])
                              (cond
                               [(= final pid)
                                (set! reaped? #t)
                                (set! wait-status
                                      (foreign-ref
                                       'int status-slot 0))]
                               ;; ECHILD: something else reaped the child,
                               ;; so no disposition was ever observed. This
                               ;; used to `(set! wait-status 15)' -- SIGTERM
                               ;; -- immediately after escalating to
                               ;; SIGKILL, so the receipt asserted a signal
                               ;; that was both unobserved and the wrong
                               ;; one. Absence of evidence is not evidence
                               ;; (ASSUMPTIONS A10); the run is still cut
                               ;; short, and the two facts it cannot supply
                               ;; are reported as unknown.
                               [(and
                                 (= final -1)
                                 (= (or (errno-value) -1) 10))
                                (set! reaped? #t)
                                (set! status-observed? #f)]
                               [else
                                (error
                                 'run-argv
                                 "could not reap timed-out process"
                                 pid
                                 final
                                 (errno-value))]))])))]
                     [else
                      (error
                       'run-argv "waitpid failed" pid waited)])))
                ;; The direct child has been reaped, but the pipes stay open for
                ;; as long as any descendant holds them, and a descendant that
                ;; left the spawned process group — `setsid` is enough — survives
                ;; the group kill. End-of-file is therefore not something this
                ;; adapter may wait on: doing so hands an escaped process the
                ;; workspace lease and the effect lock for as long as it cares to
                ;; keep them. The deadline bounds the wait instead, and whatever
                ;; such a process writes afterwards is not part of this run.
                ;; The settle window runs to the deadline, or for a short grace
                ;; after the child was reaped -- whichever is later.
                ;;
                ;; It used to be the deadline alone, which is already in the
                ;; past on every timeout, so the loop body never ran there and
                ;; anything the child wrote on its way out was dropped. A
                ;; process that traps SIGTERM, prints why it is stopping and
                ;; exits 0 produced a receipt carrying exit code 0 and NO
                ;; output: the one line explaining the shutdown was the line
                ;; discarded. The terminate-loop drains too, but it calls
                ;; waitpid first, so a child that prints and exits promptly is
                ;; reaped before the next drain and its bytes stay in the pipe.
                ;;
                ;; The grace is bounded and does not weaken the escape rule
                ;; below: a descendant still holding the pipes after it keeps
                ;; them open, and open pipes still mean the run overran.
                (let ([settle-until
                       (if reaped?
                           (max deadline (+ (monotonic-ms) post-reap-drain-ms))
                           deadline)])
                  (let settle-loop ()
                    (when (and (or stdout-open? stderr-open?)
                               (not cancelled?)
                               (< (monotonic-ms) settle-until))
                      (unless (drain-both!)
                        (sleep poll-duration))
                      (settle-loop))))
                ;; A run still holding its pipes here overran its bound, whatever
                ;; status the direct child reported. The durable receipt must not
                ;; assert that such a run completed within its authorization.
                ;;
                ;; Open pipes are the whole test. The clock alone is not: a child
                ;; that exits inside the final poll tick is reaped cleanly, with
                ;; both pipes at EOF and every byte captured, a few milliseconds
                ;; after the deadline the parent slept across -- and flagging
                ;; that on `(> now deadline)` durably receipted a clean exit as
                ;; timed out with its real status discarded (observed 20/20 on a
                ;; 40 ms child under a 45 ms bound). Every wait this adapter
                ;; actually cut short is already flagged where it was cut: the
                ;; wait-loop's deadline branch, or the pipes still open here.
                (when (and (not cancelled?)
                           (or stdout-open?
                               stderr-open?))
                  (set! timed-out? #t))
                (let* ([decoded
                        (status->result
                         wait-status timed-out? cancelled?
                         status-observed?)]
                       [status (car decoded)]
                       [exit-code (cadr decoded)]
                       [signal (caddr decoded)])
                  (make-process-result
                   status
                   exit-code
                   signal
                   (chunks->bytevector stdout-chunks)
                   (chunks->bytevector stderr-chunks)
                   truncated?
                   (- (monotonic-ms) start)))))
            (lambda ()
              ;; This cleanup also covers setup failures. Closing the gate keeps
              ;; an unreleased child from executing repository code; termination
              ;; and reaping prevent a blocked child or zombie from escaping.
              (unless stdin-closed?
                (guard [condition (else (void))]
                  (close-descriptor! stdin)))
              (unless reaped?
                (guard
                    [condition (else (void))]
                  (kill*
                   (if group-established? (- pid) pid)
                   15))
                (let ([waited
                       (guard
                           [condition (else -1)]
                         (waitpid*
                          pid (or status-slot 0) 1))])
                  (unless (or (= waited pid)
                              (and (= waited -1)
                                   (= (or (errno-value) -1) 10)))
                    (guard
                        [condition (else (void))]
                      (kill*
                       (if group-established? (- pid) pid)
                       9))
                    (guard
                        [condition (else (void))]
                      (waitpid*
                       pid (or status-slot 0) 0)))))
              ;; Nothing else reads these, so closing them here cannot pull a
              ;; descriptor out from under a concurrent reader. Abandoning an
              ;; escaped descendant's pipe is exactly what the deadline above
              ;; decided to do.
              (guard [condition (else (void))]
                (close-descriptor! stdout))
              (guard [condition (else (void))]
                (close-descriptor! stderr))
              (when status-slot
                (foreign-free status-slot))
              (when read-buffer (foreign-free read-buffer))
              (when write-buffer (foreign-free write-buffer)))))))

  (define (run-argv program argv cwd timeout-ms output-maximum
                    . maybe-input)
    (cond
     [(directory-authority? cwd)
      (apply
       run-argv/descriptor
       program
       argv
       (directory-authority-descriptor cwd)
       timeout-ms
       output-maximum
       maybe-input)]
     [(string? cwd)
      (let-values
          ([(root descriptor)
            (open-workspace-root cwd #f)])
        (dynamic-wind
            (lambda () (void))
            (lambda ()
              (apply
               run-argv/descriptor
               program
               argv
               descriptor
               timeout-ms
               output-maximum
               maybe-input))
            (lambda () (close* descriptor))))]
     [else
      (error
       'run-argv
       "expected a path or directory authority"
       cwd)]))

  (define (run-argv/cancellable program argv cwd timeout-ms output-maximum
                                cancellation? . maybe-input)
    (ensure 'run-argv/cancellable
            (procedure? cancellation?)
            "cancellation check must be a procedure")
    (parameterize
        ([current-run-cancellation? cancellation?])
      (apply
       run-argv
       program argv cwd timeout-ms output-maximum
       maybe-input)))
  )
