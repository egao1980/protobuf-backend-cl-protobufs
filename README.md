# protobuf-backend-cl-protobufs

Backend for [`protobuf-protocol`](https://github.com/egao1980/protobuf-protocol)
over the workspace fork [`egao1980/cl-protobufs`](https://github.com/egao1980/cl-protobufs)
(qitab/cl-protobufs + overlays / `protoc-gen-cl-pb`). Not upstream qitab.

```lisp
(asdf:load-system "protobuf-backend-cl-protobufs")

(protobuf-protocol:encode-to-octets message)
(protobuf-protocol:decode-octets octets 'my-package:my-message)
```

Loading the system sets `*protobuf-backend*` and registers serdes `:protobuf`
and `:wkt`. `:wkt` is JSON-shaped Lisp as `google.protobuf.Value`
(`lisp-to-wkt` / `encode-wkt`), mapped as json-protocol maps JSON: `nil`
(the empty list too) is `false`, `:null` is `NullValue`, `t` is `true`
(0.5.0; before, `nil` was sent as `NullValue`). Stream encode uses the same uint32-BE length
prefix as `:protobuf`. `load-schema` loads `.proto` files directly (0.4.0), or
generated `.lisp` / ASDF systems. It never runs protoc.

## `.proto` without protoc (0.4.0)

```lisp
(protobuf-protocol:load-schema #p"protos/doc.proto" :import-paths '(#p"protos/"))
;; => (CL-PROTOBUFS.COMMON::TAG CL-PROTOBUFS.WIRE.V1::DOC CL-PROTOBUFS.WIRE.V1::DOC.LINE …)
(protobuf-protocol:encode-message (cl-protobufs.wire.v1:make-doc :title "x"))
```

- [schema-protocol-proto](https://github.com/egao1980/schema-protocol-proto) parses the file and its imports; this backend evaluates the same `define-schema` / `define-enum` / `define-message` / `define-map` / `define-oneof` / `define-extend` / `define-service` forms the protoc plugin writes. Names follow the plugin: package `CL-PROTOBUFS.<PROTO.PACKAGE>`, `Place.LatLng` → `PLACE.LAT-LNG`, `lat_e7` → `LAT-E7`, `COLOR_RED` → `:COLOR-RED`; constructors and accessors as generated code (`make-doc`, `doc.title`, `doc.counts-gethash`).
- Covered: all scalars, enums (proto2 defaults), nested types, repeated (packed or not), maps, oneofs, proto2 groups and defaults, extension ranges, imports, well-known types, `extend` fields (file level or inside a message; `define-extend`, values via `cl-protobufs:get-extension` / `set-extension`) and services (`define-service`: streaming flags, standard method options, client stubs in `CL-PROTOBUFS.<PKG>-RPC`).
- Tests compare with Python protobuf (`tools/wire_golden.py` writes the golden bytes).
- Reloading a changed `.proto` redefines message structures: the error offers the Lisp's restart (`continue` on SBCL).
- cl-protobufs writes oneof members after the other fields (valid wire; Python writes field-number order).
- Packages (0.6.0): a `.proto` defines messages only in Lisp packages this backend made. An existing package it did not make (cl-protobufs' own `CL-PROTOBUFS.IMPLEMENTATION` for `package implementation;`, or one from protoc-generated code) signals `protobuf-schema-error`, unless the caller names it in `*define-into-packages*` (a list of package designators, or `t` for any).
- Errors (0.6.0): every `protobuf-encode-error`, `protobuf-decode-error` and `protobuf-schema-error` the backend signals keeps the original condition in `protobuf-error-cause`.

`decode-octets octets class :start s :end e` decodes `octets[s, e)` in place
(`deserialize-from-bytes` with bounds). A non-simple octet vector, such as an
HTTP/2 body with a fill pointer, works too: on SBCL its storage vector is read
directly, displaced vectors are followed to their target, and other Lisps
copy the range.

Load **egao1980/cl-protobufs from GHCR via cl-repo**. WKT Lisp is vendored in
the source layer (`2.0-rc2+`) — no `protoc` at load. Unix overlays still ship
`protoc` + `protoc-gen-cl-pb` for compiling user `.proto` files.

```
sbcl --load scripts/live-protobuf.lisp
sbcl --load scripts/run-tests.lisp
```

Pin with `CL_PROTOBUFS_VERSION` (default `2.0-rc2`; `:latest` extracts 0 files).

CI: canned [`cl-repository`](https://github.com/egao1980/cl-repository) (`test-system.yml` / `setup-client` + `ci`). Deps from `ghcr.io/egao1980/cl-systems`.

## License

MIT
