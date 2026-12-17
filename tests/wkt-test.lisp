(in-package #:protobuf-backend-cl-protobufs/tests)

;;; google.protobuf.Value against protobuf-java (protobuf-backend-cl-protobufs#15):
;;; NIL is false, :NULL is NullValue, as json-protocol maps JSON.

(defun %hex-octets (hex)
  (let ((out (make-array (floor (length hex) 2) :element-type '(unsigned-byte 8))))
    (dotimes (i (length out) out)
      (setf (aref out i) (parse-integer hex :start (* 2 i) :end (+ 2 (* 2 i)) :radix 16)))))

(defun %octets-hex (octets)
  (format nil "~(~{~2,'0x~}~)" (coerce octets 'list)))

(defun %wkt-vectors ()
  "tests/fixtures/ref/wkt.sexp: (name hex lisp), made by GenWkt.java."
  (with-open-file (in (asdf:system-relative-pathname "protobuf-backend-cl-protobufs"
                                                     "tests/fixtures/ref/wkt.sexp"))
    (with-standard-io-syntax
      (let ((*read-eval* nil) (*read-default-float-format* 'double-float))
        (read in)))))

(defun %from-sexp (x)
  "(:struct (k . v) …) → hash-table, (:list v …) → vector."
  (cond ((and (consp x) (eq (car x) :struct))
         (let ((h (make-hash-table :test 'equal)))
           (loop for (k . v) in (cdr x) do (setf (gethash k h) (%from-sexp v)))
           h))
        ((and (consp x) (eq (car x) :list)) (map 'vector #'%from-sexp (cdr x)))
        (t x)))

(defun %same-json (a b)
  (cond ((and (hash-table-p a) (hash-table-p b))
         (and (= (hash-table-count a) (hash-table-count b))
              (loop for k being the hash-keys of a using (hash-value v)
                    always (multiple-value-bind (w found) (gethash k b)
                             (and found (%same-json v w))))))
        ((and (vectorp a) (vectorp b) (not (stringp a)) (not (stringp b)))
         (and (= (length a) (length b)) (every #'%same-json a b)))
        ((and (numberp a) (numberp b)) (= a b))
        (t (equal a b))))

(deftest wkt-false-is-not-null
  (testing "NIL → bool_value false, :null → NullValue, T → true"
    (ok (equal "2000" (%octets-hex (protobuf-protocol:encode-wkt nil))))
    (ok (equal "0800" (%octets-hex (protobuf-protocol:encode-wkt :null))))
    (ok (equal "2001" (%octets-hex (protobuf-protocol:encode-wkt t))))
    (ok (null (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt nil))))
    (ok (eq :null (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt :null))))
    (ok (eq t (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt t)))))
  (testing "a struct holding all three"
    (let ((doc (make-hash-table :test 'equal)))
      (setf (gethash "ok" doc) nil (gethash "n" doc) :null (gethash "t" doc) t)
      (let ((back (protobuf-protocol:decode-wkt (protobuf-protocol:encode-wkt doc))))
        (ok (equal '(nil t) (multiple-value-list (gethash "ok" back))))
        (ok (eq :null (gethash "n" back)))
        (ok (eq t (gethash "t" back))))))
  (testing "serdes :wkt"
    (ok (null (serdes-protocol:decode (serdes-protocol:encode nil :format :wkt) :format :wkt)))))

(deftest wkt-matches-protobuf-java
  ;; decode protobuf-java's bytes; encode and compare bytes (structs: one key,
  ;; or round trip, since hash-table order is not protobuf-java's sorted order)
  (let* ((vectors (%wkt-vectors))
         (agree
           (loop for (name hex lisp) in vectors
                 for expected = (%from-sexp lisp)
                 for decoded = (protobuf-protocol:decode-wkt (%hex-octets hex))
                 for encoded = (protobuf-protocol:encode-wkt expected)
                 count (and (%same-json expected decoded)
                            (if (hash-table-p expected)
                                (%same-json expected (protobuf-protocol:decode-wkt encoded))
                                (equal hex (%octets-hex encoded)))))))
    (ok (= agree (length vectors))
        (format nil "~d of ~d Value vectors agree with protobuf-java" agree (length vectors)))))

(deftest no-internals-of-other-systems
  ;; Public interface only: no PKG::NAME for a package of another system.
  (let ((own (list (find-package '#:protobuf-backend-cl-protobufs)
                   (find-package '#:protobuf-backend-cl-protobufs/tests)))
        (hits '()))
    (dolist (file (append (directory (asdf:system-relative-pathname "protobuf-backend-cl-protobufs" "src/*.lisp"))
                          (directory (asdf:system-relative-pathname "protobuf-backend-cl-protobufs" "tests/*.lisp"))))
      (with-open-file (in file)
        (loop for line = (read-line in nil) while line
              for code = (subseq line 0 (or (position #\; line) (length line)))
              do (loop for pos = (search "::" code) then (search "::" code :start2 (+ pos 2))
                       while pos
                       do (let* ((start (or (position-if-not
                                             (lambda (c) (or (alphanumericp c) (find c "-./%*+")))
                                             code :end pos :from-end t)
                                            -1))
                                 (name (subseq code (1+ start) pos))
                                 (package (and (plusp (length name)) (find-package (string-upcase name)))))
                            (when (and package (not (member package own)))
                              (push (format nil "~a: ~a" (file-namestring file) (string-trim " " line))
                                    hits)))))))
    (ok (null hits) (format nil "~{~a~^; ~}" hits))))
