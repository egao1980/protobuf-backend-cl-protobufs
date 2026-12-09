(in-package #:protobuf-backend-cl-protobufs/tests)

;;; .proto → cl-protobufs messages (load-schema, no protoc), checked against
;;; Python protobuf: tests/fixtures/wire.golden.sexp holds its bytes
;;; (tools/wire_golden.py). cl-protobufs writes oneof members after the other
;;; fields; Python writes field-number order. Both are valid wire, so messages
;;; with a oneof are compared after decoding, the rest byte for byte.

(defparameter *proto-dir*
  (asdf:system-relative-pathname "protobuf-backend-cl-protobufs" "tests/fixtures/"))

(defun %golden-wire (name)
  (with-open-file (s (merge-pathnames "wire.golden.sexp" *proto-dir*))
    (let ((*read-eval* nil))
      (second (assoc name (read s) :test #'string=)))))

(defun %hex (octets) (format nil "~(~{~2,'0x~}~)" (coerce octets 'list)))

(defun %unhex (s)
  (let ((v (make-array (/ (length s) 2) :element-type '(unsigned-byte 8))))
    (dotimes (i (length v) v)
      (setf (aref v i) (parse-integer s :start (* 2 i) :end (+ 2 (* 2 i)) :radix 16)))))

(defun %load-protos ()
  "Load both fixtures; a reload of an unchanged schema takes CONTINUE."
  (let ((protobuf-protocol:*protobuf-backend* (protobuf-backend-cl-protobufs:make-cl-protobufs-backend)))
    (handler-bind ((protobuf-protocol:protobuf-schema-error
                     (lambda (e)
                       (declare (ignore e))
                       (let ((r (find-restart 'continue))) (when r (invoke-restart r))))))
      (list (protobuf-protocol:load-schema (merge-pathnames "wire.proto" *proto-dir*))
            (protobuf-protocol:load-schema (merge-pathnames "legacy.proto" *proto-dir*))))))

(defun %s (package name)
  (or (find-symbol name package) (error "no ~a in ~a" name package)))

(defun %make (package type &rest args)
  (apply (%s package (format nil "MAKE-~a" type)) args))

(defun %put (package accessor value key message)
  (funcall (fdefinition (list 'setf (%s package accessor))) value key message))

(defun %scalars ()
  (%make "CL-PROTOBUFS.WIRE.V1" "SCALARS"
         :d 1.5d0 :f 0.25f0 :i32 -7 :i64 (- (expt 2 40)) :u32 4000000000 :u64 (+ (expt 2 63) 5)
         :s32 -100 :s64 (- (expt 2 50)) :fx32 #xDEADBEEF :fx64 (+ (expt 2 60) 3)
         :sfx32 -12345 :sfx64 (- (expt 2 45)) :b t
         :s (coerce (list #\h (code-char #xE9) #\l #\l #\o #\Space (code-char #x2713)) 'string)
         :raw (make-array 3 :element-type '(unsigned-byte 8) :initial-contents '(0 1 255))))

(defun %doc ()
  (let* ((p "CL-PROTOBUFS.WIRE.V1")
         (d (%make p "DOC" :title "doc" :deltas '(1 -1 300 -70000) :weights '(0.5d0 2d0)
                           :kind :kind-b :kinds '(:kind-a :kind-b)
                           :lines (list (%make p "DOC.LINE" :sku "a" :qty 2)
                                        (%make p "DOC.LINE" :sku "b" :qty 0))
                           :code 99 :maybe 0
                           :at (cl-protobufs.google.protobuf:make-timestamp :seconds 1700000000 :nanos 5)
                           :tag (%make "CL-PROTOBUFS.COMMON" "TAG" :key "k")
                           :scalars (%scalars))))
    (%put p "DOC.COUNTS-GETHASH" -3 "x" d)
    (%put p "DOC.BY-ID-GETHASH" (%make p "DOC.LINE" :sku "z" :qty 1) 7 d)
    d))

(defun %order ()
  (%make "CL-PROTOBUFS.LEGACY" "ORDER" :id 5 :codes '(1 2 3) :packed-codes '(1 2 3)
                                     :status :status-open
                                     :extra (%make "CL-PROTOBUFS.LEGACY" "ORDER.EXTRA" :gift t)))

(deftest load-proto-defines-messages
  (destructuring-bind (wire legacy) (%load-protos)
    (ok (equal '("TAG" "SCALARS" "DOC" "DOC.LINE") (mapcar #'symbol-name wire))
        "imports first, nested types included")
    (ok (equal '("CL-PROTOBUFS.COMMON" "CL-PROTOBUFS.WIRE.V1" "CL-PROTOBUFS.WIRE.V1" "CL-PROTOBUFS.WIRE.V1")
               (mapcar (lambda (s) (package-name (symbol-package s))) wire)))
    (ok (equal '("ORDER" "ORDER.EXTRA") (mapcar #'symbol-name legacy)))))

(deftest wire-matches-python
  (%load-protos)
  (ok (equal (%golden-wire "scalars") (%hex (protobuf-protocol:encode-message (%scalars))))
      "every scalar type, byte for byte")
  (ok (equal (%golden-wire "order") (%hex (protobuf-protocol:encode-message (%order))))
      "proto2: required, unpacked + packed repeated, enum, group")
  (ok (equal (%golden-wire "empty-doc") (%hex (protobuf-protocol:encode-message (%make "CL-PROTOBUFS.WIRE.V1" "DOC")))))
  (testing "Doc (nested, packed, maps, oneof, Timestamp, proto3 optional, import)"
    (let ((decoded (protobuf-protocol:decode-message (%unhex (%golden-wire "doc"))
                                                     (%s "CL-PROTOBUFS.WIRE.V1" "DOC"))))
      (ok (cl-protobufs:proto-equal decoded (%doc)) "Python's bytes decode to our message")
      (ok (equal (%hex (protobuf-protocol:encode-message decoded))
                 (%hex (protobuf-protocol:encode-message (%doc))))
          "and encode back to our bytes"))))

(deftest proto2-defaults
  (%load-protos)
  (let ((o (%make "CL-PROTOBUFS.LEGACY" "ORDER")))
    (ok (equal "n/a" (funcall (%s "CL-PROTOBUFS.LEGACY" "ORDER.NOTE") o)))
    (ok (eql 1.5d0 (funcall (%s "CL-PROTOBUFS.LEGACY" "ORDER.PRICE") o)))
    (ok (eq :status-shipped (funcall (%s "CL-PROTOBUFS.LEGACY" "ORDER.STATUS") o)))))

(deftest load-proto-errors
  (let ((protobuf-protocol:*protobuf-backend* (protobuf-backend-cl-protobufs:make-cl-protobufs-backend)))
    (let ((c (handler-case (protobuf-protocol:load-schema "syntax = \"proto3\"; message Bad { int32 x = ; }")
               (protobuf-protocol:protobuf-schema-error (e) e))))
      (ok (typep c 'protobuf-protocol:protobuf-schema-error))
      (ok (typep (protobuf-protocol:protobuf-error-cause c) 'schema-protocol-proto:proto-schema-error)))))
