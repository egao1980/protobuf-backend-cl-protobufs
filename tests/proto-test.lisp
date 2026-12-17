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
  "Load the fixtures; a reload of an unchanged schema takes CONTINUE."
  (let ((protobuf-protocol:*protobuf-backend* (protobuf-backend-cl-protobufs:make-cl-protobufs-backend)))
    (handler-bind ((protobuf-protocol:protobuf-schema-error
                     (lambda (e)
                       (declare (ignore e))
                       (let ((r (find-restart 'continue))) (when r (invoke-restart r))))))
      (mapcar (lambda (name) (protobuf-protocol:load-schema (merge-pathnames name *proto-dir*)))
              '("wire.proto" "legacy.proto" "ext.proto")))))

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
  (destructuring-bind (wire legacy ext) (%load-protos)
    (ok (equal '("TAG" "SCALARS" "DOC" "DOC.LINE") (mapcar #'symbol-name wire))
        "imports first, nested types included")
    (ok (equal '("CL-PROTOBUFS.COMMON" "CL-PROTOBUFS.WIRE.V1" "CL-PROTOBUFS.WIRE.V1" "CL-PROTOBUFS.WIRE.V1")
               (mapcar (lambda (s) (package-name (symbol-package s))) wire)))
    (ok (equal '("ORDER" "ORDER.EXTRA") (mapcar #'symbol-name legacy)))
    (ok (equal '("ORDER" "ORDER.EXTRA" "PROMO" "PICK") (mapcar #'symbol-name ext))
        "ext.proto: its import, then its messages")))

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

(deftest proto2-oneof-default
  (%load-protos)
  (let* ((desc (cl-protobufs:find-message-descriptor (%s "CL-PROTOBUFS.EXT" "PICK")))
         (oneof (first (cl-protobufs:proto-oneofs desc)))
         (level (find "level" (cl-protobufs:oneof-descriptor-fields oneof)
                      :key #'cl-protobufs:proto-name :test #'string=)))
    (ok level "oneof member with [default = 7] loads")
    (ok (eql 7 (cl-protobufs:proto-default level)) "its cl-protobufs default is 7")))

(defun %order-ext ()
  (let* ((e "CL-PROTOBUFS.EXT")
         (o (%make "CL-PROTOBUFS.LEGACY" "ORDER" :id 5)))
    (cl-protobufs:set-extension o (%s e "COUPON") "SAVE")
    (cl-protobufs:set-extension o (%s e "TAGS") '(1 2 300))
    (cl-protobufs:set-extension o (%s e "TIER") :tier-basic)
    (cl-protobufs:set-extension o (%s e "PROMO") (%make e "PROMO" :pct 10))
    o))

(deftest extensions-match-python
  (%load-protos)
  (let* ((e "CL-PROTOBUFS.EXT")
         (ours (%order-ext))
         (decoded (protobuf-protocol:decode-message (%unhex (%golden-wire "order-ext"))
                                                    (%s "CL-PROTOBUFS.LEGACY" "ORDER"))))
    (testing "Python's bytes decode to the same extension values"
      (ok (equal "SAVE" (cl-protobufs:get-extension decoded (%s e "COUPON"))))
      (ok (equal '(1 2 300) (cl-protobufs:get-extension decoded (%s e "TAGS"))))
      (ok (eq :tier-basic (cl-protobufs:get-extension decoded (%s e "TIER"))))
      (ok (eql 10 (funcall (%s e "PROMO.PCT") (cl-protobufs:get-extension decoded (%s e "PROMO")))))
      (ok (cl-protobufs:has-extension decoded (%s e "PROMO")))
      (ok (not (cl-protobufs:has-extension decoded (%s e "RATE")))))
    (ok (equal (%hex (protobuf-protocol:encode-message decoded))
               (%hex (protobuf-protocol:encode-message ours)))
        "and encode back to our bytes (Python orders extensions differently)")
    (testing "extension defaults"
      (let ((o (%make "CL-PROTOBUFS.LEGACY" "ORDER" :id 1)))
        (ok (eq :tier-gold (cl-protobufs:get-extension o (%s e "TIER"))))
        (ok (eql 0.5d0 (cl-protobufs:get-extension o (%s e "RATE"))))))))

(deftest service-descriptor
  (%load-protos)
  (let* ((e "CL-PROTOBUFS.EXT")
         (svc (cl-protobufs:find-service-descriptor (%s e "SHOP")))
         (methods (and svc (cl-protobufs:proto-methods svc))))
    (ok svc)
    (ok (equal "Shop" (cl-protobufs:proto-name svc)))
    (ok (equal '("Buy" "Watch" "Upload") (mapcar #'cl-protobufs:proto-name methods)))
    (ok (equal (list (%s "CL-PROTOBUFS.LEGACY" "ORDER") (%s e "PROMO") (%s e "PROMO"))
               (mapcar #'cl-protobufs:proto-input-type methods)))
    (ok (equal (list (%s e "PROMO") (%s "CL-PROTOBUFS.LEGACY" "ORDER") (%s e "PROMO"))
               (mapcar #'cl-protobufs:proto-output-type methods)))
    (ok (equal '("legacy.Order" "ext.Promo" "ext.Promo") (mapcar #'cl-protobufs:proto-input-name methods)))
    (ok (equal '(nil nil t) (mapcar #'cl-protobufs:proto-input-streaming-p methods)) "client streaming")
    (ok (equal '(nil t nil) (mapcar #'cl-protobufs:proto-output-streaming-p methods)) "server streaming")
    (ok (eq t (cl-protobufs:find-option (second methods) "deprecated")))
    (ok (eq :no-side-effects (cl-protobufs:find-option (third methods) "idempotency_level")))
    (ok (fboundp (%s "CL-PROTOBUFS.EXT-RPC" "CALL-BUY")) "client stub")))

(deftest load-proto-errors
  (let ((protobuf-protocol:*protobuf-backend* (protobuf-backend-cl-protobufs:make-cl-protobufs-backend)))
    (let ((c (handler-case (protobuf-protocol:load-schema "syntax = \"proto3\"; message Bad { int32 x = ; }")
               (protobuf-protocol:protobuf-schema-error (e) e))))
      (ok (typep c 'protobuf-protocol:protobuf-schema-error))
      (ok (typep (protobuf-protocol:protobuf-error-cause c) 'schema-protocol-proto:proto-schema-error)))))

;;; #17: a .proto defines messages only in Lisp packages the backend made, or
;;; that the caller names in *DEFINE-INTO-PACKAGES*.
(defun %fresh-proto-package ()
  "A proto package name whose Lisp package does not exist yet."
  (loop for name = (format nil "zzforeign.p~36r" (random (expt 36 8)))
        unless (find-package (format nil "CL-PROTOBUFS.~:@(~a~)" name))
          return name))

(defun %probe-proto (proto-package)
  (format nil "syntax = \"proto3\"; package ~a; message ZzProbe { int32 a = 1; }"
          proto-package))

(deftest load-proto-refuses-foreign-package
  (let* ((protobuf-protocol:*protobuf-backend* (protobuf-backend-cl-protobufs:make-cl-protobufs-backend))
         (proto (%fresh-proto-package))
         (lisp-name (format nil "CL-PROTOBUFS.~:@(~a~)" proto))
         (foreign (make-package lisp-name :use '())))
    (unwind-protect
         (progn
           (ok (signals (protobuf-protocol:load-schema (%probe-proto proto))
                        'protobuf-protocol:protobuf-schema-error)
               "existing package the backend did not make")
           (ok (null (find-symbol "ZZ-PROBE" foreign)) "nothing interned there")
           ;; cl-protobufs' own package: proto package "implementation".
           (ok (signals (protobuf-protocol:load-schema (%probe-proto "implementation"))
                        'protobuf-protocol:protobuf-schema-error))
           (ok (null (find-symbol "ZZ-PROBE" "CL-PROTOBUFS.IMPLEMENTATION")))
           (let* ((protobuf-backend-cl-protobufs:*define-into-packages* (list lisp-name))
                  (defined (protobuf-protocol:load-schema (%probe-proto proto))))
             (ok (equal (list (find-symbol "ZZ-PROBE" foreign)) defined)
                 "named by the caller")))
      (delete-package foreign)))
  (let* ((protobuf-protocol:*protobuf-backend* (protobuf-backend-cl-protobufs:make-cl-protobufs-backend))
         (proto (%fresh-proto-package))
         (lisp-name (format nil "CL-PROTOBUFS.~:@(~a~)" proto)))
    (unwind-protect
         (progn
           (ok (= 1 (length (protobuf-protocol:load-schema (%probe-proto proto))))
               "a new package")
           (ok (= 1 (length (handler-bind ((error (lambda (e)
                                                    (declare (ignore e))
                                                    (let ((r (find-restart 'continue)))
                                                      (when r (invoke-restart r))))))
                              (protobuf-protocol:load-schema (%probe-proto proto)))))
               "its own package again"))
      (when (find-package lisp-name) (delete-package lisp-name)))))
