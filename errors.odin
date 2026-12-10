package mssqlish

import "base:runtime"
import "core:net"

// Error is everything an operation can fail with: the client's own failures,
// the server's ERROR tokens, auth, TLS, mapping, and the standard library's
// network and allocation errors. It composes with `or_return`.
//
// Success is nil and only nil. This is a plain union, so a value holding any
// member is non-nil even when that member's own value is zero
// (`runtime.Allocator_Error.None`): a procedure returns nil on success and never
// a zero-valued member. For the same reason no procedure returns a member enum
// on its own, because an enum's zero value is what `or_return` reads as success
// and `Driver_Error.Unsupported`, its zero, is a real error. (`union #shared_nil`,
// as `core:os` and `core:encoding/json` use, is the alternative; it needs every
// member's zero to mean "no error", which `Driver_Error`'s does not.)
Error :: union {
	Driver_Error,
	Server_Error,
	Auth_Error,
	TLS_Error,
	Mapping_Error,
	net.Network_Error,
	runtime.Allocator_Error,
}

// Auth_Error wraps a failure raised by the auth handler.
Auth_Error :: union { Auth_Failure }
// Auth_Failure is the specific credential failure.
Auth_Failure :: enum u8 {
	Bad_Token,   // the server rejected a token
	Credentials, // the credential could not be acquired
	Unsupported, // the mechanism is not built in
	Protocol,    // the exchange itself went wrong
}

// TLS_Error wraps a failure raised by the TLS backend.
TLS_Error :: union { TLS_Failure }
// TLS_Failure is the specific TLS failure.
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
// There is no retry classification: whether a statement can be re-run unchanged
// depends on the statement and the transaction, which only the caller knows.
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
