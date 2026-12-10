package mssqlish

import "core:mem"

// SQL_Kind is the SQL Server type a parameter, TVP column or bulk column is
// declared as. It is not the wire type code; the client maps it.
SQL_Kind :: enum u8 {
	Bit,              // bit
	Tinyint,          // tinyint (unsigned 8-bit)
	Smallint,         // smallint
	Int,              // int
	Bigint,           // bigint
	Real,             // real (f32)
	Float,            // float (f64)
	NVarchar,         // nvarchar
	VarBinary,        // varbinary
	UniqueIdentifier, // uniqueidentifier
	Decimal,          // decimal
	Money,            // money
	Date,             // date
	Time,             // time
	DateTime2,        // datetime2
	DateTimeOffset,   // datetimeoffset
	XML,              // xml
	UDT,              // CLR UDT
	SQL_Variant,      // sql_variant
	Table,            // table (a TVP)
}

// Params builds one procedure call's parameters. The client borrows the struct
// and everything it points at until `sent`.
Params :: struct { /* opaque */ }

// params_init creates an empty parameter list.
params_init    :: proc(allocator: mem.Allocator) -> (p: ^Params, err: Error)
// params_destroy frees the list and everything it owns.
params_destroy :: proc(p: ^Params)
// params_len is how many parameters were added.
params_len     :: proc(p: ^Params) -> int

// param adds a value; its SQL kind comes from the value's dynamic type.
param        :: proc(p: ^Params, name: string, value: any) -> (err: Error)
// param_output adds an OUTPUT parameter with its initial value.
param_output :: proc(p: ^Params, name: string, value: any, max_len: u16 = 0) -> (err: Error)
// param_null adds a NULL of an explicitly named kind.
param_null   :: proc(p: ^Params, name: string, kind: SQL_Kind, max_len := 0) -> (err: Error)

// Param_Source pulls one streamed parameter's bytes. `read` runs on the loop,
// so it must not block.
Param_Source :: struct {
	data:  rawptr, // passed to read
	total: u64,    // NVARCHAR/XML in UTF-16 units, VARBINARY/UDT in bytes
	read:  proc(data: rawptr, dst: []byte) -> (n: int, more: bool, err: Error),
}
// param_stream adds a value pulled chunk by chunk from `source`.
param_stream :: proc(p: ^Params, name: string, kind: SQL_Kind, source: Param_Source, max_len: u16 = 0) -> (err: Error)

// UDT is a CLR type's value as a parameter: the type it is, and its bytes in
// that type's own serialization.
UDT :: struct {
	type:  UDT_Name,
	value: []byte,
}

// SQL_Variant is a sql_variant parameter's content: one scalar, sent with the
// variant's own type and properties. A variant cannot hold text, xml, image or
// another variant, so those are rejected.
SQL_Variant :: struct {
	value: any,
}
