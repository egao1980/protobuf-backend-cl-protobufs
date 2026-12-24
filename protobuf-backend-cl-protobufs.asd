(defsystem "protobuf-backend-cl-protobufs"
  :version "0.6.0"
  :description "egao1980/cl-protobufs backend for protobuf-protocol"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "protobuf-protocol" "0.5.0") (:version "schema-protocol-proto" "0.5.0")
               "closer-mop" "uiop" (:version "cl-protobufs" "2.0.6"))
  :properties (:cl-repo (:ci (:with ("dissect"))))
  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "backend")
               (:file "wkt")
               (:file "proto"))
  :in-order-to ((test-op (test-op "protobuf-backend-cl-protobufs/tests"))))

(defsystem "protobuf-backend-cl-protobufs/tests"
  :depends-on ("protobuf-backend-cl-protobufs" (:version "rove" "0.15.1") (:version "rove-fixtures" "0.1.2"))
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "backend-test")
               (:file "proto-test")
               (:file "wkt-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
