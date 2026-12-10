package mssqlish

import "core:c"

// ABI mirror of tdsproto's public header.
//
// These are the raw types the C core uses; the idiomatic wrapper sits on top
// of them. Every struct the core reads or writes in a loop is mirrored here
// with a size assertion, so a header change that the bindings miss fails to
// compile instead of silently corrupting cells.

// ------------------------------------------------------------------- limits

// VERSION_MAJOR is the ABI major version this package was written against; it is
// passed to `tdsp_init`, which refuses a library with a different major.
VERSION_MAJOR :: 1
// VERSION_MINOR is the ABI minor version this package was written against; it is
// passed to `tdsp_init`, which refuses a library older than it.
VERSION_MINOR :: 0
// VERSION_PATCH is the ABI patch version this package was written against.
VERSION_PATCH :: 0

// FIXED_INLINE_MAX is the largest fixed-width cell stored inline in `values`.
FIXED_INLINE_MAX :: 24
// IN_MIN is the core's minimum `in` buffer size.
IN_MIN           :: 8 * 1024
// NULLS_BYTES is the fixed null-bitmap size, enough for MAX_CELLS cells.
NULLS_BYTES      :: 512
// MAX_CELLS is the most cells one fill can deliver.
MAX_CELLS        :: 8 * NULLS_BYTES
// COL_BYTES is the size of one column's metadata slot in `meta`.
COL_BYTES        :: 32
// MAX_COLS is SQL Server's result-set column limit.
MAX_COLS         :: 4096
// META_MAX is the metadata buffer the core can need.
META_MAX         :: MAX_COLS * COL_BYTES
// TYPE_NAME_MAX is the longest CLR type name the core stores.
TYPE_NAME_MAX    :: 48
// ABI_STATE_ALIGN is the alignment of the storage handed to `tdsp_init` and to
// every builder's init (`tdsp_core`, `tdsp_params`, `tdsp_type_name`,
// `tdsp_tvp`, `tdsp_bulk`; TDSP_ALIGN). 8 covers every scalar the core stores
// on every target, and over-aligning is fine, so an allocator's default
// alignment already satisfies it.
ABI_STATE_ALIGN  :: 8
// CELL_ALIGN is the largest alignment a fixed cell has in `values`. Each cell
// sits at min(size_of(T), size_of(rawptr)), so the widest ones (`bigint`,
// `float`, …) use the pointer size: 8 on a 64-bit target, 4 on a 32-bit one,
// where a 16-byte cell is only 4-byte aligned.
CELL_ALIGN       :: size_of(rawptr)
// The carve in client_make relies on the state alignment covering the widest
// cell: `values` starts at a multiple of ABI_STATE_ALIGN from the block.
#assert(ABI_STATE_ALIGN >= CELL_ALIGN, "ABI_STATE_ALIGN must cover a fixed cell's alignment")
// VAR_CELL_BYTES is the size of a variable-cell reference (offset and length).
VAR_CELL_BYTES   :: 8
// The null bitmap is a fixed buffer: one bit per cell of a fill. 512 B is
// 4096 cells, the SQL Server maximum columns per result set, so a fill holds
// at most TDSP_MAX_CELLS cells whatever the other buffers could hold.
TDSP_NULLS_BYTES :: 512

TDSP_COL_BYTES :: 32
TDSP_MAX_COLS :: 4096  // SQL Server max columns
TDSP_META_MAX :: (TDSP_MAX_COLS * TDSP_COL_BYTES) // 128 KiB

// ---------------------------------------------------------- opaque handles

// ABI_Core is the opaque core handle.
ABI_Core   :: struct {}
// ABI_Fill is the opaque cursor over one fill.
ABI_Fill   :: struct {}
// ABI_Params is the opaque parameter-builder handle.
ABI_Params :: struct {}
// ABI_Param is the opaque single-parameter handle.
ABI_Param  :: struct {}
// ABI_Type_Name is the opaque CLR type-name builder.
ABI_Type_Name :: struct {}
// ABI_Tvp is the opaque table-valued-parameter builder.
ABI_Tvp    :: struct {}
// ABI_Bulk is the opaque bulk-copy builder.
ABI_Bulk   :: struct {}

// ------------------------------------------------------------------- enums

// The C enums are `int` in the ABI; a C function returning an out-of-range
// value would be an invalid Odin enum, but the core only returns defined ones.

// ABI_Rc is a return code from the core.
ABI_Rc :: enum c.int {
	OK               = 0, // success
	Need_In,               // call again after feeding `in`
	Need_Out,              // call again after draining `out`
	Idle,                  // the request is finished
	Busy,                  // an operation is already in flight
	Too_Small,             // a buffer is too small
	Too_Long,              // a value is too long for its type
	Not_Text,              // a binary column was read as text
	Encoding,              // the text could not be transcoded
	Err,                   // a fatal error; read the error accessors
	Version_Mismatch,      // the ABI version does not match
}

// ABI_Ev is an event from `tdsp_poll`.
ABI_Ev :: enum c.int {
	None = 0,     // no event
	Need_In,      // fill `in` and call in_advance
	Need_Out,     // drain `out` and call out_advance
	Need_Param,   // supply the streamed parameter
	Idle,         // the request is finished
	Busy,         // the core is mid-operation
	Sent,         // the pending output was written
	Closed,       // the connection closed
	Metadata,     // metadata is available
	Columns,      // column metadata is available
	Done,         // a DONE token
	Return,       // a RETURNVALUE token
	Too_Small,    // a buffer is too small
	Error,        // an ERROR token
	Info,         // an INFO token
	Env_Change,   // an ENVCHANGE token
	Tls_Start,    // start TLS
	Tls_Stop,     // detach TLS (login-only)
	Auth,         // provide or answer an auth token
	Login_Ok,     // the login completed
	Routing,      // a routing token
	Err,          // a fatal error
}

// ABI_Encrypt_Mode is the encryption mode set with `tdsp_set_u32`.
ABI_Encrypt_Mode :: enum u32 {
	Optional   = 0, // encrypt only if the server requires it
	Required   = 1, // encrypt the whole session
	Login_Only = 2, // encrypt LOGIN7, then detach
	Strict     = 3, // TLS 1.3 before PRELOGIN (TDS 8.0)
	None       = 4, // plaintext
}

// ABI_Auth_Mode is the authentication mode set with `tdsp_set_u32`.
ABI_Auth_Mode :: enum u32 {
	SQL      = 0, // user and password in LOGIN7
	External = 1, // tokens from the driver
}

// ABI_Encoding is how a text column's bytes are encoded.
ABI_Encoding :: enum u8 {
	Binary   = 0, // not text
	UTF8     = 1, // UTF-8
	UCS2     = 2, // UTF-16LE
	Codepage = 3, // the session or column code page
}

// ABI_Env_Kind is an ENVCHANGE token's kind.
ABI_Env_Kind :: enum u8 {
	Database      = 1,  // the current database changed
	Language      = 2,  // the language changed
	Charset       = 3,  // the charset changed
	Packet_Size   = 4,  // the packet size changed
	Collation     = 7,  // the session collation changed
	Begin_Txn     = 8,  // a transaction began
	Commit_Txn    = 9,  // a transaction committed
	Rollback_Txn  = 10, // a transaction rolled back
	Enlist_DTC    = 11, // enlisted in DTC
	Defect_Txn    = 12, // defected from DTC
	Txn_Ended     = 17, // the transaction ended
	Routing       = 20, // a routing token
}

// ABI_Cell_Kind is how a cell is laid out in `values`.
ABI_Cell_Kind :: enum u8 {
	Fixed = 0, // the value itself
	Var   = 1, // an 8-byte reference into `in`
}

// ABI_Buffer selects a buffer for `tdsp_set_buf`.
ABI_Buffer :: enum u32 {
	In,     // received bytes
	Values, // the cell fill
	Nulls,  // the null bitmap
	Meta,   // column metadata
	Diag,   // error text
	Env,    // ENVCHANGE payload
	Out,    // framed packets to send
}

// ABI_Option selects a u32 option for `tdsp_set_u32`.
ABI_Option :: enum u32 {
	Port        = 1, // the TCP port
	Encrypt,         // the Encrypt_Mode
	Auth,            // the Auth_Mode
	Packet_Size,     // the requested packet size
}

// ABI_Config_String selects a string for `tdsp_set_str`.
ABI_Config_String :: enum u32 {
	Host = 1, // the host name
	User,     // the login name
	Password, // the login password
	Database, // the initial database
	Appname,  // the application name
}

// Kinds carried by tdsp_sql_variant_value.kind (an int32_t in C, with 0 meaning
// "not a kind"). Kept as constants rather than an enum so a zeroed descriptor
// is representable.

// K_BIT is a BIT value.
K_BIT              :: 1
// K_TINYINT is a TINYINT value.
K_TINYINT          :: 2
// K_SMALLINT is a SMALLINT value.
K_SMALLINT         :: 3
// K_INT is an INT value.
K_INT              :: 4
// K_BIGINT is a BIGINT value.
K_BIGINT           :: 5
// K_REAL is a REAL value.
K_REAL             :: 6
// K_FLOAT is a FLOAT value.
K_FLOAT            :: 7
// K_NVARCHAR is an NVARCHAR value.
K_NVARCHAR         :: 8
// K_VARBINARY is a VARBINARY value.
K_VARBINARY        :: 9
// K_UNIQUEIDENTIFIER is a UNIQUEIDENTIFIER value.
K_UNIQUEIDENTIFIER :: 10
// K_DECIMAL is a DECIMAL value.
K_DECIMAL          :: 11
// K_MONEY is a MONEY value.
K_MONEY            :: 12
// K_DATE is a DATE value.
K_DATE             :: 13
// K_TIME is a TIME value.
K_TIME             :: 14
// K_DATETIME2 is a DATETIME2 value.
K_DATETIME2        :: 15
// K_DATETIMEOFFSET is a DATETIMEOFFSET value.
K_DATETIMEOFFSET   :: 16
// K_XML is an XML value.
K_XML              :: 17
// K_UDT is a CLR UDT value.
K_UDT              :: 18
// K_SQL_VARIANT is a SQL_VARIANT value.
K_SQL_VARIANT      :: 19
// K_TABLE is a TABLE value.
K_TABLE            :: 20

// tdsp_param_flags bits.

// PARAM_NULL marks the parameter NULL.
PARAM_NULL   :: 1
// PARAM_OUTPUT marks the parameter OUTPUT.
PARAM_OUTPUT :: 2
// PARAM_STREAM marks the parameter streamed.
PARAM_STREAM :: 4

// [MS-TDS] 2.2.5.4 wire type codes, for diagnostics and for a wrapper that
// wants to special-case a column its cached descriptor already describes.

// TY_NULL is the NULL wire type.
TY_NULL            :: 0x1F
// TY_INT1 is a 1-byte integer.
TY_INT1            :: 0x30
// TY_BIT is a bit.
TY_BIT             :: 0x32
// TY_INT2 is a 2-byte integer.
TY_INT2            :: 0x34
// TY_INT4 is a 4-byte integer.
TY_INT4            :: 0x38
// TY_DATETIME4 is a 4-byte datetime.
TY_DATETIME4       :: 0x3A
// TY_FLT4 is a 4-byte float.
TY_FLT4            :: 0x3B
// TY_MONEY is an 8-byte money.
TY_MONEY           :: 0x3C
// TY_DATETIME is an 8-byte datetime.
TY_DATETIME        :: 0x3D
// TY_FLT8 is an 8-byte float.
TY_FLT8            :: 0x3E
// TY_MONEY4 is a 4-byte money.
TY_MONEY4          :: 0x7A
// TY_INT8 is an 8-byte integer.
TY_INT8            :: 0x7F
// TY_GUID is a uniqueidentifier.
TY_GUID            :: 0x24
// TY_INTN is a variable-length integer.
TY_INTN            :: 0x26
// TY_BITN is a nullable bit.
TY_BITN            :: 0x68
// TY_DECIMALN is a decimal.
TY_DECIMALN        :: 0x6A
// TY_NUMERICN is a numeric.
TY_NUMERICN        :: 0x6C
// TY_FLTN is a nullable float.
TY_FLTN            :: 0x6D
// TY_MONEYN is a nullable money.
TY_MONEYN          :: 0x6E
// TY_DATETIMN is a nullable datetime.
TY_DATETIMN        :: 0x6F
// TY_DATE is a date.
TY_DATE            :: 0x28
// TY_TIME is a time.
TY_TIME            :: 0x29
// TY_DATETIME2 is a datetime2.
TY_DATETIME2       :: 0x2A
// TY_DATETIMEOFFSET is a datetimeoffset.
TY_DATETIMEOFFSET  :: 0x2B
// TY_CHAR is a char.
TY_CHAR            :: 0x2F
// TY_VARCHAR is a varchar.
TY_VARCHAR         :: 0x27
// TY_BINARY is a binary.
TY_BINARY          :: 0x2D
// TY_VARBINARY is a varbinary.
TY_VARBINARY       :: 0x25
// TY_BIGVARBINARY is a varbinary(max).
TY_BIGVARBINARY    :: 0xA5
// TY_BIGVARCHAR is a varchar(max).
TY_BIGVARCHAR      :: 0xA7
// TY_BIGBINARY is a binary(max).
TY_BIGBINARY       :: 0xAD
// TY_BIGCHAR is a char(max).
TY_BIGCHAR         :: 0xAF
// TY_NVARCHAR is an nvarchar.
TY_NVARCHAR        :: 0xE7
// TY_NCHAR is an nchar.
TY_NCHAR           :: 0xEF
// TY_XML is an xml.
TY_XML             :: 0xF1
// TY_UDT is a CLR UDT.
TY_UDT             :: 0xF0
// TY_TVP is a table-valued parameter.
TY_TVP             :: 0xF3
// TY_TEXT is a text.
TY_TEXT            :: 0x23
// TY_IMAGE is an image.
TY_IMAGE           :: 0x22
// TY_NTEXT is an ntext.
TY_NTEXT           :: 0x63
// TY_SSVARIANT is a sql_variant.
TY_SSVARIANT       :: 0x62

// ------------------------------------------------------------------- cells

// The packed cell layouts the core writes into `values`. Read them with a
// copy, never a cast at an arbitrary offset: on a 32-bit target a 12- or
// 16-byte cell is only 4-byte aligned.

// ABI_Date is the packed date cell.
ABI_Date :: struct {
	year:  i16,
	month: u8,
	day:   u8,
}
#assert(size_of(ABI_Date) == 4)

// ABI_Time is the packed time cell; `fraction` is in 100 ns units.
ABI_Time :: struct {
	seconds:  u32,
	fraction: u32,
}
#assert(size_of(ABI_Time) == 8)

// ABI_DateTime2 is a packed date and time.
ABI_DateTime2 :: struct {
	date: ABI_Date,
	time: ABI_Time,
}
#assert(size_of(ABI_DateTime2) == 12)

// ABI_DateTimeOffset is a packed UTC datetime and its offset in minutes.
ABI_DateTimeOffset :: struct {
	utc:            ABI_DateTime2,
	offset_minutes: i32,
}
#assert(size_of(ABI_DateTimeOffset) == 16)

// ABI_Decimal is a two's-complement 128-bit unscaled integer; the scale comes
// from the column.
ABI_Decimal :: struct {
	lo: u64,
	hi: u64,
}
#assert(size_of(ABI_Decimal) == 16)

// ABI_Value is the union `tdsp_param_set` and sql_variant use. Field names are
// Odin-facing; only the layout is ABI.
ABI_Value :: struct #raw_union {
	ptr:  rawptr,
	u8_:  u8,
	i16_: i16,
	i32_: i32,
	i64_: i64,
	f32_: f32,
	f64_: f64,
	date: ABI_Date,
	time: ABI_Time,
	dt2:  ABI_DateTime2,
	dto:  ABI_DateTimeOffset,
	dec:  ABI_Decimal,
	uuid: [16]u8,
}
#assert(size_of(ABI_Value) == 16)
#assert(align_of(ABI_Value) == 8)

// ABI_Sql_Variant_Value is a variant's inner value; `kind` is a K_* constant.
ABI_Sql_Variant_Value :: struct {
	kind:      i32,
	v:         ABI_Value,
	len:       u32,
	precision: u8,
	scale:     u8,
	max_len:   u16,
}
#assert(size_of(ABI_Sql_Variant_Value) == 32)

// ABI_Sql_Variant is a sql_variant value and its collation.
ABI_Sql_Variant :: struct {
	value:     ABI_Sql_Variant_Value,
	collation: [5]u8,
}
#assert(size_of(ABI_Sql_Variant) == 40)

// ABI_Bytes is borrowed bytes, as used by the parameter and TVP builders.
ABI_Bytes :: struct {
	ptr: rawptr,
	len: u32,
}
#assert(size_of(ABI_Bytes) == 2 * size_of(uintptr))

// ABI_Value_Arrays is one column's values: nrows entries of whichever member
// the column's kind names. Every member is the same pointer size, so the union
// is one word.
ABI_Value_Arrays :: struct #raw_union {
	u8_:  [^]u8,
	i16_: [^]i16,
	i32_: [^]i32,
	i64_: [^]i64,
	f32_: [^]f32,
	f64_: [^]f64,
	bytes: [^]ABI_Bytes,
	dec:   [^]ABI_Decimal,
	date:  [^]ABI_Date,
	time:  [^]ABI_Time,
	dt2:   [^]ABI_DateTime2,
	dto:   [^]ABI_DateTimeOffset,
	uuid:  [^][16]u8,
}
#assert(size_of(ABI_Value_Arrays) == size_of(rawptr))

// VAR_STREAMED is a VAR cell's stream marker: its offset is this value and its
// length is 0; a VAR cell is otherwise u32 off then u32 len into `in`.
VAR_STREAMED :: 0xFFFF_FFFF
