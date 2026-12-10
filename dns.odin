package mssqlish

import "core:mem"
import "core:net"
import "core:thread"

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

// Call the system resolver inline; blocks the loop until it returns.
resolve_system :: proc(allocator: mem.Allocator) -> DNS_Resolver
// Submit system lookups to any core:thread.Pool.
resolve_on_pool :: proc(pool: ^thread.Pool) -> DNS_Resolver
