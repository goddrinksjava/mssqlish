package mssqlish

import "core:mem"
// Descriptor overrides one field's mapping in both directions. The two procs
// are independent and each is optional: a descriptor may decode only, encode
// only, or map the two directions differently. At least one must be set, and a
// direction the mapping needs with its proc nil is `.Invalid_Argument`. One
// member covers a row field and an `args` field of the same name.
//
// `target` is the type `decode` writes and `encode` reads; the client checks it
// against the field when the request is enqueued, before anything is sent. A
// mismatch is `.Type_Mismatch`, and a field may be Maybe(T) — NULL is handled
// around the descriptor, not inside it. `decode` fills dst (an any over a target
// value) and allocates any text it keeps from `allocator`, the request arena.
// `encode` adds the value as a parameter. `decl`, used only when `encode` is
// set, overrides the sp_executesql declaration of a parameter field (for example
// `varchar(100)`); empty derives it from the field's type.
Descriptor :: struct {
	data:   rawptr, // the descriptor's own state
	target: typeid,
	decode: proc(data: rawptr, dst: any, cell: Cell, allocator: mem.Allocator) -> (err: Error),
	decl:   string,
	encode: proc(data: rawptr, value: any, params: ^Params, name: string) -> (err: Error),
}
