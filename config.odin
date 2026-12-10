package mssqlish

import "core:nbio"
import "core:time"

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
