package mssqlish

import "core:mem"
import "core:time"

// Encoding is how a text column's bytes are encoded. `Codepage` means the
// column's SQL Server code page, the number in `Column.codepage`; `Binary` is a
// non-text column. The values match the core's ABI codes, so the binding is a
// cast.
Encoding :: enum u8 {
	Binary,   // a non-text column
	UTF8,     // UTF-8 text
	UCS2,     // UTF-16LE text
	Codepage, // the column's code page
}

// UDT_Name is a CLR type's name: `db`, `schema` and `type`, plus the assembly
// the type lives in when it comes from a column. Every part is UTF-8 in the
// request arena, and a part the server omitted is empty. A parameter sends
// db/schema/type only — SQL Server resolves the type — and an empty db means the
// session's current database.
UDT_Name :: struct {
	db:       string,
	schema:   string,
	type:     string,
	assembly: string,
}

// Column is one result column's metadata, valid from `columns` until `done`.
// `kind` says how to read a cell, `tds_type` is the wire type code, and
// `encoding`/`codepage`/`collation` are what text is encoded with.
Column :: struct {
	name:      string, // UTF-8; owned by the request arena
	kind:      Cell_Kind,
	tds_type:  u8,
	elem:      int,    // fixed: cell bytes; var: 8
	max_len:   int,    // the declared length; 0xFFFF for a MAX type
	scale:     u8,     // the decimal scale
	precision: u8,     // the decimal precision
	nullable:  bool,
	encoding:  Encoding,
	codepage:  u16,
	collation: [5]u8,  // the raw collation bytes
	udt:       UDT_Name, // db, schema, type, assembly; empty for other columns
}

// Cell_Kind is how a cell's bytes are laid out: `Fixed` is the value itself,
// `Var` is an 8-byte reference into `input` (or a stream marker).
Cell_Kind :: enum u8 {
	Fixed, // the value itself
	Var,   // an 8-byte reference into `input`
}

// Cell is one value of one row. It is not a tagged union: `column` says how to
// read `raw`, and the `cell_*` accessor matching that kind is the reader.
Cell :: struct {
	column:   ^Column, // how to read raw
	index:    int,
	null:     bool,    // SQL NULL; the readers return the zero value
	streamed: bool,    // a MAX value arriving in `stream` chunks
	// In a Cells cursor this is the wire value: borrowed, valid only inside
	// the callback. In a Row it is the materialised copy: UTF-8 for a text
	// column, raw bytes for a binary one, owned by the request arena.
	raw:      []byte,
}

// Zero-copy: a cursor over the cells of one fill. Nothing is allocated and a
// row may continue into the next cursor.
Cells :: struct { /* fill cursor */ }
// cells_next advances the fill cursor; ok is false at the end of the fill.
cells_next :: proc(c: ^Cells) -> (cell: Cell, ok: bool)

// Materialised: every value, including text and binary payloads, is already a
// copy in the request arena.
Row :: struct { /* row number, cursor */ }
// row_next advances the row cursor; ok is false after the last cell.
row_next    :: proc(r: ^Row) -> (cell: Cell, ok: bool)
// row_columns returns the row's column metadata.
row_columns :: proc(r: ^Row) -> []Column

// The SQL Server scalar types, spelled as the server spells them.

// Date is a calendar date.
Date           :: struct { year: i16, month, day: u8 }
// Time is a time of day; fraction is in 100 ns units.
Time           :: struct { seconds, fraction: u32 }
// DateTime2 is a date and a time.
DateTime2      :: struct { date: Date, time: Time }
// DateTimeOffset is a UTC DateTime2 plus the offset in minutes.
DateTimeOffset :: struct { utc: DateTime2, offset_minutes: i32 }
// Decimal is a 128-bit unscaled value with the column's precision and scale.
Decimal :: struct { lo, hi: u64, precision: u8, scale: u8 }
// UUID is a uniqueidentifier's 16 bytes.
UUID :: distinct [16]u8
// XML is an xml value as UTF-8 text.
XML  :: distinct string

// The cell readers. Pick the one for the column's kind; a NULL reads as the
// zero value, so check `cell.null` first when it matters.

// cell_bool reads a bit.
cell_bool    :: proc(c: Cell) -> bool
// cell_int reads the integer types.
cell_int     :: proc(c: Cell) -> i64
// cell_uint reads an integer as u64.
cell_uint    :: proc(c: Cell) -> u64
// cell_float reads real or float as f64.
cell_float   :: proc(c: Cell) -> f64
// cell_decimal reads decimal or numeric, with its precision and scale.
cell_decimal :: proc(c: Cell) -> Decimal
// cell_date reads a date.
cell_date    :: proc(c: Cell) -> Date
// cell_time reads a time of day.
cell_time    :: proc(c: Cell) -> Time
// cell_datetime reads datetime2, datetime or smalldatetime.
cell_datetime     :: proc(c: Cell) -> DateTime2
// cell_datetimeoffset reads a datetimeoffset.
cell_datetimeoffset :: proc(c: Cell) -> DateTimeOffset
// cell_uuid reads a uniqueidentifier.
cell_uuid    :: proc(c: Cell) -> UUID

// cell_bytes returns a binary value's bytes: a view in Cells, a copy in Row.
cell_bytes   :: proc(c: Cell) -> []byte
// cell_text_into transcodes a text value into dst as UTF-8; no allocation.
cell_text_into :: proc(c: Cell, dst: []byte) -> (v: string, err: Error)

// Result_Set is one result set of a materialised multi-set result.
Result_Set :: struct {
	columns: []Column,
	rows:    []Row, // materialised, each valid until rows_destroy
}

// Rows is the owned, copying form of a whole batch: one set per result set, in
// wire order, plus the request's totals. Its arena lives until rows_destroy.
Rows :: struct {
	sets:   []Result_Set, // one per result set, in order
	result: Result,
	// private: the arena that owns sets, columns and rows
}
// rows_destroy frees the arena behind Rows; it is safe on a zero value.
rows_destroy :: proc(rows: ^Rows)

// fetch_rows runs a SQL batch and materialises every result set into Rows.
fetch_rows :: proc(
	c: ^Client,
	sql: string,
	data: rawptr,
	cb: proc(data: rawptr, rows: Rows, err: Error),
	allocator: mem.Allocator,
	transient: mem.Allocator,
	timeout: Maybe(time.Duration) = nil,
) -> (id: Request_ID, err: Error)
