# mssqlish — Odin API sketch

Status: design sketch, not implemented. The C core (`tdsproto`) is complete and
live-tested; this document fixes the Odin surface before the wrapper is written.

This package is the **high-level** Odin client for SQL Server: an nbio `Client`,
a row/cell API that stays zero-copy where it matters, streaming for large
values, built-in TLS, and a reflection layer in `mssqlish`. It deliberately
does **not** expose the sans-I/O state machine — that is the C library's job and
its header is that contract. A test-only harness may drive the core directly;
the public package does not.

There is **no blocking driver**. `core:http/server` is nbio-only for the same
reason, and this client follows it.

## What the standard library gives us (and what we add)

- **TLS.** `core:crypto/tls` is a TLS 1.3-only client that owns its socket,
  sets it blocking and runs worker threads; it has no transport injection, no
  fd hand-back, and no client-certificate support, so it cannot be used as a
  TDS backend (SQL Server commonly negotiates TLS 1.2). `core:crypto/cert_store`
  is usable for verification. There are no OpenSSL/SChannel/Secure Transport
  bindings, so `mssqlish` defines one non-blocking `TLS_Transport` procedure table and
  fills it with platform backends: OpenSSL (memory BIOs, TLS 1.2/1.3, client
  certificates), SChannel on Windows, and Secure Transport on macOS.
- **Auth.** `core:crypto` has MD5 (`legacy/md5`) and HMAC but no MD4; there are
  no GSSAPI/SSPI bindings. So `mssqlish` implements NTLMv2 with its own MD4 (MD5/HMAC
  come from `core:crypto`); NTLMv1, and the RC4/DES it needs, is not
  implemented, and neither is session signing/sealing unless a server demands
  it. NTLM is part of `mssqlish` and adds no dependency. `mssqlish/kerberos` is a separate
  package because it links GSSAPI/SSPI.
- **Testing.** `core:testing` with `@(test)` and `testing.T`; the standard
  library's own suites use mocked connections and loopback functional tests
  (`tests/core/http/server`). See "Testing" below.
- **Mapping.** The reflection style of `core:encoding/json` (struct tags,
  `reflect`, `Maybe`) is the model for `mssqlish`; the package does not import
  or use JSON.

## Goals

- **High level but not lossy.** The common case is a callback that receives rows
  and values. The same request can also deliver columns, rows mapped into a
  struct, zero-copy cells with streamed chunks, OUTPUT values, and a single
  completion, so nothing needs a second API.
- **Fast in the hot path.** The row/cell walk is Odin code over the C core's
  packed buffers: no per-cell C call, no allocation for a fixed cell, and no
  copy for a value that lives in `in`.
- **One connection, one request.** TDS is strictly sequential. Concurrency is
  several clients, each with its own buffers and queue.
- **Idiomatic Odin.** `x_make` / `x_destroy`, explicit `allocator` parameters
  (no implicit `context`), error unions that compose with `or_return`, struct
  tags, and callbacks that carry `data: rawptr` because Odin has no closures.

## Non-goals

- A public sans-I/O API. Use tdsproto directly for that.
- A blocking connection type.
- A from-scratch Kerberos implementation; `mssqlish/kerberos` wraps GSSAPI/SSPI.
- MARS / multiple active result sets.
- A coroutine runtime; the async surface is callbacks, as `nbio` is.

## Naming

A type takes a domain prefix where the bare name would be ambiguous inside a
database package: `DNS_Resolver`, `TLS_Transport`, `SQL_Kind`, `UDT_Name`. The
primary type keeps the short name and its variants are prefixed (`Config` with
`TLS_Config` and `Pool_Config`; `Handler` with `Auth_Handler`). Every public
type says in a comment what it is, not only what it is called.

## Configuration

```odin
// Config is one connection's target, login, encryption and buffer policy. Zero
// fields take the defaults documented below; client_make validates the whole
// combination before any I/O.
Config :: struct {
	// Dial target: a host name or an IP literal. A host name is resolved by
	// `resolver` on the first request; an IP literal skips DNS.
	host: string,
	port: u16, // 0 -> 1433

	user:     string,
	password: string,
	database: string,
	app_name: string,

	encrypt: Encrypt_Mode, // .Optional
	tls:     TLS_Config,   // backend, verification, client certificate

	auth:         Auth_Mode,    // .SQL
	auth_handler: Auth_Handler, // .External only
	routing:      Routing,      // .Follow

	// Zero is `resolve_system`, called on the loop (it blocks until it
	// returns). `resolve_on_pool` gives an asynchronous DNS resolver.
	resolver: DNS_Resolver,

	// How the endpoints of a host name are ordered before connecting. `.Any`
	// keeps the resolver's order (usually RFC 6724 address selection); `.IPv4`
	// or `.IPv6` puts that family first, the other stays as a fallback. It never
	// drops an endpoint, and it is ignored for an IP literal.
	prefer: Address_Preference, // .Any

	packet_size: u16,          // 0 -> 4096; 512..32767
	buffers:     Buffer_Sizes, // zero fields -> defaults below
	// nil -> no default; Some(0) -> no timeout; Some(d) -> default deadline.
	timeout: Maybe(time.Duration),

	loop:  ^nbio.Event_Loop, // nil -> the current thread's loop
}

// Auth_Mode is where LOGIN7's credential tokens come from.
Auth_Mode :: enum u8 {
	SQL,      // LOGIN7 carries user + password
	External, // every token comes from auth_handler
}

// Routing decides what a server-side login redirect does.
Routing :: enum u8 {
	Follow, // close, dial the new host and log in again (max two hops)
	Report, // surface Driver_Error.Routing; the caller retries
}

// Address_Preference biases the connect order when a host resolves to several
// endpoints. It reorders only: the other family stays as a fallback.
Address_Preference :: enum u8 {
	Any,  // no preference
	IPv4, // IPv4 first
	IPv6, // IPv6 first
}

// Encrypt_Mode is how much of the connection is TLS.
Encrypt_Mode :: enum u8 {
	Optional,   // TLS only if the server requires it
	Required,   // TLS for the whole session
	Login_Only, // TLS for LOGIN7, then detach (backend permitting)
	Strict,     // TLS 1.3 before PRELOGIN, ALPN "tds/8.0" (TDS 8.0)
	None,       // plaintext
}

// TLS_Feature is one thing a backend can do; the client checks the set it needs
// before any I/O. `Detach` is the `Login_Only` mode: encrypt LOGIN7, then hand
// the socket back plaintext.
TLS_Feature :: enum {
	TLS_12,       // TLS 1.2
	TLS_13,       // TLS 1.3
	SNI,          // server_name is sent as SNI
	Detach,       // Login_Only: hand the socket back plaintext
	Client_Cert,  // a client certificate and key
	Custom_Roots, // a cert store or caller PEM roots
	Trust_All,    // verification disabled (tests)
}
// TLS_Features is the set of things a backend can do.
TLS_Features :: distinct bit_set[TLS_Feature]

// TLS_Make builds one connection's record pump. `mode` tells it what the
// handshake is for: `.Strict` (TDS 8.0) needs TLS 1.3 and ALPN "tds/8.0".
TLS_Make :: proc(
	data: rawptr,
	cfg: ^TLS_Config,
	mode: Encrypt_Mode,
	loop: ^nbio.Event_Loop,
	allocator: mem.Allocator,
) -> (TLS_Transport, Error)

// A TLS backend is a procedure table, not an enum: a backend is a value and
// `features` lets the client reject an impossible configuration before I/O.
TLS_Backend :: struct {
	data:     rawptr, // the backend's own state
	features: TLS_Features,
	make:     TLS_Make,
	destroy:  proc(data: rawptr),
}

// Shipped backends.
openssl_backend          :: proc() -> TLS_Backend // Linux/BSD/macOS, non-blocking, client certs
schannel_backend         :: proc() -> TLS_Backend // Windows SSPI, non-blocking
secure_transport_backend :: proc() -> TLS_Backend // macOS, non-blocking
platform_backend         :: proc() -> Maybe(TLS_Backend) // OpenSSL, SChannel or Secure Transport if built
// The built platform backend, checked against the required features; no
// platform backend (or one lacking a feature) is `.Unsupported`.
auto_backend             :: proc(required: TLS_Features) -> (TLS_Backend, Error)
// Resolve cfg.backend, then pool_default, then auto_backend(required); check
// the features and build the transport for this connection.
tls_make                 :: proc(cfg: ^TLS_Config, mode: Encrypt_Mode, pool_default: Maybe(TLS_Backend), loop: ^nbio.Event_Loop, allocator: mem.Allocator) -> (TLS_Transport, Error)

// TLS_Config is one connection's verification and certificate options, and the
// backend that implements them.
TLS_Config :: struct {
	server_name: string, // SNI and verification; "" -> host
	// A custom root store takes precedence; otherwise trusted_roots, otherwise
	// the backend's system roots.
	store:         ^cert_store.Store,
	trusted_roots: [][]byte, // PEM roots used when `store` is nil
	trust_all:     bool,     // disables verification; testing only
	client_cert:   Maybe(Client_Cert),
	// nil -> the pool's default backend, then auto_backend(required features).
	backend:       Maybe(TLS_Backend),
}

// Client_Cert is a PEM certificate chain and its private key, for a backend
// that advertises `Client_Cert`.
Client_Cert :: struct {
	// PEM certificate chain (leaf first) and the private key in PEM.
	cert_chain: []byte,
	private_key: []byte,
}

// Buffer_Sizes is the caller-provided working memory of one client. The C core
// allocates nothing; every buffer below is allocated once in client_make. A
// zero field takes the default, then every field is raised to its minimum
// (`effective = max(requested, minimum)`), so no buffer size is a failure and a
// client may use more memory than the caller asked for. `output`'s minimum is
// the configured packet size rather than a constant.
//
// Two buffers are fixed because their size is a known bound, not a policy
// choice, so client_make always allocates the maximum and a result can never
// fail on buffer size: the null bitmap (512 B, the 4096-cell SQL Server
// maximum) and the column metadata (the core's 128 KiB maximum, 4096 columns).
// The two diagnostic buffers are internal fixed sizes and are not configurable:
// 8 KiB for the latest ERROR/INFO text (a full 2048-character message in
// UTF-8), 1 KiB for the latest ENVCHANGE or routing value; a longer string
// truncates.
//
// The C core calls the received buffer `in`, which is a keyword in Odin; here it
// is `input`.
Buffer_Sizes :: struct {
	// Bytes received from the socket, before framing. Variable cells and streams
	// are references into it, so it is also where a walk's views point.
	input:  int, // 0 -> 32 KiB (minimum 8 KiB)
	// Framed packets to send: one packet of the negotiated packet size, plus
	// headers, so a request goes out in packet_size chunks. A smaller value is
	// raised to the packet size.
	output: int, // 0 -> 8 KiB, or one packet when that is larger
	// The current fill: fixed cells inline, variable cells as an 8-byte reference.
	values: int, // 0 -> 32 KiB (minimum 24 B)
}
```

`encrypt` selects the connection's security: `.None` is plaintext, `.Optional`
negotiates TLS only when the server asks, `.Required` keeps TLS for the whole
session, `.Login_Only` detaches after LOGIN7, and `.Strict` starts TLS before
PRELOGIN. The backend and verification live in `TLS_Config` (see "TLS").

`mssqlish` provides the SQL and NTLM handlers; `mssqlish/kerberos` provides the Kerberos
one. `TLS_Config.store` and `trusted_roots` select the trusted roots;
`trust_all` disables verification and exists for tests.

`nulls` is a fixed 512-byte bitmap (4096 cells), `meta` is a fixed 128 KiB,
the core's maximum for 4096 columns, and the diagnostic buffers are the fixed
8 KiB and 1 KiB above. None of them are configurable, so none of them can fail.

## Runtime: DNS and timeouts

DNS is the one thing a client may need to hand to another thread. The resolver
is an async-shaped procedure table, and how it schedules its work is the
implementation's business. The `DNS_` prefix is the one `core:net` uses for the
same vocabulary (`DNS_Record`, `DNS_Error`), and it keeps `Resolver` from
sounding like SQL name resolution:

```odin
// DNS_Resolver_Feature is what a resolver can do; `Async` is the one flag that
// changes how the client calls it.
DNS_Resolver_Feature :: enum {
	Async,              // lookup returns immediately; done fires later
	IPv4,               // resolves A records
	IPv6,               // resolves AAAA records
	Multiple_Endpoints, // returns every endpoint, not just one
}
// DNS_Resolver_Features is the set of things a resolver can do.
DNS_Resolver_Features :: distinct bit_set[DNS_Resolver_Feature]

// DNS_Lookup_Request is one lookup: the host and port to resolve, the allocator
// the returned endpoints are allocated with, and the completion callback.
// `done` may be called from any thread, including inline before `lookup`
// returns. It only records the result and returns; the client resumes the pump
// on its loop, so a resolver's frame never holds the exchange.
DNS_Lookup_Request :: struct {
	host:      string,
	port:      u16,
	allocator: mem.Allocator,
	user:      rawptr, // the client's own state, handed back to done
	done: proc(user: rawptr, endpoints: []net.Endpoint, err: Error),
}

// DNS_Resolver turns a dial target's host name into the endpoints the client
// connects to, in the order it should try them. It is a procedure table so the
// client owns neither the threads nor the native async mechanism a lookup needs.
DNS_Resolver :: struct {
	data: rawptr, // the resolver's own state
	// Async means lookup never blocks; without it the client calls it on the
	// loop, and a slow lookup stalls the loop.
	features: DNS_Resolver_Features,
	// Start a lookup. It may call done inline, run a blocking lookup on its own
	// pool, or use a native asynchronous mechanism. The client reorders the
	// endpoints by Config.prefer and tries them in that order.
	lookup: proc(data: rawptr, req: DNS_Lookup_Request),
}
```

`done` is a **signal, not a continuation**: the client's callback copies what it
needs and returns. When a lookup completes inline, the pump continues after
`lookup` returns, in its own frame; when it completes later, a tick resumes it.
The resolver's frame therefore never sits under the exchange.

`mssqlish` ships two constructors; the pool is the implementation's, not the
client's:

```odin
// Call the system resolver inline; blocks the loop until it returns.
resolve_system :: proc(allocator: mem.Allocator) -> DNS_Resolver
// Submit system lookups to any core:thread.Pool.
resolve_on_pool :: proc(pool: ^thread.Pool) -> DNS_Resolver
```

A custom resolver can use any pool or async API (c-ares, `getaddrinfo_a`, and
so on); the client never sees it. The platform TLS backends are non-blocking
and need no scheduling. A custom backend follows the same rule: whatever it
needs is its own, not `Config`.

`Pool` creates one internal `core:thread.Pool` by default and constructs the
default resolver on it; pass `resolver` in `Pool_Config` to override. Any future
blocking backend can share that pool or own its own. A standalone `Client` with
the zero resolver uses `resolve_system`, which blocks the loop; give it
`resolve_on_pool` (or a custom resolver) for a server.

A lookup outlives a timed-out or cancelled request the same way an auth round
does: the client keeps the lookup's state alive until `done` fires, ignores the
endpoints it returns after the request has ended, and `client_destroy` waits for
outstanding lookups. The endpoints are still allocated with `req.allocator` so
the client can free them whichever way the request ended.

### Features

Like `mem.Allocator_Mode_Set` and `io.Stream_Mode_Set`, these types declare
their features, so an impossible configuration is rejected before any I/O
and `auto_backend(required)` can skip a backend:

- `DNS_Resolver_Features` (set): `Async`, `IPv4`, `IPv6`, `Multiple_Endpoints`.
- `Auth_Handler_Features` (set): `Async`.
- `TLS_Features` (set): `TLS_12`, `TLS_13`, `SNI`, `Detach`,
  `Client_Cert`, `Custom_Roots`, `Trust_All`.

`DNS_Resolver_Features.Async` is the one flag that changes how the client calls
the resolver: with it, `lookup` returns immediately and `done` fires later; without
it, `lookup` runs on the loop and may block it. `Auth_Handler_Features.Async`
means the same for an auth round.

A feature the caller asks for but the implementation lacks is `.Unsupported`
(the analogue of `Mode_Not_Implemented`), reported by `client_make` or
`tls_make` before a socket is touched. Examples:

- `.Login_Only` requires `Detach`.
- `TLS_Config.client_cert` requires `Client_Cert`; a custom `store` or
  `trusted_roots` requires `Custom_Roots`; `trust_all` requires `Trust_All`.
- `auto_backend(required)` skips a backend that lacks a requested feature (a backend
  without `Client_Cert` or `Detach`, for instance).

A backend's feature set is fixed for its lifetime, which covers every backend
here; a backend whose features change at run time would need a query proc
instead of a field.

An IP literal skips DNS. The endpoints are allocated with `req.allocator`; the
client reorders them by `Config.prefer` and frees them once it has tried them.
The baseline is sequential fallback: the endpoints are tried in that order under
the one operation deadline. Racing the families concurrently (RFC 8305 happy
eyeballs) is a later refinement of the dial step and stays entirely in the
wrapper.

Timeouts use `Maybe(time.Duration)`: `nil` means "use the default" (the pool's
or the client's), `Some(0)` means "no timeout", and a positive `Some(d)` is the
deadline. The default itself is `Maybe(time.Duration)`; when both are nil there
is no timeout. The deadline covers the whole operation: DNS, connect, TLS,
login and the request.

## Errors and diagnostics

```odin
// Error is everything an operation can fail with: the client's own failures,
// the server's ERROR tokens, auth, TLS, mapping, and the standard library's
// network and allocation errors. It composes with `or_return`.
Error :: union {
	Driver_Error,
	Server_Error,
	Auth_Error,
	TLS_Error,
	Mapping_Error,
	net.Network_Error,
	runtime.Allocator_Error,
}

// Client_Make_Error is what client_make can fail with: one of its own failures
// or an allocation error. It is narrower than Error on purpose; nothing else
// can happen before a connection exists.
Client_Make_Error :: union {
	Client_Make_Failure,
	runtime.Allocator_Error,
}

// Client_Make_Failure is the specific client_make failure. Neither case is the
// caller's fault: buffer sizes are raised to their minimums rather than
// rejected, and the bundled libtdsproto matches this package, so
// Version_Mismatch only appears when a build links a different libtdsproto.
Client_Make_Failure :: enum u8 {
	Unknown,          // the core refused the state or a buffer this build handed it
	Version_Mismatch, // the linked libtdsproto is not the one this package was built for
}

// Auth_Error wraps a failure raised by the auth handler.
Auth_Error :: union { Auth_Failure }
Auth_Failure :: enum u8 {
	Bad_Token,   // the server rejected a token
	Credentials, // the credential could not be acquired
	Unsupported, // the mechanism is not built in
	Protocol,    // the exchange itself went wrong
}

// TLS_Error wraps a failure raised by the TLS backend.
TLS_Error :: union { TLS_Failure }
TLS_Failure :: enum u8 {
	Handshake,   // the handshake failed
	Certificate, // verification failed
	Unsupported, // the backend cannot do what was asked
	Closed,      // the peer closed or the socket died
	Protocol,    // a TLS record was invalid
}

// Driver_Error is a failure the client raises itself: configuration, argument
// and protocol errors, and the request lifecycle.
Driver_Error :: enum u8 {
	Unsupported,      // a feature this build/transport cannot do
	Invalid_Config,   // the Config combination is invalid
	Invalid_Argument, // a call argument is wrong
	Busy,             // a conflicting operation on the client
	Too_Small,        // a caller destination buffer too small for a value or name
	Too_Long,         // a value exceeds the type's length
	Not_Text,         // text was expected of a binary column
	Encoding,         // the text could not be transcoded
	Protocol,         // the bytes were not valid TDS
	Closed,           // the connection is closed
	Timeout,          // the operation deadline passed
	Cancelled,        // the request was cancelled
	Routing,          // the login was routed and Routing.Report was chosen
	Version_Mismatch, // the core's ABI version differs
}

// Server_Error is an ERROR token's identifying fields, as the server sent them.
Server_Error :: struct {
	number: i32,
	class:  u8, // severity
	state:  u8, // the server's error state
}

// Server_Message is one ERROR or INFO token: the control-flow fields and the
// text the server wrote. `text` is UTF-8 in the request arena.
Server_Message :: struct {
	error: Server_Error,
	text:  string, // UTF-8, owned by the request arena
}
```

`Error` is control flow: which failure. `Server_Message.text` is the side
channel: what the server said, owned by the request and valid in `done`. A batch
that produced ERROR tokens but completed still carries them in `Result.errors`;
the first one is also the request's `err`.

There is no retry classification. Whether a statement can be re-run unchanged
depends on the statement and the transaction, which only the caller knows;
`number`, `class` and `state` are passed through untouched, and a severity that
ends the session shows up as the connection closing.

## Client

```odin
// Client is one connection: a C core, its buffers, a socket and a FIFO of
// requests. It runs one request at a time; create one Client per concurrent
// request (or let a Pool do it).
Client :: struct { /* one C core, its buffers, a socket and a request queue */ }

client_make    :: proc(cfg: Config, allocator: mem.Allocator) -> (client: Client, err: Client_Make_Error)
client_destroy :: proc(c: ^Client) // closes and frees
client_close   :: proc(c: ^Client) // closes the connection, keeps the client

// client_connect starts connecting now (dial, TLS, login), without waiting for a
// request. Idempotent while connected or connecting. A Pool calls it for every
// connection it manages; a standalone client may call it to pre-warm, otherwise
// the first request connects.
client_connect :: proc(c: ^Client) -> (err: Error)

// Request_ID identifies a queued or in-flight request, for client_cancel.
Request_ID :: distinct u64

// allocator is the request arena (freed after done); transient is the allocator
// for a large temporary freed before done (see "Transient allocator").
client_exec    :: proc(c: ^Client, sql: string, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (id: Request_ID, err: Error)
client_rpc     :: proc(c: ^Client, proc_name: string, params: ^Params, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (id: Request_ID, err: Error)
client_rpc_id  :: proc(c: ^Client, proc_id: u16, params: ^Params, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (id: Request_ID, err: Error)
client_cancel  :: proc(c: ^Client, id: Request_ID) -> (err: Error)
```

`client_make` allocates and enqueues nothing. It fails on allocation, or when
the linked libtdsproto refuses the state or a buffer it hands it (see
`Client_Make_Error`). A buffer size below its minimum is raised to it (see
`Buffer_Sizes`), so a buffer size never fails the call. `client_connect` starts the
connection now; without it the first request resolves the host (unless it is an
IP literal), dials, negotiates TLS and logs in. Requests enqueued before the
connection is ready wait; a connect or login failure finishes every queued
request with that error. A `Pool` connects its members eagerly and never leaves
this to a request. `Config.timeout` is the default deadline; the `timeout`
argument overrides it for one call (`nil` = default, `Some(0)` = no timeout).

`client_close` closes the socket and finishes the queued and in-flight requests
with `.Closed`; the next request dials again. `client_destroy` closes and frees
the client.

When `encrypt` is not `.None`, the client opens a TLS `TLS_Transport` for the
connection and drives the core's TLS events through it; see "TLS" below.

The SQL string, `Params`, and any TVP/bulk data are **borrowed**, not copied.
They must stay valid and unmodified until the handler's `sent` callback fires,
or until `done` if the request ends before sending. This is the C core's rule,
surfaced at the same point.

A request waits in the client's FIFO while another is in flight; a busy client
is not an error. The deadline covers the wait and the execution, so a request
whose deadline passes while queued finishes with `.Timeout`. `client_cancel`
removes a queued request; `client_close`/`client_destroy` finish queued and
in-flight requests with `.Closed`. This is the async-client convention (Go's
`database/sql`, pgx, sqlx/tokio-postgres, node-postgres, HikariCP): wait for a
connection under a timeout and cancellation, rather than reject a busy pool.

There is no hard queue cap. A waiting request is a small record and the
SQL/params are borrowed, not copied, so the per-request deadline (and
cancellation) is what bounds the wait. With `Some(0)` (no deadline), a caller
that enqueues faster than the connection drains grows the queue; that is an
explicit choice, not an error.

### Handlers

A handler is one of three shapes, chosen by what the caller does with the
values. `Handler` is a union of them, so the shapes cannot be mixed:

```odin
// Row_Handler receives complete rows as Row: every value, text and binary
// included, is copied into the request arena, a MAX value too. The arena grows
// as needed, so a row is complete by definition and this path never streams.
// Typed_Handler is the same path, mapped into a struct.
Row_Handler :: struct {
	data: rawptr, // the caller's user data, passed to every callback

	// Optional: once per result set, after its columns are known, before its
	// rows. nil skips the notification.
	columns: proc(data: rawptr, set: int, columns: []Column) -> bool,

	// Optional: once per complete row; `set` is the result set's index in the
	// batch. nil discards the rows.
	row:     proc(data: rawptr, set: int, row: Row) -> bool,

	// Optional: once per RETURNVALUE, an OUTPUT parameter or the procedure's
	// status. nil discards them.
	ret:     proc(data: rawptr, value: Return_Value) -> bool,

	// Optional: once, when the last payload byte is framed, the SQL string,
	// `Params` and any TVP/bulk data may be freed or reused now. Not called for
	// skip/cancel or a request that fails before sending; `done` is then the
	// release point.
	sent:    proc(data: rawptr),

	// Required: exactly once; err is nil on success. `res` and its strings are
	// valid only inside this call.
	done:    proc(data: rawptr, res: Result, err: Error),
}

// Row_Decoder fills one row value; its procs receive the same `data` as every
// other callback. `bind` runs once per result set, after `columns`, so the
// decoder resolves column indices there; nil means it indexes positionally.
// `decode` runs once per row, with `dst` an any over the value being filled. An
// error from either ends the request with that error. A zero Row_Decoder means
// the reflection mapper.
Row_Decoder :: struct {
	bind:   proc(data: rawptr, set: int, columns: []Column) -> (err: Error),
	decode: proc(data: rawptr, set: int, dst: any, row: Row) -> (err: Error),
}

// Typed_Handler receives complete rows mapped into a struct chosen at run time.
// It is the handler form of the reflection layer: the client maps by the same
// rules as `fetch_all` (`tds:` tags, case-insensitive names, `Maybe`), allocates
// the value in the request arena and reuses it, zeroed before each row. Each
// result set is mapped into its own Typed_Set, so a batch whose sets have
// different shapes needs nothing extra; `sets` has one entry per set, repeated
// when the shape is the same. A MAX value is copied into the request arena,
// which grows as needed, as on the Row path.
Typed_Handler :: struct {
	data: rawptr, // the caller's user data, passed to every callback

	// sets maps result set i into sets[i]. A set past the slice, or an entry whose
	// row_type is zero, is consumed and ignored (its columns still fire); extra
	// entries past the number of sets are ignored.
	sets: []Typed_Set,

	// Optional: once per result set, after its columns are known, before its
	// rows. nil skips the notification.
	columns: proc(data: rawptr, set: int, columns: []Column) -> bool,

	// Optional: once per row, already mapped into sets[set].row_type. `value` is
	// that value: its typeid is that row_type, so `value.(My_Row)` copies it and
	// `(^My_Row)(value.data)` reads it in place. nil discards the rows.
	row:     proc(data: rawptr, set: int, value: any) -> bool,

	// Optional: once per RETURNVALUE, an OUTPUT parameter or the procedure's
	// status. nil discards them.
	ret:     proc(data: rawptr, value: Return_Value) -> bool,

	// Optional: once, when the last payload byte is framed, the SQL string,
	// `Params` and any TVP/bulk data may be freed or reused now. Not called for
	// skip/cancel or a request that fails before sending; `done` is then the
	// release point.
	sent:    proc(data: rawptr),

	// Required: exactly once; err is nil on success. `res` and its strings are
	// valid only inside this call.
	done:    proc(data: rawptr, res: Result, err: Error),
}

// Typed_Set is the mapping for one result set: the struct, an optional codec
// overriding its fields, and an optional full-row decoder that replaces both.
Typed_Set :: struct {
	// row_type is the struct the set is mapped into. nil, or a type that is not
	// a struct, is `.Invalid_Argument`.
	row_type: typeid,

	// codec, when set, is a codec value (see "Codec") overriding fields of
	// row_type, as `fetch_all` takes one. nil maps every field by its own type.
	codec: any,

	// decode, when set, fills each row itself. Its `bind` fires once per set,
	// then `decode` per row with an any over the row_type value; `row` follows.
	// Reflection and `codec` are not used. A zero decode uses the reflection
	// mapper.
	decode: Row_Decoder,
}

// Cells_Handler walks a fill without copying: cells are views into the client's
// buffers, valid only inside the callback. It is the only shape that streams,
// because a streamed value does not fit in a cell.
Cells_Handler :: struct {
	data: rawptr, // the caller's user data, passed to every callback

	// Optional: once per result set, after its columns are known, before its
	// cells. nil skips the notification.
	columns: proc(data: rawptr, set: int, columns: []Column) -> bool,

	// Optional: once per fill, a cursor over its cells; a row may continue into
	// the next cursor. nil walks the fill and discards it.
	cells:   proc(data: rawptr, set: int, cells: Cells) -> bool,

	// Optional: chunks of a streamed value, between `cells` callbacks — UTF-8
	// for a text column, raw bytes for a binary one. nil drains and discards.
	stream:  proc(data: rawptr, set: int, column: int, chunk: []byte, more: bool) -> bool,

	// Optional: once per RETURNVALUE, an OUTPUT parameter or the procedure's
	// status. nil discards them.
	ret:     proc(data: rawptr, value: Return_Value) -> bool,

	// Optional: once, when the last payload byte is framed, the SQL string,
	// `Params` and any TVP/bulk data may be freed or reused now. Not called for
	// skip/cancel or a request that fails before sending; `done` is then the
	// release point.
	sent:    proc(data: rawptr),

	// Required: exactly once; err is nil on success. `res` and its strings are
	// valid only inside this call.
	done:    proc(data: rawptr, res: Result, err: Error),
}

Handler :: union { Row_Handler, Typed_Handler, Cells_Handler }
```

`done` is the only required callback; `data` must outlive it. Every other
callback may be nil, and a nil one skips only itself: `columns` skips the
notification, `row` (on both row shapes) and `cells` discard the results (the
shape a batch that only needs `Result.affected` asks for), and `stream` drains a
streamed value without delivering it. A zero `Handler` (no member set) is
`.Invalid_Argument`.

Returning `false` from `columns`, `row`, `cells`, `stream` or `ret` stops the
request: the client skips the rest and finishes with `res.stopped = true` and no
error, the same way `bufio.Scanner` ends early.

`columns` fires once per result set, so a batch with several sets needs nothing
special: `set` indexes the batch and `Result.sets` says how many there were. A
batch with no result set (an `INSERT`, say) fires none of `columns`/`row`/`cells`;
only `ret`, `sent` and `done` run, with `Result.sets == 0`.

On both row paths a MAX value is read like any other value: copied into the
arena, which grows as needed. That is what lets `Row` and a mapped struct return
it. There is no chunk callback here; an unbounded value belongs on the cell
path, which streams it without materialising.

A mapped value, and the text and byte slices inside it, live in the request
arena until `done`; the value itself is zeroed and reused for the next row.

A `Row_Decoder` replaces the reflection mapper for that request and takes
precedence over `codec`. It is the escape hatch for hot structs and the place a
generated decoder would go; reflection stays the default because it needs no
code per type. No generator is planned unless hand-written decoders for hot
types become common, since it would need a build step and a syntax-only parser.

Its `bind` proc is the per-set hook: it receives the columns once, after
`columns`, and `decode` then walks `Row` positionally or switches on the indices
it stored — no name search per row. `fetch_all`/`each` run the same `bind`, so
there is no lazy first-row binding on any path. `decode` starts with
`dst := (^My_Row)(dst_any.data)`, a free reinterpretation; the decoder is
written once per type, and mapping is ordinary typed code (constant offsets, no
per-cell dispatch).

`data` is the caller's user data and must outlive `done`. In an HTTP handler
the idiomatic place for it is `http.context_add`, whose clone lives in the HTTP
request's transaction arena for exactly as long as the response does.

### Results

```odin
// Result is one request's totals, delivered to `done` and carried by `Rows` and
// the reflection results.
Result :: struct {
	affected: i64,             // the last DONE's row count
	rows:     int,             // rows delivered
	sets:     int,             // result sets seen
	stopped:  bool,            // a handler returned false
	errors:   []Server_Message, // the server's ERROR tokens, in order
}

// Return_Value is one RETURNVALUE token: an OUTPUT parameter, or the
// procedure's own return status when `output` is false.
Return_Value :: struct {
	name:   string,
	output: bool, // false for the procedure's return status
	status: i32,  // the value when !output
	cell:   Cell, // copied into the request arena
}
```

### Memory and lifetimes

Each request owns an arena created from the `allocator` passed to the call. The
client frees it after `done` returns: nothing leaks, and nothing outlives the
request by accident.

- `Column` and its name, `Result`, `Server_Message.text`, `Return_Value`, and every
  materialised `Row` (fixed cells, transcoded text, binary payloads) live in
  that arena.
- `Row_Handler.row`, `Typed_Handler.row`, `columns`, `ret` and `done` see that
  memory; it is valid during those callbacks and gone after `done`. If a row must
  outlive the callback, clone it into your own allocator.
- `Cells_Handler.cells` and `Cell` are views into the core's buffers: no
  allocation, valid only inside the callback.
- `data` is the caller's and is not freed by the client.
- The client and its buffers are allocated once in `client_make`; `Params`,
  `TVP` and `Bulk` own their memory from their own `*_init`/`*_make`
  allocator.

`Row` copies; `Cells` borrows. That is the whole trade: the row path is simpler
and safe to use for the duration of the callback, the cell path is the
zero-allocation hot path.

#### Arena friendliness

The result arena holds final data (columns, names, rows, payloads). That is big
by nature and is freed as a unit, which is exactly what an arena is good at. The
rule for everything else is: **do not allocate a large temporary and free it**,
because a free into an arena backing is a no-op and the memory stays until the
backing arena is reset.

The known cases and how they are handled:

- **Growing result arrays.** A `[dynamic]` of rows or sets doubles and frees the
  old block; under an arena that is up to 2x the result in dead memory. The
  builder is chunked: payloads are allocated as they arrive and the final
  `[]Row`/`[]T` arrays are allocated once at the end, so nothing large is freed.
- **Split rows.** A row that spans fills is reassembled in `transient` when one
  is given (freed after the row), otherwise in the request arena. The arena is
  freed as a unit at `done`.
- **TLS handshake and record state.** Protocol buffers are client-owned; the
  backend's handshake state belongs to the per-connection transport, not to a
  request, and is freed at close. It must not be allocated per request from a
  request arena.
- **Auth tokens.** NTLM tokens are tiny; a Kerberos token can be tens of KiB.
  It is allocated per round and is bounded, so it is small enough not to matter,
  but it never goes into the result arena.
- **Names and text transcoding.** They are written directly into the destination
  (the request arena for columns/row values, or the caller's buffer for
  `cell_text_into`); no temporary per name or per cell.
- **DNS results and diagnostics.** A handful of endpoints and a short error
  text; small.

#### Transient allocator

A large temporary that a request frees before `done` goes in `transient`
instead of the result arena, so it does not sit dead there. It is a required
parameter of `client_exec`/`client_rpc`/`client_rpc_id`, `fetch_rows`,
`fetch_all`, `fetch_sets`, `each` and `client_bulk`; a caller that does not care
about the distinction can pass `allocator` itself.

`transient` may be any allocator, including an arena. One bump arena passed as
both `allocator` and `transient` cannot free the transient — it stays until the
arena is reset — which is fine when the transient is small, and is why passing
the same arena on both is still correct. For the two lifetimes to be independent,
pass a separate temporary arena (reset between requests) or a real allocator.
This is the same rule `core:diff` documents for its `transient_allocator`, and
the context-free equivalent of Odin's `context.temp_allocator`.

### The pump

The client is a state machine over `nbio` operations:

```text
start(request)          -> exec/rpc, then send()
send()                  -> out_pending; nbio.send_poly; on sent: out_advance, send()
                           no output -> poll()
poll()                  -> cells -> handler callbacks; then on the event:
  NEED_IN               -> in_slot; nbio.recv_poly; on recv: in_advance, poll()
  NEED_OUT / SENT       -> send()
  NEED_PARAM            -> source.read; supply; send()
  AUTH                  -> first round: handler.open; next(state, round)
                           done ran inline -> auth; send()
                           else return; the later done ticks the pump
  TLS_START             -> transport.handshake; pull/feed until Ok; tls_started
  TLS_STOP              -> detach; tls_stopped   (login-only: no close_notify)
  METADATA / COLUMNS    -> cache columns; handler.columns after the last batch
  DONE / RETURN         -> handler.ret, accumulate affected
  ERROR / INFO          -> copy text into the request arena
  TOO_SMALL/FATAL/CLOSED-> finish with the error
  IDLE                  -> finish success; next queued request
```

Callbacks run on the loop thread that owns the client, inside a tick. They may
enqueue another request on the same client and cancel one; they must not destroy
the client or call `nbio.tick` recursively. The resolver's and handler's `done`
are the exception: they only record, and the pump resumes after the call that
started the operation returns, or from a tick if it finished elsewhere.

The handler union is resolved once when the request starts; the pump then calls
that shape's callbacks directly and skips the nil ones. A login's `open` runs at
its first AUTH event and its `close` whenever the login ends — success, error,
cancel, a routing redirect's second login, or `client_destroy`.

With a TLS transport the socket sees only ciphertext: `pull` supplies what to
send, `feed` consumes what arrives, and `put`/`get` carry the core's plaintext
(see "TLS").

### Cancellation and timeouts

| Situation | Behaviour |
|---|---|
| cancel a queued request | dropped; `done(..., .Cancelled)` |
| cancel the in-flight request | ATTENTION, rows suppressed, pump to `IDLE`; `done(..., .Cancelled)` |
| recv times out | cancel as above, then `done(..., .Timeout)` |
| send times out | the output may be partially written: condemn the connection, `done(..., .Timeout)` |
| handler returns `false` | skip the rest, pump to `IDLE`, `done` with `stopped = true` |

A receive timeout or a cancellation leaves the connection reusable (the drain
ends at `DONE_ATTN`). A send-side timeout or a protocol fault closes it; the
next request reconnects.

`Config.timeout` is the default per-request deadline; the client also arms an
`nbio.timeout` for the whole request, so a server that stops talking without a
socket error is still cancelled.

### Auth and routing

`Auth_Mode.SQL` sends the password in LOGIN7. `.External` runs one
`Auth_Handler` round per server request: `next` starts a round and `done`
delivers the token, inline or later from any thread. The client copies the token
before the exchange continues. A zero `next` with `.External` is
`.Invalid_Config` at the first request.

The package ships one mechanism inside `mssqlish` and one as a separate package:

- **NTLMv2 only (in `mssqlish`)** — `ntlm_handler(user, password, domain)`. MD4
  is implemented locally; MD5 and HMAC come from `core:crypto`; NTLMv1 (and its
  DES/RC4) is not implemented. It adds no link dependency. Session
  signing/sealing (RC4 + HMAC-MD5) is not implemented either; a server that
  demands it is not supported.
- **`mssqlish/kerberos`** — GSSAPI on Unix and SSPI on Windows:
  `kerberos.handler_make`, with the credential sources below (default cache,
  explicit ccache, keytab, principal+password) and SPNEGO. It is a separate
  package because it `foreign import`s GSSAPI/SSPI and must stay opt-in. A full
  Kerberos implementation is out of scope; this wraps the platform's.

Both implement `Auth_Handler`. It is a procedure table shaped like
`DNS_Resolver`: the handler owns whatever threads or native mechanism a round
needs, and the client only ever sees a token.

```odin
// Auth_Handler_Feature is what a handler can do; `Async` is the one flag that
// changes how the client calls it.
Auth_Handler_Feature :: enum {
	Async, // next returns immediately; done fires later
}
// Auth_Handler_Features is the set of things an auth handler can do.
Auth_Handler_Features :: distinct bit_set[Auth_Handler_Feature]

// Auth_Round is one round of the exchange. `server_token` is empty on the first
// round and stays valid until `done` is called, so the handler may hold it
// across an asynchronous step. `user` belongs to the client and is handed back
// to `done` unchanged. `done` only records the token and returns; the client
// resumes the pump on its loop, never inside the handler's frame.
Auth_Round :: struct {
	server_token: []byte,
	user:         rawptr,
	done:         proc(user: rawptr, token: []byte, err: Auth_Error),
}

// Auth_Handler answers one login's rounds with tokens (NTLMv2, Kerberos, ...).
// `open` creates that login's state and `close` frees it when the login ends,
// however it ends; both are optional, and a stateless handler leaves them nil.
// `next` answers one round and must call `done` exactly once — inline before
// returning, or later from any thread. The token passed to `done` is borrowed
// until `done` returns; the client copies it before it goes any further.
Auth_Handler :: struct {
	data:     rawptr, // the handler's own state
	features: Auth_Handler_Features,
	open:     proc(data: rawptr) -> (state: rawptr, err: Auth_Error),
	next:     proc(data: rawptr, state: rawptr, round: Auth_Round),
	close:    proc(data: rawptr, state: rawptr),
}
```

A handler may be copied into every client of a pool: `data` is shared and
`open` gives each login its own state. That is what lets the Kerberos handler
keep one credential (and its ccache) for the process while every connection
logs in with its own GSS context. `open` runs on the loop and must not block —
the expensive credential acquisition belongs in `handler_make` — and an error
from it ends the login with no `close`, since there is no state to free. `close`
runs when the login ends, success or not, including a cancel, a `client_destroy`
and a routing redirect that starts a new login.

`Async` has the same meaning as on a resolver: `next` returns immediately and
`done` fires later from any thread (the client re-posts it onto its loop),
whereas without it the client calls `next` on the loop and a slow round stalls
the loop. `ntlm_handler` does not set it — NTLMv2 is local and answers inline.
The Kerberos handler does: `gss_init_sec_context` may talk to a KDC, so each
round runs on a `core:thread.Pool` the handler owns (`pool = nil` lets it create
one); the pool may be shared with the resolver or any other handler.

`done` follows the same rule as a lookup's: it records the token and returns.
An inline `done` means the pump continues after `next` returns, not inside it,
so an inline NTLM round does not nest the rest of the login under `next`'s
frame; a round that answers late resumes through a loop tick.

The client bounds the exchange (the same limit the core applies) and treats a
second `done` as a programming error.

One `next` covers all three implementations. An inline handler calls `done`
before returning and its frame ends there; an async handler returns immediately
and keeps its continuation in its own state; a handler that blocks on the
current thread calls `done` after the blocking call, before returning. There is
no second blocking entry point because the client runs on nbio and a round may
never park the loop.

A round outlives a timed-out or cancelled request: the client keeps the
`server_token` it handed the handler, and the state the round needs, alive until
`done` has fired, then drops a late token. `client_destroy` returns only after
every outstanding round has answered. That is why `done` must fire exactly once,
error included, and why a round cannot be abandoned silently.

There is no round cancel, and none is needed. The mechanism bounds its own KDC
exchange (krb5's KDC timeout and retry policy, the SSPI equivalent), and the
only thing a caller could do — delete the context — is not safe while
`gss_init_sec_context`/`InitializeSecurityContext` is running on it. A request's
deadline ends the request; the round answers, and the token is dropped if it is
late.

```odin
cfg.auth = .External
cfg.auth_handler = ntlm_handler(user = cfg.user, password = cfg.password, domain = "CORP")
// or
h, err := kerberos.handler_make({
	spn       = "MSSQLSvc/db.example.com:1433@CORP.EXAMPLE.COM",
	keytab    = "/etc/mssqlish/sql.keytab",
	principal = "svc_tds@CORP.EXAMPLE.COM",
	ccache    = "FILE:/run/mssqlish/krb5cc",
}, allocator)
if err != nil { /* ... */ }
defer kerberos.handler_destroy(&h)
cfg.auth_handler = h.auth
```

#### Kerberos credentials

```odin
// Config names one Kerberos identity. The credential source is the default
// cache, ccache, keytab (with principal), or principal+password; a keytab may
// also name a ccache to keep the TGT it acquires in.
Config :: struct {
	// The service principal: MSSQLSvc/<host>:<port>, optionally "@REALM".
	// A name without a realm takes the default realm from krb5.conf / DNS.
	spn: string,

	// Credential sources. All empty uses the process's default ccache
	// (KRB5CCNAME and krb5.conf).
	ccache:    string, // "FILE:/run/mssqlish/krb5cc", "MEMORY:mssqlish", "KCM:0", ...
	keytab:    string, // a keytab file; requires principal
	principal: string, // "svc_tds@REALM", or "svc_tds" for the default realm
	password:  string, // with principal; mutually exclusive with keytab

	pool: ^thread.Pool, // rounds run here; nil creates one
}

// Handler is one identity's credential. Its auth field may be copied into every
// client of a pool: the credential is shared, each login gets its own context.
Handler :: struct { auth: mssqlish.Auth_Handler }

// handler_make acquires the credential — reads the ccache, may ask the KDC for a
// TGT from the keytab — so call it at startup, not per request.
handler_make    :: proc(cfg: Config, allocator: mem.Allocator) -> (h: Handler, err: mssqlish.Error)
// handler_destroy once every client that used h is gone.
handler_destroy :: proc(h: ^Handler)
```

| `keytab` | `ccache` | `principal`+`password` | Credential |
|---|---|---|---|
| — | — | — | `gss_acquire_cred` on the default cache |
| — | set | — | `gss_acquire_cred_from({ccache})` |
| set | optional | — | `gss_acquire_cred_from({client_keytab, ccache?})`; the keytab rebuilds the TGT, the cache keeps it |
| — | — | set | `gss_acquire_cred_with_password`; no ccache is written |

A **keytab is not a password and not a ticket**: it holds the account's
long-term key (kvno + enctype + key) per principal. Acquiring a TGT from it is
an AS exchange — the client sends a pre-authenticated AS-REQ (PA-ENC-TIMESTAMP
encrypted with that key) and the KDC answers with a TGT encrypted with the same
key, which the client decrypts; that proves the key without sending a password.
Service tickets come from the TGT in the ccache, so the keytab is used again
only when the TGT is missing or expired. A password change bumps the kvno and
makes the keytab stale, and the file is as sensitive as the password itself.

A ccache next to a keytab is what makes a long-running service work: the cache
holds the TGT, so most connections never touch the keytab, and the credential
references the cache, so a cache refreshed by `kinit`/`k5start` is picked up
without rebuilding the handler. `MEMORY:` dies with the process; `FILE:`, `DIR:`,
`KCM:` and `KEYRING:` survive it, and an external renewer can share one with the
process.

A name with no `@REALM` takes the default realm from `krb5.conf`/DNS. Put
`@REALM` in `spn` and in `principal` when they differ — the service realm and
the client's realm are independent in a cross-realm setup, which is why there is
no single `realm` field. `spn` is required: the package does not see the
client's host, so it cannot derive `MSSQLSvc/<host>:<port>`, and an IP literal
is not a Kerberos name. On Windows there is no keytab or ccache —
the logon session is the source, or an explicit principal+password through
`SEC_WINNT_AUTH_IDENTITY` — so setting `keytab` or `ccache` there is
`.Unsupported` from `handler_make`. Validation happens there too: keytab without
principal, password together with keytab, and an unreadable keytab or ccache
fail with `Driver_Error.Invalid_Argument` or `Auth_Error{.Credentials}` before
any connection exists.

The POSIX side uses `gss_acquire_cred_from` (cred-store keys `ccache` and
`client_keytab`, as the krb5 mechanism names them), which lives in the same
GSSAPI extensions header as `gss_acquire_cred_with_password`, so the build
requirement does not grow. `handler_make` acquires the credential once;
`open` creates the per-login `gss_ctx_id_t`, `next` runs
`gss_init_sec_context` on the pool, and `close` deletes the context.

Delegation is not requested. A login needs the user's service ticket for
`MSSQLSvc/...` and nothing else; `GSS_C_DELEG_FLAG` (SSPI's
`ISC_REQ_DELEGATE`) instead puts a forwarded TGT in the AP-REQ so the *server*
can impersonate the user against other services. The concrete case is a linked
server reached with the **login's current security context**: the second hop
needs the user's identity, and unconstrained or constrained (S4U2Proxy)
delegation then needs the client's forwardable TGT. It is a server-side
configuration first — Trusted for Delegation / AllowedToDelegateTo or RBCD, and
protocol transition (`S4U2Self`) replaces the forwarded TGT with evidence the
front end obtains itself — so the client flag is the last piece, not the first.
With a keytab the forwarded TGT would be the service account's, which is rarely
wanted. If a deployment still needs classic delegation from this client, it is
an opt-in `Config.delegate` that sets the initiator flag.

`Config.routing = .Follow` closes, dials the alternate host/port and restarts
login (at most two hops). `.Report` finishes the request with
`Driver_Error.Routing` and leaves the decision to the caller.

### Example: inside an HTTP handler

```odin
import http "core:http/server"

Job :: struct {
	ctx:    ^http.Ctx,
	client: ^mssqlish.Client,
	id:     mssqlish.Request_ID,
	users:  [dynamic]User,
}

handle_users :: proc(ctx: ^http.Ctx) {
	job := http.context_add(ctx, Job{ctx = ctx, client = db})

	// If the response ends before the query does (client disconnected, timeout),
	// cancel it. This is a no-op once the request has finished.
	http.response_defer(ctx, proc(ctx: ^http.Ctx, job: ^Job) {
		if job.id != 0 {
			mssqlish.client_cancel(job.client, job.id)
		}
	}, job)

	id, err := mssqlish.client_exec(job.client, "SELECT id, name FROM users", mssqlish.Row_Handler{
		data = job,
		row = proc(data: rawptr, set: int, row: mssqlish.Row) -> bool {
			job := (^Job)(data)
			r := row
			user: User
			for {
				cell, ok := mssqlish.row_next(&r)
				if !ok { break }
				switch cell.index {
				case 0: user.id = mssqlish.cell_int(cell)
				case 1: user.name = string(cell.raw)
				}
			}
			append(&job.users, user)
			return true
		},
		done = proc(data: rawptr, res: mssqlish.Result, err: mssqlish.Error) {
			job := (^Job)(data)
			if err != nil {
				job.ctx.res.status = .Internal_Server_Error
				http.respond_plain(job.ctx, "query failed")
				return
			}
			http.respond_json(job.ctx, job.users)
		},
	}, http.transaction_allocator(ctx), http.transaction_allocator(ctx))
	if err != nil {
		ctx.res.status = .Service_Unavailable
		http.respond_plain(ctx, "database busy")
		return
	}
	job.id = id
}
```

The HTTP handler and the database callbacks run on the same loop thread, so
`client_exec` is called directly. If a handler is itself running on a worker
thread, post the call back with `nbio.next_tick_poly(job, start_query,
l = job.loop)` — the same rule as `core/http/server`'s `worker_pool` example.

### Parallel requests

A `Client` is one connection and runs one request at a time; its queue is FIFO.
For concurrency, create one `Client` per connection, all on the same loop, and
hand them out per request. Each client owns its buffers, so N clients cost N
times the buffer defaults. A `Pool` is the managed form of exactly this for one
loop: it creates, sizes, resets and retires those clients for you.

## TLS

The C core is transport-agnostic: it emits `TLS_START` (and `TLS_STOP` for
`.Login_Only`) and the wrapper handshakes and encrypts around it. `mssqlish`
defines the record pump a `TLS_Transport` implements, and a `TLS_Backend` is a
procedure table that builds one for a connection. The shipped backends are
non-blocking and need no worker threads.

```odin
// TLS_Transport_Status is where the record pump needs the socket next, or that
// the peer closed. `Need_Read`/`Need_Write` mean "feed the socket" and "send
// what pull produced", then call again.
TLS_Transport_Status :: enum {
	Ok,         // the handshake finished or data is available
	Need_Read,  // feed the socket
	Need_Write, // send what pull produced
	Closed,     // the peer sent close_notify
}

// TLS_Transport is one connection's TLS record pump. The client routes every
// byte between the core and the socket through put/get, so the core only ever
// sees plaintext.
TLS_Transport :: struct {
	impl: rawptr, // the transport's own state
	features: TLS_Features,
	// Advance the handshake.
	handshake: proc(impl: rawptr) -> (status: TLS_Transport_Status, err: Error),
	// Ciphertext to send: handshake records or application records.
	pull: proc(impl: rawptr, dst: []byte) -> (n: int, status: TLS_Transport_Status, err: Error),
	// Ciphertext received from the socket.
	feed: proc(impl: rawptr, src: []byte) -> (consumed: int, status: TLS_Transport_Status, err: Error),
	// Application plaintext to encrypt.
	put: proc(impl: rawptr, src: []byte) -> (consumed: int, status: TLS_Transport_Status, err: Error),
	// Decrypted application plaintext for the core.
	get: proc(impl: rawptr, dst: []byte) -> (n: int, status: TLS_Transport_Status, err: Error),
	shutdown: proc(impl: rawptr) -> (status: TLS_Transport_Status, err: Error),
	destroy:  proc(impl: rawptr),
}
```

`Need_Read` and `Need_Write` mean "feed the socket" and "send what `pull`
produced", then call again; `Ok` means the handshake finished or application
data is available; `Closed` means close_notify. The client routes every byte
between the core and the socket through `put`/`get`, so the core only ever sees
plaintext.

| Constructor | Platforms | How | Features |
|---|---|---|---|
| `openssl_backend()` | Linux, BSD, macOS | memory BIOs, `SSL_do_handshake`/`SSL_read`/`SSL_write` | TLS 1.2/1.3, SNI, Detach, client certs, custom roots, trust-all |
| `schannel_backend()` | Windows | SSPI `InitializeSecurityContext` + `EncryptMessage` | TLS 1.2/1.3, SNI, Detach, client certs, custom roots, trust-all |
| `secure_transport_backend()` | macOS | `SSLHandshake`/`SSLRead`/`SSLWrite` I/O callbacks | TLS 1.2/1.3, SNI, Detach, client certs, custom roots, trust-all |

OpenSSL can link the system library or a vendored build. SChannel and Secure
Transport need bindings that `mssqlish` declares itself: Odin ships none, and the
macOS `Security` package carries only the callback typedefs.

`core:crypto/tls` is deliberately not a backend: it is TLS 1.3 only (SQL Server
commonly negotiates 1.2), takes a `net.TCP_Socket` and runs worker threads, and
closes the fd on `close` with no way to detach it.

`auto_backend(required)` returns `platform_backend()` (OpenSSL, SChannel or
Secure Transport, whichever is built) when it satisfies `required`; no platform
backend, or one missing a required feature, is `.Unsupported`.

`tls_make` checks `TLS_Config` against the backend's `TLS_Features`
before any I/O: `client_cert` needs `Client_Cert`, a custom `store` or
`trusted_roots` needs `Custom_Roots`, `trust_all` needs `Trust_All`, and
`.Login_Only` needs `Detach`. A missing feature is `.Unsupported` before a
socket is opened. The backend's `make` validates again, so a bad combination
fails even if the preflight was skipped.

The modes map onto the core's events:

- `.Strict` — the handshake happens *before* PRELOGIN, with TLS 1.3 and ALPN
  `tds/8.0`; the whole session is inside TLS. The core emits `TLS_START`
  immediately; the backend must offer the ALPN protocol.
- `.Required` — handshake after PRELOGIN and stay encrypted.
- `.Optional` — handshake only when PRELOGIN says the server requires it.
- `.Login_Only` — handshake after PRELOGIN, encrypt the Login7 message (every
  packet it spans), then detach as soon as the last is on the wire: the
  server's login response is already plaintext and no close_notify is
  exchanged. The socket continues plaintext. A backend that cannot detach
  answers `.Unsupported` for this mode.
- `.None` — no transport; the socket carries plaintext.

Verification uses the backend's system roots by default; `TLS_Config.store`
supplies a `core:crypto/cert_store`, and `trusted_roots` supplies PEM roots
when there is no store. `trust_all` disables verification and exists for the
test suite only. Client certificates come from `TLS_Config.client_cert` (PEM
chain plus key); a backend without `Client_Cert` refuses them before the
handshake.

At `TLS_START` the client opens the transport, pumps `handshake`/`pull`/`feed`
until `Ok`, calls the core's `tls_started`, and from then on seals and opens
every byte. In `.Login_Only` the only sealed bytes are the Login7 message: at
`TLS_STOP` the client drops the transport and calls `tls_stopped` — no
close_notify, because the server has already switched to plaintext for its login
response. `TLS_STOP` does not occur for `.Required`/`.Strict`; `shutdown`
(close_notify) is the teardown when such a connection closes.

Because `TLS_STOP` fires as soon as the whole Login7 message is written, a
correct driver has no post-handshake plaintext buffered to hand back; at most it
discards a stray post-handshake control record (a TLS 1.3 session ticket). OpenSSL memory BIOs
make that free, and SChannel reports it as `SECBUFFER_EXTRA`.

## Rows and values

```odin
// Encoding is how a text column's bytes are encoded. `Codepage` means the
// column's SQL Server code page, the number in `Column.codepage`; `Binary` is a
// non-text column. The values match the core's ABI codes, so the binding is a
// cast.
Encoding :: enum u8 {
	Binary,   // a non-text column
	UTF8,     // UTF-8 text
	UCS2,     // UTF-16LE text
	Codepage, // the column's code page
}

// UDT_Name is a CLR type's name: `db`, `schema` and `type`, plus the assembly
// the type lives in when it comes from a column. Every part is UTF-8 in the
// request arena, and a part the server omitted is empty. A parameter sends
// db/schema/type only — SQL Server resolves the type — and an empty db means the
// session's current database.
UDT_Name :: struct {
	db:       string,
	schema:   string,
	type:     string,
	assembly: string,
}

// Column is one result column's metadata, valid from `columns` until `done`.
// `kind` says how to read a cell, `tds_type` is the wire type code, and
// `encoding`/`codepage`/`collation` are what text is encoded with.
Column :: struct {
	name:      string, // UTF-8; owned by the request arena
	kind:      Cell_Kind,
	tds_type:  u8,
	elem:      int,    // fixed: cell bytes; var: 8
	max_len:   int,    // the declared length; 0xFFFF for a MAX type
	scale:     u8,     // the decimal scale
	precision: u8,     // the decimal precision
	nullable:  bool,
	encoding:  Encoding,
	codepage:  u16,
	collation: [5]u8,  // the raw collation bytes
	udt:       UDT_Name, // db, schema, type, assembly; empty for other columns
}

// Cell_Kind is how a cell's bytes are laid out: `Fixed` is the value itself,
// `Var` is an 8-byte reference into `input` (or a stream marker).
Cell_Kind :: enum u8 {
	Fixed, // the value itself
	Var,   // an 8-byte reference into `input`
}

// Cell is one value of one row. It is not a tagged union: `column` says how to
// read `raw`, and the `cell_*` accessor matching that kind is the reader.
Cell :: struct {
	column:   ^Column, // how to read raw
	index:    int,
	null:     bool,    // SQL NULL; the readers return the zero value
	streamed: bool,    // a MAX value arriving in `stream` chunks
	// In a Cells cursor this is the wire value: borrowed, valid only inside
	// the callback. In a Row it is the materialised copy: UTF-8 for a text
	// column, raw bytes for a binary one, owned by the request arena.
	raw:      []byte,
}

// Zero-copy: a cursor over the cells of one fill. Nothing is allocated and a
// row may continue into the next cursor.
Cells :: struct { /* fill cursor */ }
cells_next :: proc(c: ^Cells) -> (cell: Cell, ok: bool)

// Materialised: every value, including text and binary payloads, is already a
// copy in the request arena.
Row :: struct { /* row number, cursor */ }
row_next    :: proc(r: ^Row) -> (cell: Cell, ok: bool)
row_columns :: proc(r: ^Row) -> []Column
```

`cells` is the zero-allocation path: `cells_next` returns views into the core's
`values` buffer and, for text, the wire encoding (UTF-16LE or a code page), so
use `cell_text_into` or `cell_bytes` and do not keep the slices. `row` is the
simple path: `row_next` returns a self-contained row whose text is already
UTF-8, so `string(cell.raw)` is the value; it copies every value (a MAX included)
into the request arena, which grows as needed. A row that spans fills is
reassembled in the same arena.

The public scalar types (the 16-byte ABI mirrors stay private to the bindings):

```odin
// The SQL Server scalar types, spelled as the server spells them.
Date :: struct { year: i16, month, day: u8 }
Time :: struct { seconds, fraction: u32 } // fraction in 100 ns units
DateTime2      :: struct { date: Date, time: Time }
DateTimeOffset :: struct { utc: DateTime2, offset_minutes: i32 }
Decimal :: struct { lo, hi: u64, precision: u8, scale: u8 }
UUID :: distinct [16]u8
XML  :: distinct string
```

`cell_decimal` fills `precision` and `scale` from the column, so a value carries
the scale its digits need; the same value can be sent back as a parameter.

```odin
// The cell readers. Pick the one for the column's kind; a NULL reads as the
// zero value, so check `cell.null` first when it matters.

cell_bool    :: proc(c: Cell) -> bool
cell_int     :: proc(c: Cell) -> i64
cell_uint    :: proc(c: Cell) -> u64
cell_float   :: proc(c: Cell) -> f64
cell_decimal :: proc(c: Cell) -> Decimal
cell_date    :: proc(c: Cell) -> Date
cell_time    :: proc(c: Cell) -> Time
cell_datetime     :: proc(c: Cell) -> DateTime2
cell_datetimeoffset :: proc(c: Cell) -> DateTimeOffset
cell_uuid    :: proc(c: Cell) -> UUID

cell_bytes   :: proc(c: Cell) -> []byte // raw bytes; a view in Cells, a copy in Row
cell_text_into :: proc(c: Cell, dst: []byte) -> (v: string, err: Error) // no allocation
```

A NULL cell is the zero value (empty for `cell_bytes` and `cell_text_into`);
check `cell.null` when it matters.

`cell_text_into` transcodes with the column's own collation: UTF-16LE (nchar,
nvarchar) or the column's code page (char, varchar) to UTF-8, into `dst`. A
value already in UTF-8 is copied. Binary columns answer `.Not_Text`;
`cell_bytes` is their path. In a `Row` the text is already UTF-8, so
`string(cell.raw)` is the common case.

### Streamed values

On the `cells` path a `MAX` value (or a legacy `text`/`image`) arrives as a
stream marker: `Cell.streamed` is set and `raw` is empty, and
`Cells_Handler.stream` receives its bytes in chunks; text is transcoded to
UTF-8, binary is raw. Chunks are not retained: consume or copy them inside the
callback. The row path never streams: it copies a MAX value into the request
arena too, which grows as needed, so a value with no bound is materialised in
full; the cell path is where an unbounded value streams.

### Materialised rows

```odin
// Result_Set is one result set of a materialised multi-set result.
Result_Set :: struct {
	columns: []Column,
	rows:    []Row, // materialised, each valid until rows_destroy
}

// Rows is the owned, copying form of a whole batch: one set per result set, in
// wire order, plus the request's totals. Its arena lives until rows_destroy.
Rows :: struct {
	sets:   []Result_Set, // one per result set, in order
	result: Result,
	// private: the arena that owns sets, columns and rows
}
rows_destroy :: proc(rows: ^Rows)

fetch_rows :: proc(
	c: ^Client,
	sql: string,
	data: rawptr,
	cb: proc(data: rawptr, rows: Rows, err: Error),
	allocator: mem.Allocator,
	transient: mem.Allocator,
	timeout: Maybe(time.Duration) = nil,
) -> (id: Request_ID, err: Error)
```

`fetch_rows` is the owned, copying path: it runs the batch, materialises every
row of every result set the way `Row_Handler.row` does, and calls back once with
a `Result_Set` per set (its own columns and rows, in wire order) and the request's
`Result`. The returned value owns an arena created from `allocator`; unlike
`client_exec`, the client does not free it at `done`, so `rows_destroy` is the
caller's job (safe on a zero value, so call it on the error path too).
`row_next` works on these rows and they stay valid until `rows_destroy`.

The sets can differ arbitrarily in columns and width; the dynamic form needs no
type list. The typed form for multiple sets is `mssqlish.fetch_sets` with a
struct of slices, below.

One allocator is enough: the same arena backs the sets and the transient work
of the request. The builder is chunked, so no large temporary block is freed
(see "Arena friendliness" above); the result data is the only thing the arena
holds. A large transient that must be freed before `done` goes in the
`transient` allocator (see "Transient allocator").

The statement is borrowed until the callback fires (by then it has been sent).
This form is for a SQL batch; a procedure result uses a handler (`Row_Handler`
or `Cells_Handler`), or the reflection form below (`fetch_all`/`fetch_sets`),
which carries parameters.

## Parameters

The builder owns the values you add; the client does not copy the `Params`, it
borrows them until `sent`.

```odin
// SQL_Kind is the SQL Server type a parameter, TVP column or bulk column is
// declared as. It is not the wire type code; the client maps it.
SQL_Kind :: enum u8 {
	Bit,              // bit
	Tinyint,          // tinyint (unsigned 8-bit)
	Smallint,         // smallint
	Int,              // int
	Bigint,           // bigint
	Real,             // real (f32)
	Float,            // float (f64)
	NVarchar,         // nvarchar
	VarBinary,        // varbinary
	UniqueIdentifier, // uniqueidentifier
	Decimal,          // decimal
	Money,            // money
	Date,             // date
	Time,             // time
	DateTime2,        // datetime2
	DateTimeOffset,   // datetimeoffset
	XML,              // xml
	UDT,              // CLR UDT
	SQL_Variant,      // sql_variant
	Table,            // table (a TVP)
}

// Params builds one procedure call's parameters. The client borrows the struct
// and everything it points at until `sent`.
Params :: struct { /* opaque */ }

params_init    :: proc(allocator: mem.Allocator) -> (p: ^Params, err: Error)
params_destroy :: proc(p: ^Params)
params_len     :: proc(p: ^Params) -> int

param        :: proc(p: ^Params, name: string, value: any) -> (err: Error)
param_output :: proc(p: ^Params, name: string, value: any, max_len: u16 = 0) -> (err: Error)
param_null   :: proc(p: ^Params, name: string, kind: SQL_Kind, max_len := 0) -> (err: Error)

// Param_Source pulls one streamed parameter's bytes. `read` runs on the loop,
// so it must not block.
Param_Source :: struct {
	data:  rawptr, // passed to read
	total: u64,    // NVARCHAR/XML in UTF-16 units, VARBINARY/UDT in bytes
	read:  proc(data: rawptr, dst: []byte) -> (n: int, more: bool, err: Error),
}
param_stream :: proc(p: ^Params, name: string, kind: SQL_Kind, source: Param_Source, max_len: u16 = 0) -> (err: Error)

// UDT is a CLR type's value as a parameter: the type it is, and its bytes in
// that type's own serialization.
UDT :: struct {
	type:  UDT_Name,
	value: []byte,
}

// SQL_Variant is a sql_variant parameter's content: one scalar, sent with the
// variant's own type and properties. A variant cannot hold text, xml, image or
// another variant, so those are rejected.
SQL_Variant :: struct {
	value: any,
}
```

`param` switches on the dynamic type:

| Odin value | SQL kind |
|---|---|
| `bool` | bit |
| `u8` | tinyint (0..255) |
| `i8`, `i16` | smallint |
| `u16`, `i32` | int |
| `u32`, `i64` | bigint |
| `u64` | decimal(20,0), the only type that holds all of it |
| `f32` | real |
| `f64` | float |
| `string` | nvarchar |
| `[]byte` | varbinary |
| `Decimal` | decimal (its own precision/scale) |
| `Date`, `Time`, `DateTime2`, `DateTimeOffset` | their SQL types |
| `UUID` (`distinct [16]u8`) | uniqueidentifier |
| `XML` (`distinct string`) | xml |
| `UDT` | CLR UDT |
| `SQL_Variant` | sql_variant |
| `TVP` (via `param_table`) | table |

For a `NULL` the declared type must be named, hence `param_null`. An OUTPUT
parameter is `param_output` with an initial value. A streamed value declares its
total and is pulled chunk by chunk through `Param_Source.read`; the source runs
on the loop, so it must not block. A source whose bytes come from a blocking
call reads ahead on its own thread and hands over what is buffered; the client
never waits for a chunk.

Every request goes out as a parameterized `sp_executesql` batch, whose plans the
server caches and shares. An explicit `sp_prepare`/`sp_execute` handle is not
exposed: it is per connection, so a pool-level cache would hold one plan per
connection, and it is deferred until there is a reason for it.

## TVP and bulk

```odin
// TVP is one table-valued parameter: its type name, its columns, then the
// columnar values. The client borrows it until `sent`.
TVP :: struct { /* opaque */ }
tvp_init    :: proc(schema, type_name: string, allocator: mem.Allocator) -> (t: ^TVP, err: Error)
tvp_column  :: proc(t: ^TVP, name: string, kind: SQL_Kind, nullable: bool, max_len := 0) -> (err: Error)
tvp_values  :: proc(t: ^TVP, column: int, values: any, nulls: []byte = nil) -> (err: Error)
tvp_rows    :: proc(t: ^TVP, count: int) -> (err: Error)
tvp_destroy :: proc(t: ^TVP)
param_table :: proc(p: ^Params, name: string, t: ^TVP) -> (err: Error)

// Bulk is one bulk-copy stream: its destination, its columns and its options.
Bulk :: struct { /* opaque */ }
// Bulk_Option is one flag of the INSERT BULK hint. KEEP_NULLS is implied; a
// NULL you encoded is stored as NULL. Replace_Nulls drops KEEP_NULLS, so the
// server applies the column defaults instead.
Bulk_Option :: enum {
	Check_Constraints, // WITH CHECK_CONSTRAINTS
	TabLock,           // TABLOCK
	Fire_Triggers,     // FIRE_TRIGGERS
	Replace_Nulls,     // drop KEEP_NULLS; column defaults apply
}

bulk_init    :: proc(table: string, options: bit_set[Bulk_Option] = {}, allocator: mem.Allocator) -> (b: ^Bulk, err: Error)
bulk_column  :: proc(b: ^Bulk, name: string, kind: SQL_Kind, nullable: bool, max_len := 0) -> (err: Error)
bulk_destroy :: proc(b: ^Bulk)

// Bulk_Source produces the bulk rows in chunks. `next` runs on the loop, so it
// must not block.
Bulk_Source :: struct {
	data: rawptr, // passed to next
	// Fill the next chunk's column arrays; return 0 rows for "no more".
	next: proc(data: rawptr, b: ^Bulk) -> (rows: int, err: Error),
}
client_bulk :: proc(c: ^Client, b: ^Bulk, source: Bulk_Source, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (id: Request_ID, err: Error)
```

`tvp_values` takes a slice whose element type matches the column kind
(`[]i64`, `[]bool`, `[]string`, `[][]byte`, `[]Decimal`, …); a `nulls` bitmap
of `(rows+7)/8` bytes marks SQL NULLs. `kind` is a SQL kind, not a C wire code.
The bulk source runs on the loop and must not block, and it follows the same
rule as `Param_Source`: a blocking producer reads ahead on another thread. The
reflection layer does not map TVP or bulk from structs: they are built with the
dynamic builders above, and typed mapping for them is not part of the first
version.

## Reflection mapping

The reflection layer maps result sets to structs (one type per set) and a
struct/slice to `sp_executesql` parameters. `fetch_all` fills the first set;
`fetch_sets` fills a struct whose slice fields are the sets, in declaration
order. The streaming form is `Typed_Handler`, which maps each result set into
its own run-time struct as the rows arrive; `each` is its generic convenience.
The style is borrowed from `core:encoding/json` (struct tags, `reflect`, an error
union, `Maybe`), but the package does not import or use JSON.

A `Typed_Set` (one per result set) is only known at run time, so its mapping is
resolved at run time — but once per result set, not per row. When `columns` fires,
the struct's fields come from `reflect.struct_fields_zipped`, each column is
matched to its field (name or `tds:` tag), and the field's offset and a writer
for its type are stored in the set's plan. A row then applies that plan: one
store per cell, plus the arena allocation and transcoding for text and binary.
The generic forms (`fetch_all`, `fetch_sets`, `each`) know `T` at compile time
and can specialize the writer, but they build the same plan.

`Typed_Handler.sets` is indexed by the result set's position: set `i` uses
`sets[i]`, repeated when the shape is the same. A set past the slice, or an
entry whose `row_type` is zero, is consumed and ignored (its `columns` still
fires); extra entries past the number of sets are ignored. The count is not
known until the sets arrive, so the mismatch is not an error.

```odin
// Mapping_Error is why a reflection mapping failed.
Mapping_Error :: enum u8 {
	Missing_Column,       // a field has no column of that name
	Unexpected_Null,      // NULL into a non-Maybe field
	Overflow,             // the value does not fit the field
	No_Result_Set,        // fetch_all got no set to fill T from
	Missing_Result_Set,   // fetch_sets got fewer sets than struct fields
	Missing_Return_Value, // a field has no RETURNVALUE
	Type_Mismatch,        // the column's type does not fit the field
	Scale_Mismatch,       // the decimal scale does not fit
	Unsupported_Type,     // no mapping for the field's type
}

// One result set, owned by the value. rows and their strings live in an arena
// made from the allocator passed to fetch_all; fetched_destroy frees it.
Fetched :: struct($T: typeid) {
	rows:   []T,
	result: Result,
	// private arena
}
fetched_destroy :: proc(f: ^Fetched($T))

// Several result sets, each mapped into the slice field of S at the same
// position. Every field must be []T, or Maybe([]T) for a set that may be
// absent. Extra sets are consumed and ignored.
Fetched_Sets :: struct($S: typeid) {
	sets:   S,
	result: Result,
	// private arena
}
fetched_sets_destroy :: proc(f: ^Fetched_Sets($S))

// Maps the first result set into T; extra sets are consumed and ignored.
fetch_all :: proc(
	c: ^Client,
	$T: typeid,
	statement: string,
	data: rawptr,
	cb: proc(data: rawptr, f: Fetched(T), err: Error),
	allocator: mem.Allocator,
	transient: mem.Allocator,
	args: any = nil,
	codec: any = nil,
	decode: Row_Decoder = {},
	timeout: Maybe(time.Duration) = nil,
) -> (id: Request_ID, err: Error)

// Maps result set i into field i of S, by declaration order only (no per-set
// tag or name). A missing non-Maybe field is `.Missing_Result_Set`; extra sets
// are consumed and ignored.
fetch_sets :: proc(
	c: ^Client,
	$S: typeid,
	statement: string,
	data: rawptr,
	cb: proc(data: rawptr, f: Fetched_Sets(S), err: Error),
	allocator: mem.Allocator,
	transient: mem.Allocator,
	args: any = nil,
	codec: any = nil,
	timeout: Maybe(time.Duration) = nil,
) -> (id: Request_ID, err: Error)

// One row at a time into a reusable T, from the first result set: the generic
// convenience over Typed_Handler. Its arena comes from `allocator` and is reset
// per row, so the value and its strings are valid until the next callback.
each :: proc(
	c: ^Client,
	$T: typeid,
	statement: string,
	data: rawptr,
	row: proc(data: rawptr, value: ^T) -> bool,
	done: proc(data: rawptr, res: Result, err: Error),
	allocator: mem.Allocator,
	transient: mem.Allocator,
	args: any = nil,
	codec: any = nil,
	decode: Row_Decoder = {},
	timeout: Maybe(time.Duration) = nil,
) -> (id: Request_ID, err: Error)
```

`fetch_sets` has no `decode`: each set has its own type, so a single full-row
decoder cannot apply. Use a codec there, or one request per set.

### Mapping

Rows: a struct field is matched to a column **case-insensitively** by the
field's name, or by its `tds:"Name"` tag; `tds:"-"` ignores the field. A field
with no column is `.Missing_Column`; extra columns are ignored. Columns may
arrive in any order.

Result sets: in `fetch_sets`, each field of the outer struct is one set, in
declaration order and only by declaration order — there is no per-set tag or
name. The field type is `[]T` (or `Maybe([]T)` when the set may be absent);
extra sets beyond the fields are consumed and ignored. Only `Result.affected`
(the last DONE's row count) is exposed, not a count per set.

Parameters: each field of `args` is a parameter `@<field>` (or `@<tag>`), and
the `sp_executesql` declaration is derived from the field's type; a
`tds_decl:"varchar(100)"` tag on the field overrides it. A `[]any` argument is
`@p1`, `@p2`, … in order. `Maybe(T)` is NULL when nil. With `args == nil` the
statement is sent as a plain batch; otherwise it is wrapped in `sp_executesql`
with that declaration.

| Odin field | Column / declaration |
|---|---|
| `bool` | bit |
| `u8` | tinyint |
| `i8`, `i16` | smallint |
| `u16`, `i32` | int |
| `u32`, `i64` | bigint |
| `u64` | decimal(20,0) |
| `f32` | real |
| `f64` | float |
| `string` | nvarchar(4000), or nvarchar(max) when it does not fit |
| `[]byte` | varbinary(8000), or varbinary(max) when it does not fit |
| `Maybe(T)` | NULL ↔ nil, otherwise T |
| `Decimal` | decimal; a parameter needs its precision/scale |
| `Date`, `Time`, `DateTime2`, `DateTimeOffset` | their SQL types |
| `UUID` | uniqueidentifier |
| custom | a `Descriptor` in the codec (below) |

```odin
User :: struct {
	id:     i64    `tds:"user_id"`,
	name:   string,
	email:  Maybe(string),
	blob:   []byte `tds:"payload"`,
	secret: string `tds:"-"`,
}

Users_Args :: struct {
	id: i64 `tds_decl:"bigint"`,
}
```

```odin
mssqlish.fetch_all(&db, User, "SELECT user_id, name, email, payload FROM users WHERE id = @id",
	job, proc(data: rawptr, f: mssqlish.Fetched(User), err: mssqlish.Error) {
		defer mssqlish.fetched_destroy(&f)
		job := (^Job)(data)
		if err != nil {
			http.respond_plain(job.ctx, "query failed")
			return
		}
		http.respond_json(job.ctx, f.rows)
	}, http.transaction_allocator(job.ctx), http.transaction_allocator(job.ctx), args = Users_Args{id = 7})
```

```odin
Results :: struct {
	users:  []User,
	orders: []Order,
}

mssqlish.fetch_sets(&db, Results, "SELECT ...; SELECT ...", job,
	proc(data: rawptr, f: mssqlish.Fetched_Sets(Results), err: mssqlish.Error) {
		defer mssqlish.fetched_sets_destroy(&f)
		job := (^Job)(data)
		if err != nil {
			http.respond_plain(job.ctx, "query failed")
			return
		}
		http.respond_json(job.ctx, f.sets)
	}, http.transaction_allocator(job.ctx), http.transaction_allocator(job.ctx))
```

`fetch_all` owns the rows of the first result set (`Fetched`); extra sets are
consumed and ignored. `fetch_sets` owns one slice per result set (`Fetched_Sets`):
the fields of `Results` map to the sets in declaration order, each is `[]T` (or
`Maybe([]T)` for a set that may be absent), and a missing required set is
`.Missing_Result_Set`. `each` walks the first set one reusable `T` at a time
(its arena is reset per row), so a server can process a large result without
materialising it. All three take the result allocator explicitly and free
their own arena; `fetched_destroy`/`fetched_sets_destroy` are the caller's.

### Codec

A codec is any struct whose members name row fields (or `args` fields, or both)
and whose values are `Descriptor`s. The typed forms take it as `codec: any`, so
its shape is the caller's. A descriptor overrides one field's mapping, in one or
both directions; the package ships `as_binary()`, `as_text()` and `as_varchar(n)`.

```odin
// Descriptor overrides one field's mapping in both directions. The two procs
// are independent and each is optional: a descriptor may decode only, encode
// only, or map the two directions differently. At least one must be set, and a
// direction the mapping needs with its proc nil is `.Invalid_Argument`. One
// member covers a row field and an `args` field of the same name.
//
// `target` is the type `decode` writes and `encode` reads; the client checks it
// against the field when the request is enqueued, before anything is sent. A
// mismatch is `.Type_Mismatch`, and a field may be Maybe(T) — NULL is handled
// around the descriptor, not inside it. `decode` fills dst (an any over a target
// value) and allocates any text it keeps from `allocator`, the request arena.
// `encode` adds the value as a parameter. `decl`, used only when `encode` is
// set, overrides the sp_executesql declaration of a parameter field (for example
// `varchar(100)`); empty derives it from the field's type.
Descriptor :: struct {
	data:   rawptr, // the descriptor's own state
	target: typeid,
	decode: proc(data: rawptr, dst: any, cell: Cell, allocator: mem.Allocator) -> (err: Error),
	decl:   string,
	encode: proc(data: rawptr, value: any, params: ^Params, name: string) -> (err: Error),
}

User_Codec :: struct {
	blob: Descriptor,
	id:   Descriptor,
}

codec := User_Codec{blob = mssqlish.as_binary()}
mssqlish.fetch_all(&db, User, sql, job, on_rows, http.transaction_allocator(job.ctx), http.transaction_allocator(job.ctx), codec = codec)
```

A descriptor is a plain value — its procs are ordinary Odin procedures and
`data` is what they share — so a custom one is a literal, defined once and
reused wherever the type appears:

```odin
Id :: distinct [16]u8

id_codec := mssqlish.Descriptor{
	target = Id,
	decode = proc(data: rawptr, dst: any, cell: mssqlish.Cell, allocator: mem.Allocator) -> mssqlish.Error {
		v, ok := mssqlish.cell_uuid(cell)
		if !ok { return mssqlish.Mapping_Error.Type_Mismatch }
		(^Id)(dst.data)^ = Id(v)
		return nil
	},
	encode = proc(data: rawptr, value: any, params: ^mssqlish.Params, name: string) -> mssqlish.Error {
		return mssqlish.param(params, name, mssqlish.UUID((^Id)(value.data)^))
	},
}

mssqlish.fetch_all(&db, User, sql, job, on_rows, alloc, alloc,
	codec = User_Codec{id = id_codec})
```

Odin has no methods, so a descriptor is attached by field rather than by type:
define it once, then name it in the codecs that need it. Because `codec` is an
`any`, these checks are run-time, not compile-time — but the call returns them
before anything is sent: a member that names no field of the row type or of
`args` is `.Invalid_Argument`, and a `target` that is not that field's type is
`.Type_Mismatch`. This is a static overrides table, with no global typeid
registry. A `Row_Decoder` (see Handlers) replaces the whole mapping for a
request and takes precedence over any codec.

The client passes `dst` and `value` as `any{ptr, target}`: `data` is the address
of the field itself (in the mapped value, or in the caller's `args`), so
`(^T)(dst.data)^ = v` writes in place and `(^T)(value.data)^` reads in place.
`dst.(T)` and `value.(T)` copy instead, which is fine for reading and wrong for
writing. `data` is untyped, so the write is safe because `target` matches the
field, not because the compiler checked the cast.

## Pool

```odin
// Pool_Config is the connections' defaults plus the pool's size and maintenance.
// A Pool belongs to one nbio loop; use one pool per loop.
Pool_Config :: struct {
	client: Config,           // connection/login/TLS defaults for every client
	loop:   ^nbio.Event_Loop, // nil -> the current thread's loop; where the pool runs

	// Size. `min_idle` connections are kept idle and ready; total open is
	// capped by `max_conns`. A fixed pool is min_idle = max_conns.
	max_conns: int, // 0 -> 4
	min_idle:  int, // 0 -> 1; the "one connection ready to go" floor

	// Connections are retired after a lifetime, so stale sessions and DNS/LB
	// rotations do not accumulate. A small random jitter is always applied so
	// they do not all expire together; it is not configurable.
	max_lifetime: Maybe(time.Duration), // nil -> 30 min; Some(0) -> never

	// An idle connection above the target is closed after this; never below
	// min_idle.
	idle_timeout: Maybe(time.Duration), // nil -> 10 min; Some(0) -> never

	// Background maintenance (create toward target, reap, expire, health check).
	health_check_period: time.Duration, // 0 -> 1 minute
	// Ping a connection idle longer than this before handing it out.
	ping_idle: Maybe(time.Duration), // nil -> 1 s; Some(0) -> never

	// Reset session state on release with sp_reset_connection; a failed reset
	// closes the connection instead of returning it.
	reset_on_release: Maybe(bool), // nil -> true; Some(false) -> return as-is

	resolver:    Maybe(DNS_Resolver), // nil -> resolve_on_pool with the pool's internal thread pool
	tls_backend: Maybe(TLS_Backend),  // default for clients whose Config.tls.backend is nil
	timeout:     Maybe(time.Duration), // default per operation; nil -> none
}

// Pool owns one loop's connections and the resolver behind them.
Pool :: struct { /* clients, the resolver, the loop, the maintenance timer */ }

pool_make    :: proc(cfg: Pool_Config, allocator: mem.Allocator) -> (pool: Pool, err: Error)
pool_destroy :: proc(p: ^Pool)

pool_exec :: proc(p: ^Pool, sql: string, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (Request_ID, Error)
pool_rpc  :: proc(p: ^Pool, proc_name: string, params: ^Params, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (Request_ID, Error)

pool_acquire :: proc(p: ^Pool) -> (c: ^Client, err: Error)
pool_release :: proc(p: ^Pool, c: ^Client)

// Close every connection but keep the pool open (a network partition, a server
// restart). A live connection is closed when it is returned.
pool_reset :: proc(p: ^Pool)

// A snapshot for monitoring.
Pool_Stats :: struct {
	open:    int, // connected or connecting
	idle:    int,
	in_use:  int,
	waiting: int, // queued requests
	created: u64, // total ever created
	expired: u64, // retired by lifetime or idle
}
pool_stats :: proc(p: ^Pool) -> Pool_Stats
```

`pool_make` fails on allocation, on a `Pool_Config` it rejects, or on a resolver
or thread pool it cannot create. It starts filling `min_idle` on the loop and
returns without blocking; a connect that fails is retried by the maintenance
timer while the pool is under target, so a cold start or a transient outage
recovers on its own. The pool owns no connection-management thread or hidden
loop: connections, the maintenance timer and every request run on `loop`, and
the callbacks fire there.
(The only threads it may own are the resolver's, for blocking DNS lookups.) That
is why a pool is per-loop — with one pool per worker loop there is no
cross-thread anything, and the `data` a caller passes (an `http.Ctx`, say) stays
on its own thread.

**Size.** The pool keeps `in_use + min_idle` connections, capped by `max_conns`:

```
target = min(in_use + min_idle, max_conns)
```

`min_idle = 1` keeps one connection beyond what is executing — one ready for the
next request — and `min_idle = max_conns` is a fixed-size pool (HikariCP's
recommended shape). `min_idle = max_conns = 1` behaves like a single
always-connected client. `pool_exec` acquires the client with the fewest waiting
requests; when all `max_conns` are busy it queues FIFO (a busy pool is not an
error; the operation deadline bounds the wait).

**Maintenance** runs on the loop's timer and after relevant events: it creates
connections toward `target`, closes an idle connection above the target after
`idle_timeout`, and retires a connection older than `max_lifetime` (plus jitter),
including at hand-out so a busy pool still enforces the lifetime. A connection
idle longer than `ping_idle` is pinged before it is handed out; a failed ping, a
failed reset or a failed connect destroys it instead of returning it.

**Release.** A connection is returned to the pool only after
`sp_reset_connection` succeeds (SQL Server's own session reset, what ADO.NET
uses): it rolls back an open transaction, drops `#temp` tables, closes cursors
and resets `SET` options and session state, so nothing leaks to the next
borrower. A failed reset closes the connection.

The TLS backend is chosen per connection: `Config.tls.backend` if set, else
`Pool_Config.tls_backend`, else `auto_backend(required)` for the TLS features that
connection asks for. The pool never silently replaces a backend a connection
configured.

`pool_exec`/`pool_rpc` acquire the client with the fewest waiting requests,
run the request and release it in `done`; the pool's `timeout` is the default
and the call's `timeout` overrides it (`nil` = default, `Some(0)` = no
timeout). When the pool's `timeout` is `nil`, the clients' `Config.timeout`
applies. `pool_acquire`/`pool_release` are the manual form. `pool_acquire` does
not wait: it is `.Busy` when every connection is in use, so use `pool_exec` to
queue. A client is busy from acquire until its request's `done`.

The pool's `client` config (including `tls.trust_all` and `tls.trusted_roots`)
applies to every client it creates. A connection that needs different trust
or TLS options is a standalone `Client`.

A `Client` made directly with `client_make` uses `Config.resolver`; with the
zero resolver, lookups run on the loop and block it. Use `resolve_on_pool` (or
a custom resolver) for a server.

## Testing

The public package is high-level, so the test seam is internal, not public:

- **A test-only transport over the C core.** A `_test.odin` file links the
  private bindings and drives the same pump the `Client` uses, with `recv`
  served from a scripted byte slice and `send` appended to a buffer. That is the
  "custom driver for testing"; it is never part of the shipped API. It lets the
  Odin tests cover the bindings, both handler shapes, the row walk, the
  reflection mapping, the request queue and cancellation deterministically, with no socket
  and no server.
- **The wire is already covered in C.** tdsproto owns the unit suite, the fuzz
  targets and the live SQL Server suite. The Odin tests should not duplicate the
  protocol matrix; they test the Odin-side code against canned bytes.
- **Integration against a real server.** A shell script starts the same podman
  SQL Server the C live suite uses and runs an nbio `Client` through login, one
  query, one RPC, one streamed value and a cancel. It is not part of `odin test`.
- **TLS.** The same container has a self-signed certificate; run `.Required`
  with `trust_all`, `trusted_roots`, or a `cert_store` holding that certificate,
  and optionally a client certificate. `.Optional` against a server that does
  not demand TLS, and `.Login_Only` only where the backend can detach and the
  server allows it. `.Strict` was verified against SQL Server 2025 with strict
  encryption enabled (TLS 1.3 + ALPN `tds/8.0`); SQL Server 2022 on Linux
  supports only TLS 1.0-1.2 and has no strict mode, so it cannot run it. Test
  the record pump against a local `openssl s_server` without SQL Server, and
  `auto_backend` returning `.Unsupported` when no platform backend is built.
- **DNS, scheduling and features.** A fake `DNS_Resolver` with scripted
  endpoints (including a failure and a fallback order) tests connect fallback;
  `resolve_system` and `resolve_on_pool` exercise both paths. Assert that a
  missing feature (`.Login_Only` without `Detach`, a client cert without
  `Client_Cert`) is `.Unsupported` from `tls_make`/`client_make` before any I/O,
  and that `auto_backend(required)` skips a backend that lacks it. Timeout tests cover the pool
  default, a per-call override, and `Some(0)` for no timeout.
- **Multi-set results.** A batch with two sets of different shapes goes through
  `mssqlish.fetch_rows` (two `Result_Set`s) and `mssqlish.fetch_sets` (two slice fields);
  test an extra set (ignored), a missing required set (`Missing_Result_Set`) and
  an optional `Maybe([]T)` set. On the handler forms, assert that `set` indexes
  the batch and that a DONE-only batch fires no `columns`/`row`/`cells`.
- **Typed rows.** A `Typed_Handler` over a batch maps each set through its own
  `Typed_Set` (a struct with `tds:` tags and a `Maybe` field) exactly as
  `fetch_all` does; a missing column is `.Missing_Column`, a MAX value is
  materialised in the arena, and a non-struct `row_type` is `.Invalid_Argument`.
  Assert that a set past the slice, and a zero-`row_type` entry, are consumed and
  ignored, and that a batch with fewer sets than entries ignores the extra
  entries.
- **Row decoder hook.** A `Row_Decoder` fills the value instead of the
  reflection mapper (assert that a column the mapper would reject is accepted by
  the hook), `bind` runs once per set before the first `decode`, an error from
  either ends the request with that error, and the filled value reaches `row`,
  `fetch_all` and `each`.
- **Async auth.** An `Auth_Handler` with `Async` that completes a round later
  from a worker thread: assert that the login continues on the loop and that the
  round's `server_token` is still valid in `done`. An inline handler (NTLMv2)
  completes before `next` returns. A second `done` is an error the client
  already reports through the debug path, not a resumed exchange.
- **Auth lifecycle.** `open` runs once per login and `close` once when it
  ends — success, error, cancel, `client_destroy`, and before a routing
  redirect's second login. A stateless handler (NTLMv2) with nil `open`/`close`
  works unchanged. A handler copied into several clients keeps one `data` and
  gets a separate `state` per login.
- **NTLM.** Known-answer tests from MS-NLMP for NTOWFv2, the NTProofStr and the
  NTLMv2 response, plus the message parsing. No domain controller is needed for
  those; a live NTLM login needs an AD environment and stays optional.
- **Kerberos.** Token-level tests with recorded GSSAPI/SSPI exchanges; a live
  test needs a KDC and an SPN for the SQL Server, so it stays optional. The
  config matrix is unit-tested without a KDC: keytab without principal,
  password together with keytab, and keytab or ccache on Windows. Keytab and
  ccache acquisition are covered by the live KDC test.
- **Allocator instrumentation.** Copy the standard library's approach from
  `tests/core/http/server/helpers.odin`: a counting allocator and a failing
  allocator around the caller's allocator, plus `mem.Tracking_Allocator`, to
  assert that every request frees its arena and every error path returns
  cleanly.
- Test procedures are `@(test)` with `testing.T` and `testing.expect_value`.
  The stdlib's own functional tests start a server on an ephemeral port and use
  the blocking `core:net` client; here the equivalent is the container suite
  above, since there is no TDS server to speak of in-process.

## Doc comments

Every public declaration carries a doc comment in the standard library style,
and the ones with borrowed data state the lifetime exactly:

```odin
/*
client_exec runs a SQL batch on the client's connection.

`sql` is borrowed until the handler's `sent` (or `done` when the request ends
before sending); it must not be freed or modified before then. A busy client
queues the request; the timeout covers the wait and the execution. The request
arena is allocated from `allocator` and freed after done, so columns, results
and materialised rows are valid only inside the callbacks. `transient` backs a
large temporary freed before done; passing the same bump arena as both keeps
that temporary until the arena is reset.

Returns the request id and an enqueue-time error. An execution error reaches
the handler's `done`.
*/
client_exec :: proc(c: ^Client, sql: string, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (Request_ID, Error)

/*
Cells is the zero-copy cursor. Each Cell.raw is a view into the core's buffers,
valid only until the callback returns; nothing is allocated. Use cell_text_into
to transcode text into a caller buffer.

Row is the copying cursor. Every value is copied into the request arena, text is
UTF-8, and string(cell.raw) is the value. The row is valid until done returns.
*/

/*
params_init allocates a parameter list with `allocator`. The list owns the
values added to it; `client_rpc` borrows it until the handler's `sent`.
*/
params_init :: proc(allocator: mem.Allocator) -> (p: ^Params, err: Error)
```

The same rule applies to `TVP`, `Bulk`, `fetch_all`/`fetch_sets`/`each` and the
pool: whoever owns the memory says so, and the comment names the callback
after which the memory is gone.

## Package layout

One package holds the client and everything that is pure Odin — including NTLM
— so the normal import is just `mssqlish`. Two things are separate, because
importing a package that `foreign import`s a system library adds that library to
every user's link:

- `mssqlish/kerberos` (GSSAPI on Unix, SSPI on Windows);
- `mssqlish/tls/openssl`, for an OpenSSL backend on a platform where it is not
  the built-in platform backend.

```text
mssqlish/            repository root, which is the package
  config.odin        Config, Buffer_Sizes, enums
  errors.odin        Error, Driver_Error, Server_Error, Server_Message, Auth_Error, TLS_Error
  client.odin        Client, Row_Handler, Typed_Handler, Typed_Set, Cells_Handler,
                     Handler, Result,
                     Return_Value, Request_ID, queue, nbio pump, cancellation
  rows.odin          Column, Encoding, UDT_Name, Row, Cell(s), Result_Set, Rows,
                     fetch_rows, scalar types, accessors
  params.odin        Params, UDT, SQL_Variant, param builders
  tvp.odin           TVP
  bulk.odin          Bulk
  pool.odin          Pool, Pool_Config, Pool_Stats, pool_make, pool_exec, pool_stats
  dns.odin           DNS_Resolver, DNS_Lookup_Request, resolve_system / resolve_on_pool
  auth.odin          Auth_Handler, Auth_Round, NTLMv2 (ntlm_handler)
  tls.odin           TLS_Transport, TLS_Backend, TLS_Features, tls_make, auto_backend
  tls_linux.odin     platform backends, build-tagged (OpenSSL)
  tls_windows.odin   platform backends, build-tagged (SChannel)
  tls_darwin.odin    platform backends, build-tagged (Secure Transport)
  typed.odin         Mapping_Error, Fetched, fetch_all, fetch_sets, each
  codec.odin         Descriptor, the shipped descriptors
  bindings.odin      private C ABI and foreign import
  types.odin         private ABI mirrors
  lib/<OS>_<ARCH>/   prebuilt libtdsproto archives
  bench/mapping/     row-mapping microbenchmark (not part of the package)
  docs/              design notes
mssqlish/kerberos/        GSSAPI (Unix) and SSPI (Windows) handler; imports mssqlish (opt-in)
mssqlish/tls/openssl/     optional OpenSSL backend where it is not the platform default
```
