# mssqlish — Odin client for tdsproto

**Status: scaffold.** The package layout, ABI types, platform archive imports
and the raw bindings exist. The high-level `Client`, the row walk and the
reflection layer are **not implemented**; `docs/api-sketch.md` fixes the public
surface before the code is written.

The package is deliberately high-level: one nbio `Client` per connection, a
zero-copy row/cell walk for the hot path, streamed chunks for large values,
built-in TLS, NTLMv2, an optional `mssqlish/kerberos` package, and a reflection
layer. Everything that is pure Odin lives in `mssqlish`; only `mssqlish/kerberos`
(GSSAPI/SSPI) and an optional non-default OpenSSL backend are separate, so a
normal build does not link those system libraries. There is **no blocking
driver** and **no public sans-I/O surface** — that layer is the C header.

## Build the native archive

The Odin package links a static `libtdsproto` archive. Build the C core and
place it where `bindings.odin` looks:

```sh
./build_libs.sh          # Unix: builds the tdsproto checkout and copies Linux/Darwin
build_libs.bat           # Windows: the same
```

`build_libs` uses `$TDSPROTO_DIR` when set, and otherwise looks for a
`tdsproto` checkout beside this repository or inside it. Cross-compiling is an
author-side step; `build_libs.sh` carries a `zig cc` recipe. The archive format
must match the linker Odin uses on that target: COFF `.lib` for Windows,
Mach-O `.a` for Darwin, ELF `.a` for Linux.

To link a system-installed or custom build instead, delete the `foreign import`
block in `bindings.odin` and pass the library through `-extra-linker-flags`:

```sh
odin build . -extra-linker-flags:"-L/path/to/tdsproto -ltdsproto"
```

## Checking the package

A library package has no `main`:

```sh
odin check . -no-entry-point
```

## Bindings

Odin ships no C-header translator (`odin help` has no `translate`/`bindgen` in
this build), so the raw bindings are hand-written, as the vendor C bindings
are. They live in `bindings.odin` behind `@(private)`; the public surface is
the high-level wrapper.

Rules used when adding to them:

- `TDSP_API ret name(args)` → `Name :: proc(args) -> Ret ---` inside the
  `@(default_calling_convention="c") foreign lib` block.
- `void` return → no `->`; `const void *`/`void *` → `rawptr`; `char *` buffers
  → `[^]u8`; `tdsp_core *` → `^Core`; `tdsp_core **` → `^^Core`.
- `size_t` → `c.size_t`; `uint8_t/16/32` and `int32_t` → `u8/u16/u32/i32`.
- C enums are `int` in the ABI: bind them as `enum c.int` (or `enum u32` when
  the C side passes them as `uint32_t`), not `u8`.
- Opaque structs are `struct {}`; cell structs are mirrored in `types.odin`
  with a `#assert` on every size.

## Layout

```
mssqlish/            repository root, which is the package
  bindings.odin  platform foreign import + raw extern declarations (private)
  types.odin     enums, limits, cell structs, #asserts (private ABI mirrors)
  config.odin    Config, Buffer_Sizes, the connection and auth enums
  errors.odin    Error, Driver_Error, Server_Error, Server_Message, Auth/TLS errors
  client.odin    Client, request queue, the three handler shapes, Result, Return_Value
  rows.odin      Column, Cell(s), Row, Result_Set, Rows, scalar types, accessors,
                 fetch_rows
  typed.odin     Mapping_Error, Fetched, fetch_all, fetch_sets, each
  params.odin    Params, UDT, SQL_Variant, Param_Source, param builders
  tvp.odin       TVP
  bulk.odin      Bulk, Bulk_Source, client_bulk
  pool.odin      Pool, Pool_Config, Pool_Stats
  dns.odin       DNS_Resolver, DNS_Lookup_Request, resolve_system / resolve_on_pool
  auth.odin      Auth_Handler, Auth_Round, ntlm_handler
  tls.odin       TLS_Transport, TLS_Backend, TLS_Features, TLS_Config, tls_make
  codec.odin     Descriptor, the shipped descriptors
  lib/<OS>_<ARCH>/  prebuilt libtdsproto archives
  bench/mapping/    row-mapping microbenchmark (not part of the package)
  docs/             design notes
kerberos/        GSSAPI/SSPI handler (optional; links the system library)
tls/openssl/     optional OpenSSL backend where it is not the platform default
```

All of the declarations above exist; the function bodies are what remain. The
platform TLS files (`tls_linux.odin`, `tls_windows.odin`, `tls_darwin.odin`) are
still planned and are listed in `docs/api-sketch.md`.

## Next

1. Implement the `Client`: buffers, the nbio pump, the request queue, the
   per-request arena, and cancellation.
2. Implement the column cache and the Odin-side cell walk (the hot path).
3. Implement the reflection layer: tags, `Maybe`, `fetch_all` / `fetch_sets` /
   `each`.
4. Add the test-only scripted transport over the private bindings, then the
   live SQL Server suite against podman.

Keep `bindings.odin` and `types.odin` in step with the vendored header; the
`#assert`s and `TDSP_VERSION_*` handshake are there to catch drift.
