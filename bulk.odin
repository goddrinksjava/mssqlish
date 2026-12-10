package mssqlish

import "core:mem"
import "core:time"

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

// bulk_init starts one bulk-copy stream into `table`.
bulk_init    :: proc(table: string, options: bit_set[Bulk_Option] = {}, allocator: mem.Allocator) -> (b: ^Bulk, err: Error)
// bulk_column declares one destination column.
bulk_column  :: proc(b: ^Bulk, name: string, kind: SQL_Kind, nullable: bool, max_len := 0) -> (err: Error)
// bulk_destroy frees the builder.
bulk_destroy :: proc(b: ^Bulk)

// Bulk_Source produces the bulk rows in chunks. `next` runs on the loop, so it
// must not block.
Bulk_Source :: struct {
	data: rawptr, // passed to next
	// Fill the next chunk's column arrays; return 0 rows for "no more".
	next: proc(data: rawptr, b: ^Bulk) -> (rows: int, err: Error),
}
// client_bulk runs the bulk copy, pulling rows from `source`.
client_bulk :: proc(c: ^Client, b: ^Bulk, source: Bulk_Source, h: Handler, allocator: mem.Allocator, transient: mem.Allocator, timeout: Maybe(time.Duration) = nil) -> (id: Request_ID, err: Error)
