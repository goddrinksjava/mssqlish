package mssqlish

import "core:crypto/cert_store"
import "core:mem"
import "core:nbio"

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

// openssl_backend is the non-blocking memory-BIO backend for Linux/BSD/macOS.
openssl_backend          :: proc() -> TLS_Backend
// schannel_backend is the Windows SSPI backend.
schannel_backend         :: proc() -> TLS_Backend
// secure_transport_backend is the macOS backend.
secure_transport_backend :: proc() -> TLS_Backend
// platform_backend is whichever of the three is built, if any.
platform_backend         :: proc() -> Maybe(TLS_Backend)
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
