package mssqlish

import "base:runtime"
import "core:c"
import "core:mem"
import "core:nbio"
import "core:time"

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
	Unknown, // the core refused the state or a buffer this build handed it
	Version_Mismatch, // the linked libtdsproto is not the one this package was built for
	Invalid_Argument,
}

// Client is one connection: a C core, its buffers, a socket and a FIFO of
// requests. It runs one request at a time; create one Client per concurrent
// request (or let a Pool do it).
Client :: struct {
	core:     ^ABI_Core, // one C core, its buffers, a socket and a request queue
	memory:   []byte, // the core's state and every buffer, one allocation
	timeout:  Maybe(time.Duration), // nil -> no default; Some(0) -> no timeout; Some(d) -> default deadline.
	resolver: DNS_Resolver,
	loop:     ^nbio.Event_Loop, // nil -> the current thread's loop
}

// client_make allocates the client and its buffers; it starts no connection and
// enqueues nothing. It fails on allocation, or when the linked libtdsproto
// refuses the state or a buffer this package hands it. A buffer size below its
// minimum is raised to it (see Buffer_Sizes), so a buffer size never fails the
// call. `client_destroy` frees it.
client_make :: proc(
	cfg: Config,
	allocator: mem.Allocator,
) -> (
	client: Client,
	err: Client_Make_Error,
) {
	sizes := resolve_buffers(cfg)
	state_cap := int(tdsp_state_size())

	state_region_size := region_cap(state_cap)

	buffers_region_size :=
		region_cap(sizes.input) +
		region_cap(sizes.output) +
		region_cap(sizes.values) +
		region_cap(TDSP_META_MAX) +
		region_cap(TDSP_NULLS_BYTES) +
		region_cap(DIAG_BYTES) +
		region_cap(ENV_BYTES)

	cfg_strings_region_size :=
		region_cap(len(cfg.host)) +
		region_cap(len(cfg.user)) +
		region_cap(len(cfg.password)) +
		region_cap(len(cfg.database)) +
		region_cap(len(cfg.app_name))

	// One allocation holds the core's state followed by every buffer, so the
	// client is freed in one step. The block starts ABI_STATE_ALIGN-aligned (the
	// allocator's contract) and each region advances the offset by its size
	// rounded up, so every region starts aligned whatever its size is: a size
	// never has to be a multiple of the alignment, only the advance does. The 8
	// covers TDSP_ALIGN for the state and the pointer alignment `values` requires.
	total := state_region_size + buffers_region_size + cfg_strings_region_size

	memory := mem.alloc_bytes_non_zeroed(total, ABI_STATE_ALIGN, allocator) or_return
	defer if err != nil {
		mem.free_bytes(memory, allocator)
	}

	core: ^ABI_Core
	rc := tdsp_init(raw_data(memory), c.size_t(state_cap), VERSION_MAJOR, VERSION_MINOR, &core)
	#partial switch rc {
	case .OK:
	case .Version_Mismatch:
		return {}, Client_Make_Failure.Version_Mismatch
	case:
		// TDSP_TOO_SMALL or TDSP_ERR: the state was sized from tdsp_state_size()
		// and is aligned, so the core refused an invariant; that is a stale or
		// otherwise broken archive, not a caller error.
		return {}, Client_Make_Failure.Unknown
	}

	if !install_buffers(core, memory[state_region_size:], sizes) {
		return {}, Client_Make_Failure.Unknown
	}

	if !install_config(core, memory[state_region_size + buffers_region_size:], cfg) {
		return {}, Client_Make_Failure.Invalid_Argument
	}

	return Client {
			core = core,
			memory = memory,
			timeout = cfg.timeout,
			resolver = cfg.resolver,
			loop = cfg.loop,
		},
		nil
}

// The diagnostic buffers are not configurable: their content has a small known
// bound, and a shorter buffer would only truncate it. 8 KiB is a full
// 2048-character SQL Server message in UTF-8.
@(private)
DIAG_BYTES :: 8 * 1024
@(private)
ENV_BYTES :: 1 * 1024
@(private)
PACKET_SIZE :: 4 * 1024

// resolve_buffers fills in the default a zero field asks for and raises every
// capacity to the core's minimum, so a buffer size is never a failure. `output`
// must also hold one whole packet, so it is raised to the configured packet
// size.
@(private)
resolve_buffers :: proc(cfg: Config) -> Buffer_Sizes {
	input := cfg.buffers.input
	if input == 0 {
		input = 32 * 1024
	}
	output := cfg.buffers.output
	if output == 0 {
		output = PACKET_SIZE * 2
	}
	values := cfg.buffers.values
	if values == 0 {
		values = 32 * 1024
	}

	values_min :: max(FIXED_INLINE_MAX, VAR_CELL_BYTES)
	return Buffer_Sizes {
		input = max(input, IN_MIN),
		output = max(output, PACKET_SIZE),
		values = max(values, values_min),
	}
}

// region_cap rounds a region's capacity up to ABI_STATE_ALIGN so the region
// that follows starts aligned.
@(private)
region_cap :: proc(size: int) -> int {
	return mem.align_forward_int(size, ABI_STATE_ALIGN)
}

// install_buffers carves every buffer out of `memory` and hands it to the core.
// Each capacity is at least the core's minimum (see resolve_buffers), so a
// refusal here is a broken invariant, not a buffer the caller got wrong.
@(private)
install_buffers :: proc(core: ^ABI_Core, memory: []byte, sizes: Buffer_Sizes) -> bool {
	Region :: struct {
		which: ABI_Buffer,
		size:  int,
	}
	regions := []Region {
		{.In, sizes.input},
		{.Out, sizes.output},
		{.Values, sizes.values},
		{.Meta, TDSP_META_MAX},
		{.Nulls, TDSP_NULLS_BYTES},
		{.Diag, DIAG_BYTES},
		{.Env, ENV_BYTES},
	}

	at := 0
	for region in regions {
		buf := memory[at:][:region.size]
		at += region_cap(region.size)
		if tdsp_set_buf(core, region.which, raw_data(buf), c.size_t(len(buf))) != .OK {
			return false
		}
	}
	return true
}

@(private)
install_config :: proc(core: ^ABI_Core, memory: []byte, cfg: Config) -> bool {
	Str_Config :: struct {
		which: ABI_Config_String,
		value: string,
	}

	str_configs := []Str_Config {
		{.Host, cfg.host},
		{.User, cfg.user},
		{.Password, cfg.password},
		{.Database, cfg.database},
		{.Appname, cfg.app_name},
	}

	at := 0
	for str_cfg in str_configs {
		str_cfg_len := len(str_cfg.value)
		buf := memory[at:][:str_cfg_len]
		at += region_cap(str_cfg_len)

		mem.copy(raw_data(buf), raw_data(str_cfg.value), len(buf))
		if tdsp_set_str(core, str_cfg.which, raw_data(buf), len(buf)) != .OK {
			return false
		}
	}

	U32_Config :: struct {
		which: ABI_Option,
		value: u32,
	}
	u32_configs := []U32_Config {
		{.Port, u32(cfg.port)},
		{.Encrypt, u32(cfg.encrypt)},
		{.Auth, u32(cfg.auth)},
		{.Packet_Size, PACKET_SIZE},
	}

	for u32_cfg in u32_configs {
		if tdsp_set_u32(core, u32_cfg.which, u32_cfg.value) != .OK {
			return false
		}
	}

	return true
}

// client_destroy closes the connection and frees the client.
client_destroy :: proc(c: ^Client)

Client_Connect_Error :: union {
	Client_Make_Failure,
}

Client_Connect_Failure :: enum u8 {
	Unknown,
}

// client_connect starts connecting now (dial, TLS, login), without waiting for a
// request. Idempotent while connected or connecting. A Pool calls it for every
// connection it manages; a standalone client may call it to pre-warm, otherwise
// the first request connects.
client_connect :: proc(c: ^Client, allocator: mem.Allocator) -> (err: Client_Connect_Error) {

	rc := tdsp_connect(c.core)
	if (rc != .OK) {
		return .Unknown
	}

	nbio.next_tick_poly2(c, allocator, client_start, c.loop)
	return nil
}

client_start :: proc(_: ^nbio.Operation, c: ^Client, allocator: mem.Allocator) {
	c.resolver.lookup(c.resolver.data, {allocator = c.})
}

// client_close closes the connection and keeps the client; the next request
// dials again.
client_close :: proc(c: ^Client)

// Request_ID identifies a queued or in-flight request, for client_cancel.
Request_ID :: distinct u64

// client_exec queues a SQL batch.
// allocator is the request arena (freed after done); transient is the allocator
// for a large temporary freed before done (a row reassembled across fills, a
// decode buffer). An arena is fine; passing the same bump arena as both keeps
// the temporary until that arena is reset.
client_exec :: proc(
	c: ^Client,
	sql: string,
	h: Handler,
	allocator: mem.Allocator,
	transient: mem.Allocator,
	timeout: Maybe(time.Duration) = nil,
) -> (
	id: Request_ID,
	err: Error,
)
// client_rpc queues a procedure call by name.
client_rpc :: proc(
	c: ^Client,
	proc_name: string,
	params: ^Params,
	h: Handler,
	allocator: mem.Allocator,
	transient: mem.Allocator,
	timeout: Maybe(time.Duration) = nil,
) -> (
	id: Request_ID,
	err: Error,
)
// client_rpc_id queues a procedure call by its numeric id.
client_rpc_id :: proc(
	c: ^Client,
	proc_id: u16,
	params: ^Params,
	h: Handler,
	allocator: mem.Allocator,
	transient: mem.Allocator,
	timeout: Maybe(time.Duration) = nil,
) -> (
	id: Request_ID,
	err: Error,
)
// client_cancel removes a queued request or cancels the in-flight one; it is a
// no-op once the request has finished.
client_cancel :: proc(c: ^Client, id: Request_ID) -> (err: Error)

// Row_Handler receives complete rows as Row: every value, text and binary
// included, is copied into the request arena, a MAX value too. The arena grows
// as needed, so a row is complete by definition and this path never streams.
// Typed_Handler is the same path, mapped into a struct.
Row_Handler :: struct {
	data:    rawptr, // the caller's user data, passed to every callback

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
	data:    rawptr, // the caller's user data, passed to every callback

	// sets maps result set i into sets[i]. A set past the slice, or an entry whose
	// row_type is zero, is consumed and ignored (its columns still fire); extra
	// entries past the number of sets are ignored.
	sets:    []Typed_Set,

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
	codec:    any,

	// decode, when set, fills each row itself. Its `bind` fires once per set,
	// then `decode` per row with an any over the row_type value; `row` follows.
	// Reflection and `codec` are not used. A zero decode uses the reflection
	// mapper.
	decode:   Row_Decoder,
}

// Cells_Handler walks a fill without copying: cells are views into the client's
// buffers, valid only inside the callback. It is the only shape that streams,
// because a streamed value does not fit in a cell.
Cells_Handler :: struct {
	data:    rawptr, // the caller's user data, passed to every callback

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

// Handler is one of the three shapes; exactly one member is set.
Handler :: union {
	Row_Handler,
	Typed_Handler,
	Cells_Handler,
}

// Result is one request's totals, delivered to `done` and carried by `Rows` and
// the reflection results.
Result :: struct {
	affected: i64, // the last DONE's row count
	rows:     int, // rows delivered
	sets:     int, // result sets seen
	stopped:  bool, // a handler returned false
	errors:   []Server_Message, // the server's ERROR tokens, in order
}

// Return_Value is one RETURNVALUE token: an OUTPUT parameter, or the
// procedure's own return status when `output` is false.
Return_Value :: struct {
	name:   string,
	output: bool, // false for the procedure's return status
	status: i32, // the value when !output
	cell:   Cell, // copied into the request arena
}
