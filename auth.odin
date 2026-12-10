package mssqlish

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
//
// `Async` means `next` never blocks and `done` fires later; without it the
// client calls `next` on the loop and a slow round stalls it. A round outlives
// a timed-out request: the client keeps the round's state alive until `done`
// fires and drops a late token.
Auth_Handler :: struct {
	data:     rawptr, // the handler's own state
	features: Auth_Handler_Features,
	open:     proc(data: rawptr) -> (state: rawptr, err: Auth_Error),
	next:     proc(data: rawptr, state: rawptr, round: Auth_Round),
	close:    proc(data: rawptr, state: rawptr),
}

// ntlm_handler answers every round inline from the user, password and domain;
// NTLMv2 needs no state between rounds, so `open`/`close` are nil and the
// handler is not `Async`.
ntlm_handler :: proc(user, password, domain: string) -> Auth_Handler
