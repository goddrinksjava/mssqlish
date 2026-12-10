package mssqlish

import "core:mem"

// TVP is one table-valued parameter: its type name, its columns, then the
// columnar values. The client borrows it until `sent`.
TVP :: struct { /* opaque */ }
// tvp_init starts a table-valued parameter for `schema.type_name`.
tvp_init    :: proc(schema, type_name: string, allocator: mem.Allocator) -> (t: ^TVP, err: Error)
// tvp_column declares one column of the table.
tvp_column  :: proc(t: ^TVP, name: string, kind: SQL_Kind, nullable: bool, max_len := 0) -> (err: Error)
// tvp_values sets one column's values and NULL bitmap for tvp_rows.
tvp_values  :: proc(t: ^TVP, column: int, values: any, nulls: []byte = nil) -> (err: Error)
// tvp_rows is how many rows the column values describe.
tvp_rows    :: proc(t: ^TVP, count: int) -> (err: Error)
// tvp_destroy frees the builder.
tvp_destroy :: proc(t: ^TVP)
// param_table adds the TVP as a parameter of the procedure call.
param_table :: proc(p: ^Params, name: string, t: ^TVP) -> (err: Error)
