(in-package #:protobuf-backend-cl-protobufs/tests)

(deftest backend-class
  (ok (typep (protobuf-backend-cl-protobufs:make-cl-protobufs-backend)
             'protobuf-backend-cl-protobufs:cl-protobufs-backend)))

(deftest auto-selects-backend
  (ok (typep protobuf-protocol:*protobuf-backend*
             'protobuf-backend-cl-protobufs:cl-protobufs-backend)))

(deftest encode-decode-roundtrip
  (let* ((msg (google:make-string-value :value "hello"))
         (octets (protobuf-protocol:encode-to-octets msg))
         (back (protobuf-protocol:decode-octets octets 'google:string-value)))
    (ok (typep octets '(vector (unsigned-byte 8))))
    (ok (plusp (length octets)))
    (ok (equal "hello" (google:string-value.value back)))))

(deftest empty-message
  (let* ((msg (google:make-string-value))
         (octets (protobuf-protocol:encode-to-octets msg))
         (back (protobuf-protocol:decode-octets octets 'google:string-value)))
    (ok (zerop (length octets)))
    (ok (equal "" (or (google:string-value.value back) "")))))

(deftest serdes-octets
  ;; serdes 0.2.0 encode-to-octets UTF-8s the payload; use encode/decode
  ;; (octets) until 0.2.1 pass-through is published.
  (let* ((protobuf-protocol:*protobuf-message-class* 'google:string-value)
         (msg (google:make-string-value :value "serdes"))
         (octets (serdes-protocol:encode msg :format :protobuf))
         (back (serdes-protocol:decode octets :format :protobuf)))
    (ok (typep octets '(vector (unsigned-byte 8))))
    (ok (equal "serdes" (google:string-value.value back)))))

(deftest load-schema-rejects-proto
  (ok (signals (protobuf-protocol:load-schema #p"ping.proto")
               'protobuf-protocol:protobuf-schema-error))
  (ok (signals (protobuf-protocol:load-schema "foo.proto")
               'protobuf-protocol:protobuf-schema-error)))

(defun %ht (&rest kvs)
  (let ((h (make-hash-table :test 'equal)))
    (loop for (k v) on kvs by #'cddr
          do (setf (gethash k h) v))
    h))

(defun %json-equal (a b)
  (cond
    ((and (hash-table-p a) (hash-table-p b))
     (and (= (hash-table-count a) (hash-table-count b))
          (loop for k being the hash-keys of a using (hash-value av)
                always (%json-equal av (gethash k b)))))
    ((and (vectorp a) (not (stringp a)) (vectorp b) (not (stringp b)))
     (and (= (length a) (length b))
          (loop for x across a for y across b always (%json-equal x y))))
    (t (equal a b))))

(deftest wkt-scalars-roundtrip
  (ok (eq :null (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt :null))))
  (ok (null (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt nil))))
  (ok (eq t (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt t))))
  (ok (equal "hi" (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt "hi"))))
  (ok (eql 12 (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt 12))))
  (ok (= 1.5d0 (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt 1.5d0)))))

(deftest wkt-object-and-array-roundtrip
  (let* ((doc (%ht "type" "TEXT_MESSAGE_CONTENT"
                   "messageId" "m"
                   "delta" "hi"
                   "nested" (%ht "n" 1)
                   "tags" #("a" "b")))
         (back (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt doc))))
    (ok (%json-equal doc back))))

(deftest wkt-serdes-roundtrip
  (let* ((doc (%ht "type" "RUN_STARTED" "threadId" "t" "runId" "r"))
         (octets (serdes-protocol:encode doc :format :wkt))
         (back (serdes-protocol:decode octets :format :wkt)))
    (ok (typep octets '(vector (unsigned-byte 8))))
    (ok (%json-equal doc back))))

(deftest wkt-length-prefixed-stream
  (uiop:with-temporary-file (:pathname path :prefix "wkt-ld-")
    (with-open-file (out path :direction :output
                              :element-type '(unsigned-byte 8)
                              :if-exists :supersede)
      (let ((s (serdes-protocol:make-output-stream
                out :format :wkt :element-type '(unsigned-byte 8))))
        (serdes-protocol:stream-encode-value s (%ht "n" 1))
        (serdes-protocol:stream-encode-value s "xy")))
    (with-open-file (in path :direction :input :element-type '(unsigned-byte 8))
      (let ((s (serdes-protocol:make-input-stream
                in :format :wkt :element-type '(unsigned-byte 8))))
        (ok (eql 1 (gethash "n" (serdes-protocol:stream-decode-value s))))
        (ok (equal "xy" (serdes-protocol:stream-decode-value s)))
        (ok (eq :eof (serdes-protocol:stream-decode-value s)))))))

(deftest encode-to-stream-roundtrip
  (uiop:with-temporary-file (:pathname path :prefix "pb-live-")
    (let ((msg (google:make-string-value :value "file")))
      (with-open-file (out path :direction :output
                                :element-type '(unsigned-byte 8)
                                :if-exists :supersede)
        (protobuf-protocol:encode-message msg :stream out))
      (with-open-file (in path :direction :input :element-type '(unsigned-byte 8))
        (let ((back (protobuf-protocol:decode-message in 'google:string-value)))
          (ok (equal "file" (google:string-value.value back))))))))

;;; Octet ranges (grpc-backend-http2#12): messages decoded in place from one
;;; larger body, which may be adjustable with a fill pointer (an HTTP/2 body).

(defun %body-of (&rest messages)
  "MESSAGES' encodings back to back, each preceded by a 3-octet junk prefix,
   in an adjustable octet vector with a fill pointer. Returns (values body
   ranges)."
  (let ((body (make-array 8 :element-type '(unsigned-byte 8) :adjustable t :fill-pointer 0))
        (ranges '()))
    (dolist (m messages)
      (dotimes (i 3) (vector-push-extend #xff body))
      (let ((start (fill-pointer body)))
        (loop for b across (protobuf-protocol:encode-to-octets m)
              do (vector-push-extend b body))
        (push (cons start (fill-pointer body)) ranges)))
    (values body (nreverse ranges))))

(deftest decodes-octet-ranges
  (ok (protobuf-protocol:backend-decodes-octet-ranges-p protobuf-protocol:*protobuf-backend*)))

(deftest decode-range-from-adjustable-body
  (multiple-value-bind (body ranges)
      (%body-of (google:make-string-value :value "first")
                (google:make-string-value :value "second")
                (google:make-bytes-value :value (make-array 300 :element-type '(unsigned-byte 8)
                                                                :initial-element 7)))
    (ok (not (typep body 'simple-array)))
    (destructuring-bind ((s1 . e1) (s2 . e2) (s3 . e3)) ranges
      (ok (equal "first" (google:string-value.value
                          (protobuf-protocol:decode-octets body 'google:string-value
                                                           :start s1 :end e1))))
      (ok (equal "second" (google:string-value.value
                           (protobuf-protocol:decode-octets body 'google:string-value
                                                            :start s2 :end e2))))
      (let ((v (google:bytes-value.value
                (protobuf-protocol:decode-octets body 'google:bytes-value :start s3 :end e3))))
        (ok (= 300 (length v)))
        (ok (every (lambda (b) (= b 7)) v))))))

(deftest decode-whole-adjustable-vector
  ;; Before 0.3.0 a non-simple octet vector reached cl-protobufs, which declares
  ;; its buffer a SIMPLE-ARRAY.
  (let* ((octets (protobuf-protocol:encode-to-octets (google:make-string-value :value "adj")))
         (adj (make-array (length octets) :element-type '(unsigned-byte 8)
                                          :adjustable t :fill-pointer (length octets))))
    (replace adj octets)
    (ok (equal "adj" (google:string-value.value
                      (protobuf-protocol:decode-octets adj 'google:string-value))))))

(deftest decode-range-from-displaced-vector
  (multiple-value-bind (body ranges)
      (%body-of (google:make-string-value :value "a") (google:make-string-value :value "bee"))
    (let* ((base (coerce body '(simple-array (unsigned-byte 8) (*))))
           (shifted (make-array (- (length base) 2) :element-type '(unsigned-byte 8)
                                                    :displaced-to base
                                                    :displaced-index-offset 2))
           (r (second ranges)))
      (ok (equal "bee" (google:string-value.value
                        (protobuf-protocol:decode-octets shifted 'google:string-value
                                                         :start (- (car r) 2)
                                                         :end (- (cdr r) 2))))))))

(deftest decode-range-overrun-signals
  ;; BytesValue field 1 claims 3 octets from index 2, but the range ends at
  ;; 4: cl-protobufs signals before reading on into the next message.
  (let ((buf (make-array 10 :element-type '(unsigned-byte 8)
                            :initial-contents '(10 3 1 1 2 10 3 7 7 7))))
    (ok (signals (protobuf-protocol:decode-octets buf 'google:bytes-value :start 0 :end 4)
                 'protobuf-protocol:protobuf-decode-error))
    (ok (equalp #(1 1 2) (google:bytes-value.value
                          (protobuf-protocol:decode-octets buf 'google:bytes-value
                                                           :start 0 :end 5))))))

(deftest decode-oversized-field-signals
  ;; egao1980/protobuf-backend-cl-protobufs#9: a field claiming more octets
  ;; than the buffer holds signals instead of reading past the array.
  (flet ((buf (&rest octets)
           (make-array (length octets) :element-type '(unsigned-byte 8)
                                       :initial-contents octets)))
    ;; BytesValue claims 200 octets; 3 are present.
    (ok (signals (protobuf-protocol:decode-octets (buf 10 200 1 1 2) 'google:bytes-value)
                 'protobuf-protocol:protobuf-decode-error))
    ;; StringValue claims 5 octets; 2 are present.
    (ok (signals (protobuf-protocol:decode-octets (buf 10 5 97 98) 'google:string-value)
                 'protobuf-protocol:protobuf-decode-error))
    ;; Int64Value with a truncated varint.
    (ok (signals (protobuf-protocol:decode-octets (buf 8 #x80 #x80) 'google:int64-value)
                 'protobuf-protocol:protobuf-decode-error))
    ;; DoubleValue with 3 of its 8 octets.
    (ok (signals (protobuf-protocol:decode-octets (buf 9 1 2 3) 'google:double-value)
                 'protobuf-protocol:protobuf-decode-error))
    ;; The same truncation from an adjustable body, as an HTTP/2 body is.
    (let ((adj (make-array 5 :element-type '(unsigned-byte 8)
                             :adjustable t :fill-pointer 5
                             :initial-contents '(10 200 1 1 2))))
      (ok (signals (protobuf-protocol:decode-octets adj 'google:bytes-value)
                   'protobuf-protocol:protobuf-decode-error)))
    ;; The error names the cause.
    (let ((c (handler-case
                 (protobuf-protocol:decode-octets (buf 10 200 1 1 2) 'google:bytes-value)
               (protobuf-protocol:protobuf-decode-error (e) e))))
      (ok (search "Truncated" (protobuf-protocol:protobuf-error-message c))))))

;;; #17: the wrapped conditions keep the original as cause.
(deftest error-wrappers-keep-cause
  (flet ((cause (thunk)
           (handler-case (progn (funcall thunk) :none)
             (protobuf-protocol:protobuf-error (e) (protobuf-protocol:protobuf-error-cause e)))))
    (ok (typep (cause (lambda ()
                        (protobuf-protocol:decode-octets
                         (make-array 3 :element-type '(unsigned-byte 8)
                                       :initial-contents '(10 200 1))
                         'google:bytes-value)))
               'cl-protobufs:decode-error)
        "decode")
    (ok (typep (cause (lambda ()
                        (protobuf-protocol:decode-message
                         (make-string-input-stream "x") 'google:bytes-value)))
               'error)
        "decode, other error")
    (ok (typep (cause (lambda () (protobuf-protocol:encode-message 42))) 'error)
        "encode")
    (ok (typep (cause (lambda ()
                        (protobuf-protocol:load-schema
                         (asdf:system-relative-pathname "protobuf-backend-cl-protobufs"
                                                        "tests/fixtures/no-such-file.lisp"))))
               'error)
        "load-schema")))
