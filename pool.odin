package mssqlish

import "core:mem"
import "core:nbio"
import "core:time"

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

// pool_make creates the pool and starts filling min_idle on its loop. It fails
// on allocation, on a Pool_Config the pool rejects, or on a resolver or thread
// pool it cannot create.
pool_make    :: proc(cfg: Pool_Config, allocator: mem.Allocator) -> (pool: Pool, err: Error)
// pool_destroy closes every connection and frees the pool.
pool_destroy :: proc(p: ^Pool)

// pool_exec runs a SQL batch on the pool's least busy connection.
pool_exec :: proc(p: ^Pool, sql: string, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (Request_ID, Error)
// pool_rpc calls a procedure on the pool's least busy connection.
pool_rpc  :: proc(p: ^Pool, proc_name: string, params: ^Params, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (Request_ID, Error)

// pool_acquire takes a connection out of the pool by hand. It does not wait: it
// is `.Busy` when all max_conns are in use and none is idle; `pool_exec` is the
// form that queues instead.
pool_acquire :: proc(p: ^Pool) -> (c: ^Client, err: Error)
// pool_release returns it; a failed reset closes it instead.
pool_release :: proc(p: ^Pool, c: ^Client)

// Close every connection but keep the pool open (a network partition, a server
// restart). A live connection is closed when it is returned.
pool_reset :: proc(p: ^Pool)

// Pool_Stats is a snapshot for monitoring.
Pool_Stats :: struct {
	open:    int, // connected or connecting
	idle:    int,
	in_use:  int,
	waiting: int, // queued requests
	created: u64, // total ever created
	expired: u64, // retired by lifetime or idle
}
// pool_stats reads a snapshot; it does not block.
pool_stats :: proc(p: ^Pool) -> Pool_Stats
