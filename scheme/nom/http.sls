(library (nom http)
  (export http-available?
          http-response?
          http-response-status
          http-response-body
          http-response-duration-ms
          http-response-retry-after-ms
          http-cancelled?
          http-oversized?
          http-post-json)
  (import (chezscheme) (nom base))

  (define (try-load-curl!)
    (let loop ([names
                '("libcurl.so.4"
                  "libcurl.so"
                  "libcurl.dylib"
                  "libcurl.4.dylib"
                  "libcurl.dll")])
      (cond
       [(null? names) #f]
       [else
        (guard [condition (else (loop (cdr names)))]
          (load-shared-object (car names))
          (car names))])))

  (define curl-library (try-load-curl!))

  (define curl-global-init
    (and curl-library
         (foreign-procedure "curl_global_init" (long) int)))
  (define curl-easy-init
    (and curl-library
         (foreign-procedure "curl_easy_init" () void*)))
  (define curl-easy-cleanup
    (and curl-library
         (foreign-procedure "curl_easy_cleanup" (void*) void)))
  (define curl-easy-perform
    (and curl-library
         (foreign-procedure "curl_easy_perform" (void*) int)))
  (define curl-easy-strerror
    (and curl-library
         (foreign-procedure "curl_easy_strerror" (int) string)))
  (define curl-easy-setopt-long
    (and curl-library
         (foreign-procedure "curl_easy_setopt" (void* int long) int)))
  (define curl-easy-setopt-string
    (and curl-library
         (foreign-procedure "curl_easy_setopt" (void* int string) int)))
  (define curl-easy-setopt-pointer
    (and curl-library
         (foreign-procedure "curl_easy_setopt" (void* int void*) int)))
  (define curl-easy-getinfo-long
    (and curl-library
         (foreign-procedure "curl_easy_getinfo" (void* int void*) int)))
  (define curl-slist-append
    (and curl-library
         (foreign-procedure "curl_slist_append" (void* string) void*)))
  (define curl-slist-free-all
    (and curl-library
         (foreign-procedure "curl_slist_free_all" (void*) void)))

  (define CURL-GLOBAL-DEFAULT 3)
  (define CURLOPT-WRITEDATA 10001)
  (define CURLOPT-URL 10002)
  (define CURLOPT-POST 47)
  (define CURLOPT-POSTFIELDS 10015)
  (define CURLOPT-USERAGENT 10018)
  (define CURLOPT-HTTPHEADER 10023)
  (define CURLOPT-NOPROGRESS 43)
  (define CURLOPT-NOSIGNAL 99)
  (define CURLOPT-TIMEOUT-MS 155)
  (define CURLOPT-CONNECTTIMEOUT-MS 156)
  (define CURLOPT-FOLLOWLOCATION 52)
  (define CURLOPT-MAXREDIRS 68)
  (define CURLOPT-SSL-VERIFYPEER 64)
  (define CURLOPT-SSL-VERIFYHOST 81)
  (define CURLOPT-PROXY 10004)
  (define CURLOPT-POSTFIELDSIZE-LARGE 30120)
  (define CURLOPT-WRITEFUNCTION 20011)
  (define CURLOPT-XFERINFODATA 10057)
  (define CURLOPT-XFERINFOFUNCTION 20219)
  (define CURLINFO-RESPONSE-CODE #x200002)
  ;; CURLINFO_OFF_T (0x600000) + 57. Available since libcurl 7.66; older
  ;; libraries answer with an error code, which is read as "no header".
  ;; Get this number wrong and the failure is silent and expensive: +52 is
  ;; CURLINFO_CONNECT_TIME_T, a large microsecond count that reads as a
  ;; perfectly plausible number of seconds to wait.
  (define CURLINFO-RETRY-AFTER #x600039)
  (define CURLE-OK 0)

  (define curl-initialized?
    (and curl-library
         (= (curl-global-init CURL-GLOBAL-DEFAULT) CURLE-OK)))

  (define (http-available?)
    (and curl-initialized? #t))

  ;; RETRY-AFTER-MS is what the endpoint asked us to wait, in milliseconds,
  ;; or #f when it did not ask. libcurl parses the header itself -- both the
  ;; delta-seconds form and the HTTP-date form -- and reports 0 when the
  ;; header is absent or unparseable, which is why absent is #f here and not
  ;; zero: "wait no time" and "said nothing" must not read the same to a
  ;; backoff policy.
  (define-record-type http-response
    (fields status body duration-ms retry-after-ms))

  (define-condition-type &http-cancelled &condition
    make-http-cancelled
    http-cancelled?)

  ;; A response over the configured bound, tagged so a caller can tell it from
  ;; a transport stumble. The distinction carries a billing consequence: the
  ;; POST that produced an oversized body completed and was paid for, and the
  ;; endpoint will produce the same body on every re-ask, so a retry policy
  ;; that cannot see the difference buys the same failure repeatedly.
  (define-condition-type &http-oversized &condition
    make-http-oversized
    http-oversized?)

  (define-record-type sink
    (fields maximum
            cancellation-check
            (mutable length)
            (mutable chunks)
            (mutable overflow?)
            (mutable cancelled?)))

  (define sink-lock (make-mutex))
  (define next-sink-id 1)
  (define sinks '())

  (define (with-sink-lock thunk)
    (dynamic-wind
        (lambda () (mutex-acquire sink-lock))
        thunk
        (lambda () (mutex-release sink-lock))))

  (define (register-sink! maximum cancellation-check)
    (with-sink-lock
     (lambda ()
       (let ([id next-sink-id]
             [value
              (make-sink
               maximum cancellation-check 0 '() #f #f)])
         (set! next-sink-id (+ next-sink-id 1))
         (set! sinks (cons (cons id value) sinks))
         (values id value)))))

  (define (remove-sink! id)
    (with-sink-lock
     (lambda ()
       (set! sinks
             (remp (lambda (entry) (= (car entry) id)) sinks)))))

  (define (lookup-sink id)
    (with-sink-lock
     (lambda ()
       (let ([entry (assv id sinks)])
         (and entry (cdr entry))))))

  (define (copy-foreign-bytes pointer count)
    (let ([bytes (make-bytevector count)])
      (do ([index 0 (+ index 1)])
          ((= index count) bytes)
        (bytevector-u8-set!
         bytes index (foreign-ref 'unsigned-8 pointer index)))))

  (define (write-callback pointer size members userdata)
    (let* ([count (* size members)]
           [id (foreign-ref 'integer-64 userdata 0)]
           [target (lookup-sink id)])
      (if (not target)
          0
          (let ([next (+ (sink-length target) count)])
            (if (> next (sink-maximum target))
                (begin
                  (sink-overflow?-set! target #t)
                  0)
                (begin
                  (sink-chunks-set!
                   target
                   (cons
                    (copy-foreign-bytes pointer count)
                    (sink-chunks target)))
                  (sink-length-set! target next)
                  count))))))

  (define write-callable
    (and curl-library
         (foreign-callable
          write-callback
          (void* size_t size_t void*)
          size_t)))

  (define write-callable-locked?
    (and write-callable
         (begin
           (lock-object write-callable)
           #t)))

  (define write-entry
    (and write-callable
         (foreign-callable-entry-point write-callable)))

  (define (progress-callback userdata download-total download-now
                             upload-total upload-now)
    (let* ([id (foreign-ref 'integer-64 userdata 0)]
           [target (lookup-sink id)]
           [cancel?
            (and
             target
             (guard
                 [condition (else #t)]
               ((sink-cancellation-check target))))])
      (if cancel?
          (begin
            (sink-cancelled?-set! target #t)
            1)
          0)))

  (define progress-callable
    (and curl-library
         (foreign-callable
          progress-callback
          (void* integer-64 integer-64 integer-64 integer-64)
          int)))

  (define progress-callable-locked?
    (and progress-callable
         (begin
           (lock-object progress-callable)
           #t)))

  (define progress-entry
    (and progress-callable
         (foreign-callable-entry-point progress-callable)))

  (define (bytevectors-append chunks)
    (let* ([ordered (reverse chunks)]
           [length
            (apply + 0 (map bytevector-length ordered))]
           [result (make-bytevector length)])
      (let loop ([rest ordered] [offset 0])
        (if (null? rest)
            result
            (let ([bytes (car rest)])
              (bytevector-copy!
               bytes 0 result offset (bytevector-length bytes))
              (loop
               (cdr rest)
               (+ offset (bytevector-length bytes))))))))

  (define (copy-to-foreign bytes)
    (let* ([length (bytevector-length bytes)]
           [pointer (foreign-alloc (max length 1))])
      (guard
          [condition
           (else
            (foreign-free pointer)
            (raise condition))]
        (do ([index 0 (+ index 1)])
            ((= index length) pointer)
          (foreign-set!
           'unsigned-8 pointer index (bytevector-u8-ref bytes index))))))

  (define (monotonic-ms)
    (let ([time (current-time 'time-monotonic)])
      (+ (* (time-second time) 1000)
         (quotient (time-nanosecond time) 1000000))))

  (define (check-option handle option code)
    (ensure 'http-post-json
            (= code CURLE-OK)
            "libcurl rejected an option"
            option
            code
            (curl-easy-strerror code)))

  (define (set-long! handle option value)
    (check-option
     handle option (curl-easy-setopt-long handle option value)))

  (define (set-string! handle option value)
    (check-option
     handle option (curl-easy-setopt-string handle option value)))

  (define (set-pointer! handle option value)
    (check-option
     handle option (curl-easy-setopt-pointer handle option value)))

  (define (valid-header-value? value)
    (and (string? value)
         (not
          (exists
           (lambda (character)
             (or (char=? character #\return)
                 (char=? character #\newline)
                 (char=? character #\nul)))
           (string->list value)))))

  (define (http-post-json url authorization body timeout-ms maximum
                          cancellation-check)
    (ensure 'http-post-json
            (http-available?)
            "libcurl is unavailable")
    (ensure 'http-post-json
            (and (string? url)
                 (or (string-prefix? "https://" url)
                     (string-prefix? "http://" url)))
            "expected an HTTP(S) URL"
            url)
    (ensure 'http-post-json
            (valid-header-value? authorization)
            "invalid authorization header")
    (ensure 'http-post-json
            (bytevector? body)
            "HTTP body must be bytes")
    (ensure 'http-post-json
            (and (integer? timeout-ms) (positive? timeout-ms))
            "invalid HTTP timeout"
            timeout-ms)
    (ensure 'http-post-json
            (and (integer? maximum) (positive? maximum))
            "invalid HTTP response bound"
            maximum)
    (ensure 'http-post-json
            (procedure? cancellation-check)
            "cancellation check must be a procedure")
    (let ([handle (curl-easy-init)])
      (ensure 'http-post-json
              (not (= handle 0))
              "libcurl could not allocate an easy handle")
      ;; Once curl hands us the handle, every subsequently acquired resource is
      ;; recorded in an outer ownership frame.  Setup happens in the body (not
      ;; dynamic-wind's before thunk), so a failure at any intermediate step
      ;; still runs the one idempotent cleanup path.
      (let ([sink-id #f]
            [target #f]
            [userdata 0]
            [request 0]
            [headers 0]
            [response-code 0]
            [retry-after 0]
            [start #f])
        (dynamic-wind
            (lambda () #f)
            (lambda ()
              (let-values
                  ([(new-sink-id new-target)
                    (register-sink! maximum cancellation-check)])
                (set! sink-id new-sink-id)
                (set! target new-target))
              (set! userdata
                    (foreign-alloc (foreign-sizeof 'integer-64)))
              (set! request (copy-to-foreign body))
              (set! response-code
                    (foreign-alloc (foreign-sizeof 'long)))
              ;; curl_off_t is 64-bit regardless of the platform's long.
              (set! retry-after
                    (foreign-alloc (foreign-sizeof 'integer-64)))
              (foreign-set! 'integer-64 retry-after 0 0)
              (set! start (monotonic-ms))
              (foreign-set! 'integer-64 userdata 0 sink-id)
              (foreign-set! 'long response-code 0 0)
              (let ([updated
                     (curl-slist-append
                      headers "Content-Type: application/json")])
                (ensure 'http-post-json
                        (not (= updated 0))
                        "libcurl could not allocate HTTP headers")
                (set! headers updated))
              (let ([updated
                     (curl-slist-append headers authorization)])
                (ensure 'http-post-json
                        (not (= updated 0))
                        "libcurl could not allocate HTTP headers")
                (set! headers updated))
              (set-string! handle CURLOPT-URL url)
              (set-string! handle CURLOPT-USERAGENT "nom/0.1")
              (set-long! handle CURLOPT-POST 1)
              (set-long! handle CURLOPT-NOSIGNAL 1)
              (set-long! handle CURLOPT-NOPROGRESS 0)
              ;; Transport posture is asserted, not inherited. Today's
              ;; posture equals libcurl's documented defaults, but the
              ;; defaults of a differently built libcurl are a build-time
              ;; decision outside this process: a distro or embedding
              ;; application can disable peer verification or enable
              ;; redirects, and the failure would be silent. VERIFYPEER/1
              ;; and VERIFYHOST/2 reject a wrong or self-signed peer;
              ;; FOLLOWLOCATION/0 keeps a provider redirect from being
              ;; followed with the Authorization header re-attached;
              ;; PROXY/"" refuses the ambient http_proxy/https_proxy
              ;; variables, which would otherwise route traffic carrying
              ;; `Authorization: Bearer` through a proxy chosen by whatever
              ;; environment nom itself was launched in.
              (set-long! handle CURLOPT-SSL-VERIFYPEER 1)
              (set-long! handle CURLOPT-SSL-VERIFYHOST 2)
              (set-long! handle CURLOPT-FOLLOWLOCATION 0)
              (set-long! handle CURLOPT-MAXREDIRS 0)
              (set-string! handle CURLOPT-PROXY "")
              (set-long! handle CURLOPT-TIMEOUT-MS timeout-ms)
              (set-long!
               handle CURLOPT-CONNECTTIMEOUT-MS (min timeout-ms 10000))
              (set-pointer! handle CURLOPT-POSTFIELDS request)
              (set-long!
               handle
               CURLOPT-POSTFIELDSIZE-LARGE
               (bytevector-length body))
              (set-pointer! handle CURLOPT-HTTPHEADER headers)
              (set-pointer! handle CURLOPT-WRITEFUNCTION write-entry)
              (set-pointer! handle CURLOPT-WRITEDATA userdata)
              (set-pointer!
               handle CURLOPT-XFERINFOFUNCTION progress-entry)
              (set-pointer!
               handle CURLOPT-XFERINFODATA userdata)
              (let ([code (curl-easy-perform handle)])
                (when (sink-cancelled? target)
                  (raise
                   (condition
                    (make-http-cancelled)
                    (make-message-condition
                     "HTTP transport cancelled"))))
                (when (sink-overflow? target)
                  (raise
                   (condition
                    (make-http-oversized)
                    (make-error)
                    (make-who-condition 'http-post-json)
                    (make-message-condition
                     "HTTP response exceeds configured bound")
                    (make-irritants-condition (list maximum)))))
                (ensure 'http-post-json
                        (= code CURLE-OK)
                        "HTTP transport failed"
                        code
                        (curl-easy-strerror code))
                (let ([info-code
                       (curl-easy-getinfo-long
                        handle CURLINFO-RESPONSE-CODE response-code)])
                  (ensure 'http-post-json
                          (= info-code CURLE-OK)
                          "could not read HTTP response code"
                          info-code)
                  (make-http-response
                   (foreign-ref 'long response-code 0)
                   (bytevectors-append (sink-chunks target))
                   (- (monotonic-ms) start)
                   ;; A getinfo failure is not an error here: the endpoint
                   ;; simply did not tell us when to come back, which is the
                   ;; same answer as an absent header.
                   (let ([info-code
                          (curl-easy-getinfo-long
                           handle CURLINFO-RETRY-AFTER retry-after)])
                     (and (= info-code CURLE-OK)
                          (let ([seconds
                                 (foreign-ref 'integer-64 retry-after 0)])
                            (and (> seconds 0) (* seconds 1000)))))))))
            (lambda ()
              (when sink-id (remove-sink! sink-id))
              (when (not (= headers 0))
                (curl-slist-free-all headers))
              (when (not (= response-code 0))
                (foreign-free response-code))
              (when (not (= retry-after 0))
                (foreign-free retry-after))
              (when (not (= request 0))
                (foreign-free request))
              (when (not (= userdata 0))
                (foreign-free userdata))
              (curl-easy-cleanup handle))))))
  )
