(in-package #:protobuf-backend-cl-protobufs)

;;; .proto files parsed by schema-protocol-proto → cl-protobufs messages.
;;; We build the forms cl-protobufs' protoc plugin generates (define-schema,
;;; define-enum, define-message, define-map, define-oneof, define-extend,
;;; define-service) from the :proto annotations, and evaluate them. Packages
;;; follow the plugin: proto package geo.v1 → CL-PROTOBUFS.GEO.V1, message
;;; Place.LatLng → PLACE.LAT-LNG, field lat_e7 → LAT-E7, enum value
;;; COLOR_RED → :COLOR-RED.

(defun %pi (name)
  (or (find-symbol name '#:cl-protobufs.implementation)
      (error 'protobuf-protocol:protobuf-schema-error
             :message (format nil "cl-protobufs has no ~a" name))))

(defun %lisp-package-name (proto-package file)
  (format nil "CL-PROTOBUFS.~a"
          (if (and proto-package (plusp (length proto-package)))
              (string-upcase proto-package)
              (string-upcase (substitute #\- #\_ (pathname-name (pathname (or file "proto"))))))))

(defvar *define-into-packages* nil
  "Lisp packages a .proto may define messages in although this backend did
not make them: a list of package designators, or T for any (0.6.0, #17).
Default NIL: only packages the backend made. A .proto names its Lisp package
through its proto package, so without this check a schema from outside
could redefine symbols in an existing package (CL-PROTOBUFS.IMPLEMENTATION
for `package implementation;`).")

(defvar *made-packages* (make-hash-table :test 'eq)
  "The Lisp packages this backend made (keys).")

(defun %ensure-lisp-package (proto-package file)
  (let ((name (%lisp-package-name proto-package file)))
    (or (find-package name)
        (let ((package (make-package name :use '())))
          (setf (gethash package *made-packages*) t)
          package))))

(defun %target-package (proto-package file)
  "The Lisp package FILE's messages are defined in: one the backend made
(made now if missing), or one *DEFINE-INTO-PACKAGES* names. Any other
existing package signals PROTOBUF-SCHEMA-ERROR."
  (let* ((name (%lisp-package-name proto-package file))
         (existing (find-package name)))
    (cond ((null existing) (%ensure-lisp-package proto-package file))
          ((or (gethash existing *made-packages*)
               (eq *define-into-packages* t)
               (member existing *define-into-packages*
                       :key (lambda (designator) (find-package designator))))
           existing)
          (t (error 'protobuf-protocol:protobuf-schema-error
                    :message (format nil "~a: Lisp package ~a exists and was not made by ~
                                         this backend; name it in ~
                                         *define-into-packages* to define into it"
                                     file name))))))

(defun %type-home (full)
  "Proto package and file of type FULL (message, enum or well-known)."
  (let ((thing (schema-protocol-proto:find-proto-class full)))
    (cond
      ((and thing (symbolp thing))
       (let ((info (schema-protocol-proto:proto-enum-info thing)))
         (values (getf info :package) (getf info :file))))
      (thing
       (values (schema-protocol:schema-annotation thing :proto :package)
               (schema-protocol:schema-annotation thing :proto :file)))
      (t
       ;; registered custom / well-known type: package = all but the last part
       (let ((dot (position #\. full :from-end t)))
         (values (and dot (subseq full 0 dot)) nil))))))

(defun %type-symbol (full)
  "cl-protobufs symbol for message / enum FULL."
  (multiple-value-bind (pkg file) (%type-home full)
    (intern (schema-protocol-proto:proto-lisp-name
             (if (and pkg (plusp (length pkg)))
                 (subseq full (1+ (length pkg)))
                 full))
            (%ensure-lisp-package pkg file))))

(defun %scalar-type (scalar)
  "cl-protobufs type for proto SCALAR (its plugin: double → double-float,
float → float, bool → boolean, string, bytes → byte-vector, rest by name)."
  (cond
    ((string= scalar "double") 'double-float)
    ((string= scalar "float") 'float)
    ((string= scalar "bool") 'boolean)
    ((string= scalar "string") 'string)
    ((string= scalar "bytes") 'cl-protobufs:byte-vector)
    (t (or (find-symbol (string-upcase scalar) '#:cl-protobufs)
           (error 'protobuf-protocol:protobuf-schema-error
                  :message (format nil "unknown scalar ~s" scalar))))))

(defun %option (f name)
  (cdr (assoc name (getf f :options) :test #'string=)))

(defun %enum-default (full default)
  "Keyword for enum FULL's DEFAULT option, or its first value (as the plugin does)."
  (let* ((sym (schema-protocol-proto:find-proto-class full))
         (name (cond ((and (consp default) (eq (first default) :ident)) (second default))
                     ((stringp default) default)
                     (t (first (first (getf (schema-protocol-proto:proto-enum-info sym) :values)))))))
    (schema-protocol:enum-canonical sym name)))

(defun %option-default (f)
  "Value of proto2 [default = …] in facts F as cl-protobufs wants it, or NIL.
Taken from the option itself (oneof member and extension slots have no
initfunction), converted as schema-protocol-proto does for slot initforms."
  (let ((default (%option f "default")))
    (when default
      (let ((value (schema-protocol-proto:proto-default-value default f)))
        (if (equal (getf f :scalar) "float") (coerce value 'single-float) value)))))

(defun %field-spec (name f syntax default)
  "Field spec for NAME (a symbol) from proto facts F; DEFAULT is the
proto2 default value, if any."
  (let* ((label (getf f :label))
         (json (or (%option f "json_name") (schema-protocol-proto:proto-json-name (getf f :name))))
         (kind (cond ((getf f :group) :group)
                     ((or (getf f :message) (getf f :well-known)) :message)
                     ((getf f :enum) :enum)
                     (t :scalar)))
         (type (case kind
                 ((:group :message) (%type-symbol (or (getf f :message) (getf f :well-known))))
                 (:enum (%type-symbol (getf f :enum)))
                 (t (%scalar-type (getf f :scalar)))))
         (presence (cond ((eq label :repeated) :implicit)
                         ((or (getf f :oneof) (member kind '(:message :group))
                              (member label '(:optional :required))
                              (equal syntax "proto2"))
                          :explicit)
                         (t :implicit))))
    `(,name :index ,(getf f :number) :type ,type :kind ,kind
      :label ,(case label (:repeated '(:repeated :list)) (:required '(:required)) (t '(:optional)))
      :field-presence ,presence :json-name ,json
      ,@(when (getf f :packed) '(:packed t))
      ,@(cond ((and (eq kind :enum) (not (eq label :repeated)))
               `(:default ,(%enum-default (getf f :enum) (%option f "default"))))
              ((and (eq kind :scalar) (%option f "default"))
               `(:default ,default))))))

(defun %slot-spec (slot f syntax package)
  (%field-spec (intern (symbol-name (closer-mop:slot-definition-name slot)) package) f syntax
               (%option-default f)))

(defun %map-spec (slot f package)
  (let* ((m (getf f :map))
         (value (getf m :value))
         (scalar (schema-protocol-proto:scalar-info value))
         (target (and (not scalar) (schema-protocol-proto:find-proto-class value)))
         (value-kind (cond (scalar :scalar)
                           ((and target (symbolp target)) :enum)
                           (t :message))))
    `(,(%pi "DEFINE-MAP") ,(intern (symbol-name (closer-mop:slot-definition-name slot)) package)
      :key-type ,(%scalar-type (getf m :key))
      :value-type ,(if scalar (%scalar-type value) (%type-symbol value))
      :json-name ,(or (%option f "json_name") (schema-protocol-proto:proto-json-name (getf f :name)))
      :value-kind ,value-kind
      :field-presence :implicit
      :index ,(getf f :number))))

(defun %enum-form (sym)
  (let ((info (schema-protocol-proto:proto-enum-info sym)))
    `(,(%pi "DEFINE-ENUM") ,(%type-symbol (getf info :full-name)) ()
      ,@(loop for (name number) in (getf info :values)
              collect `(,(schema-protocol:enum-canonical sym name) :index ,number)))))

(defun %children (full types)
  "Nested enums and messages of message FULL, from a file's :types."
  (loop for (kind . name) in types
        for thing = (schema-protocol-proto:find-proto-class name)
        when (equal full (if (eq kind :enum)
                             (getf (schema-protocol-proto:proto-enum-info thing) :parent)
                             (schema-protocol:schema-annotation thing :proto :parent)))
          collect (cons kind thing)))

(defun %message-form (class types syntax package)
  (let* ((facts (schema-protocol:schema-annotation class :proto))
         (full (getf facts :full-name))
         (slots (remove-if-not (lambda (s) (schema-protocol:slot-annotation s :proto))
                               (closer-mop:class-slots (schema-protocol:finalize-schema class))))
         (body '())
         (done-oneofs '()))
    (dolist (kid (%children full types))
      (push (if (eq (car kid) :enum)
                (%enum-form (cdr kid))
                (%message-form (cdr kid) types syntax package))
            body))
    (dolist (r (getf facts :extension-ranges))
      (dolist (range (first r))
        (push `(,(%pi "DEFINE-EXTENSION")
                ,@(if (consp range)
                      (list (car range) (if (eq (cdr range) :max) (intern "MAX" package) (cdr range)))
                      (list range range)))
              body)))
    (dolist (slot slots)
      (let* ((f (schema-protocol:slot-annotation slot :proto))
             (oneof (getf f :oneof)))
        (cond
          ((getf f :map) (push (%map-spec slot f package) body))
          ((null oneof) (push (%slot-spec slot f syntax package) body))
          ((member oneof done-oneofs :test #'string=))
          (t
           (push oneof done-oneofs)
           (push `(,(%pi "DEFINE-ONEOF")
                   ,(intern (schema-protocol-proto:proto-lisp-name oneof) package) ()
                   ,@(loop for s in slots
                           for g = (schema-protocol:slot-annotation s :proto)
                           when (equal (getf g :oneof) oneof)
                             collect (%slot-spec s g syntax package)))
                 body)))))
    `(,(%pi "DEFINE-MESSAGE") ,(%type-symbol full) () ,@(nreverse body))))

(defun %extend-forms (ext package)
  "One define-extend per field of extend block EXT, as the plugin writes.
Extensions always have presence, whatever the file's syntax."
  (let ((extendee (%type-symbol (getf ext :extendee))))
    (loop for f in (getf ext :fields)
          collect `(,(%pi "DEFINE-EXTEND") ,extendee ()
                    ,(%field-spec (intern (schema-protocol-proto:proto-lisp-name (getf f :name)) package)
                                  f "proto2" (%option-default f))))))

(defun %option-value (value)
  "Parsed option VALUE as the plugin prints it: true → T, enum names → keywords."
  (cond ((eq value :true) t)
        ((eq value :false) nil)
        ((and (consp value) (eq (first value) :ident))
         (intern (schema-protocol-proto:proto-lisp-name (second value)) :keyword))
        (t value)))

(defun %service-form (svc package file)
  "define-service for parsed service SVC. Types carry their full proto name;
method options are the standard ones (custom options are skipped, as the
plugin does)."
  (flet ((rpc-type (full stream)
           `(,(%type-symbol full) :name ,full ,@(when stream '(:stream t))))
         (lisp-sym (name)
           (intern (schema-protocol-proto:proto-lisp-name name) package)))
    `(,(%pi "DEFINE-SERVICE") ,(lisp-sym (getf svc :name))
      (:source-location ,(pathname file) :name ,(getf svc :name))
      ,@(loop for m in (getf svc :methods)
              for options = (loop for (name . value) in (getf m :options)
                                  unless (find #\( name)
                                    append (list name (%option-value value)))
              collect `(,(lisp-sym (getf m :name))
                        (,(rpc-type (getf m :input) (getf m :input-stream))
                         ,(intern "=>" package)
                         ,(rpc-type (getf m :output) (getf m :output-stream)))
                        :name ,(getf m :name)
                        ,@(when options `(:options ,options)))))))

(defun %import-name (import)
  "IMPORT as cl-protobufs knows it: its well-known types are registered by
file name alone (#P\"timestamp.proto\" for google/protobuf/timestamp.proto)."
  (let ((find (%pi "FIND-FILE-DESCRIPTOR")))
    (cond ((funcall find (pathname import)) import)
          ((funcall find (pathname (file-namestring import))) (file-namestring import))
          (t import))))

(defun define-proto-file (name)
  "Define cl-protobufs messages, extensions and services for parsed .proto
file NAME (see schema-protocol-proto:find-proto-file). Returns the message
type symbols."
  (let* ((file (or (schema-protocol-proto:find-proto-file name)
                   (error 'protobuf-protocol:protobuf-schema-error
                          :message (format nil "~a was not parsed" name))))
         (pkg (getf file :package))
         (package (%target-package pkg name))
         (syntax (getf file :syntax))
         (types (getf file :types))
         (schema (intern (string-upcase (substitute #\- #\_ (pathname-name (pathname name)))) package))
         (forms '())
         (defined '()))
    (dolist (full (getf file :enums))
      (push (%enum-form (schema-protocol-proto:find-proto-class full)) forms))
    (dolist (full (getf file :messages))
      (push (%message-form (schema-protocol-proto:find-proto-class full) types syntax package) forms))
    ;; Extensions after every message: the plugin nests a message's extend
    ;; blocks in its define-message, but define-extend needs the extendee
    ;; defined when it expands, so top level works for any order in the file.
    (dolist (entry types)
      (when (eq (car entry) :message)
        (dolist (ext (schema-protocol:schema-annotation
                      (schema-protocol-proto:find-proto-class (cdr entry)) :proto :extends))
          (dolist (form (%extend-forms ext package)) (push form forms)))))
    (dolist (ext (getf file :extends))
      (dolist (form (%extend-forms ext package)) (push form forms)))
    (dolist (svc (getf file :services))
      (push (%service-form svc package name) forms))
    (dolist (entry types)
      (when (eq (car entry) :message) (push (%type-symbol (cdr entry)) defined)))
    (let ((*package* package))
      (funcall (%pi "DEFINE-SCHEMA") schema
               :syntax (if (equal syntax "proto2") :proto2 :proto3)
               :package pkg
               :import (mapcar (lambda (i) (%import-name (car i))) (getf file :imports)))
      (dolist (form (nreverse forms))
        (eval form))
      (funcall (%pi "ADD-FILE-DESCRIPTOR") (pathname name) schema))
    (nreverse defined)))

(defmethod protobuf-protocol:backend-define-schema ((backend cl-protobufs-backend) files &key)
  "Define messages for each parsed file in FILES (imports first). Errors are
signalled as PROTOBUF-SCHEMA-ERROR with the original as cause, from inside
the handler, so restarts stay live: reloading a changed .proto offers the
Lisp's restart for redefining a message structure (CONTINUE on SBCL)."
  (handler-bind ((error (lambda (e)
                          (unless (typep e 'protobuf-protocol:protobuf-error)
                            (error 'protobuf-protocol:protobuf-schema-error
                                   :message (format nil "defining ~{~a~^, ~}: ~a" files e)
                                   :cause e)))))
    (loop for name in files append (define-proto-file name))))
