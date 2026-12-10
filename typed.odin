package mssqlish

import "core:mem"
import "core:time"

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
// fetched_destroy frees the arena behind Fetched; it is safe on a zero value.
fetched_destroy :: proc(f: ^Fetched($T)) {}

// Several result sets, each mapped into the slice field of S at the same
// position. Every field must be []T, or Maybe([]T) for a set that may be
// absent. Extra sets are consumed and ignored.
Fetched_Sets :: struct($S: typeid) {
	sets:   S,
	result: Result,
	// private arena
}
// fetched_sets_destroy frees the arena behind Fetched_Sets; safe on zero.
fetched_sets_destroy :: proc(f: ^Fetched_Sets($S)) {}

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
// are consumed and ignored. Only Result.affected is exposed, not per-set counts.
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
