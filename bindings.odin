package mssqlish

import "core:c"

// Raw bindings for tdsproto's public header (include/tdsproto.h in that
// repository). The whole surface is declared here; the idiomatic wrapper sits
// on top in client.odin / rows.odin and is sketched in docs/api-sketch.md.

// Static archives produced by build_libs.sh / build_libs.bat into
// lib/<OS>_<ARCH>. To link a system-installed or custom build instead,
// delete the relevant import and pass
//   -extra-linker-flags:"-L/path -ltdsproto"      (Unix)
//   -extra-linker-flags:"path/to/tdsproto.lib"   (Windows)
// The import path is relative to this package directory.
when ODIN_OS == .Windows {
	foreign import lib {
		"lib/Windows_amd64/tdsproto.lib",
	}
} else when ODIN_OS == .Darwin {
	when ODIN_ARCH == .arm64 {
		foreign import lib "lib/Darwin_arm64/libtdsproto.a"
	} else {
		foreign import lib "lib/Darwin_amd64/libtdsproto.a"
	}
} else when ODIN_OS == .Linux {
	when ODIN_ARCH == .arm64 {
		foreign import lib "lib/Linux_arm64/libtdsproto.a"
	} else {
		foreign import lib "lib/Linux_amd64/libtdsproto.a"
	}
} else {
	// No prebuilt archive for this target: provide one through the linker.
	foreign import lib "system:tdsproto"
}

@(private)
@(default_calling_convention="c")
foreign lib {
	// ------------------------------------------------------------- version
	tdsp_state_size            :: proc() -> c.size_t ---
	tdsp_col_size              :: proc() -> c.size_t ---
	tdsp_meta_size             :: proc(max_cols: u16) -> c.size_t ---
	tdsp_version_major         :: proc() -> u32 ---
	tdsp_version_minor         :: proc() -> u32 ---
	tdsp_version_patch         :: proc() -> u32 ---

	// --------------------------------------------------------------- setup
	// Pass this package's own VERSION_MAJOR and VERSION_MINOR (types.odin), never
	// the runtime getters: the handshake compares the caller's header against the
	// library, and a mismatched major or newer minor is TDSP_VERSION_MISMATCH.
	tdsp_init                  :: proc(state: rawptr, state_cap: c.size_t, version_major: u32, version_minor: u32, out: ^^ABI_Core) -> ABI_Rc ---
	tdsp_set_buf               :: proc(core: ^ABI_Core, which: ABI_Buffer, p: rawptr, cap: c.size_t) -> ABI_Rc ---
	tdsp_set_str               :: proc(core: ^ABI_Core, which: ABI_Config_String, s: rawptr, len: c.size_t) -> ABI_Rc ---
	tdsp_set_u32               :: proc(core: ^ABI_Core, which: ABI_Option, v: u32) -> ABI_Rc ---
	tdsp_connect               :: proc(core: ^ABI_Core) -> ABI_Rc ---
	tdsp_reset                 :: proc(core: ^ABI_Core) ---
	tdsp_packet_size           :: proc(core: ^ABI_Core) -> u16 ---
	tdsp_encrypt_mode          :: proc(core: ^ABI_Core) -> ABI_Encrypt_Mode ---
	tdsp_in_transaction        :: proc(core: ^ABI_Core) -> c.int ---
	tdsp_session_collation     :: proc(core: ^ABI_Core, out: [^]u8) ---
	tdsp_codepage_supported    :: proc(codepage: u16) -> c.int ---

	// -------------------------------------------------------------- driving
	tdsp_in_slot               :: proc(core: ^ABI_Core, off: ^u32, len: ^u32) ---
	tdsp_in_advance            :: proc(core: ^ABI_Core, received: u32) ---
	tdsp_input_closed          :: proc(core: ^ABI_Core) ---
	tdsp_out_pending           :: proc(core: ^ABI_Core, off: ^u32, len: ^u32) -> c.int ---
	tdsp_out_advance           :: proc(core: ^ABI_Core, written: u32) ---

	tdsp_poll                  :: proc(core: ^ABI_Core) -> ^ABI_Fill ---
	tdsp_fill_ev               :: proc(f: ^ABI_Fill) -> ABI_Ev ---
	tdsp_fill_ncells           :: proc(f: ^ABI_Fill) -> u32 ---
	tdsp_fill_nbytes           :: proc(f: ^ABI_Fill) -> u32 ---
	tdsp_fill_flags            :: proc(f: ^ABI_Fill) -> u16 ---
	tdsp_fill_first            :: proc(f: ^ABI_Fill) -> u16 ---
	tdsp_fill_count            :: proc(f: ^ABI_Fill) -> u16 ---

	// ------------------------------------------------------------- requests
	tdsp_exec                  :: proc(core: ^ABI_Core, sql: rawptr, len: c.size_t) -> ABI_Rc ---
	tdsp_rpc                   :: proc(core: ^ABI_Core, proc_name: rawptr, proc_len: c.size_t, params: ^ABI_Params) -> ABI_Rc ---
	tdsp_rpc_id                :: proc(core: ^ABI_Core, proc_id: u16, params: ^ABI_Params) -> ABI_Rc ---
	tdsp_skip                  :: proc(core: ^ABI_Core, cells: u32) -> ABI_Rc ---
	tdsp_cancel                :: proc(core: ^ABI_Core) -> ABI_Rc ---
	tdsp_close                 :: proc(core: ^ABI_Core) -> ABI_Rc ---
	tdsp_param_current         :: proc(core: ^ABI_Core) -> u16 ---
	tdsp_param_supply          :: proc(core: ^ABI_Core, ptr: rawptr, len: u32, more: c.int) -> ABI_Rc ---

	// ------------------------------------------------------------ builders
	tdsp_params_size           :: proc(nparams: c.size_t) -> c.size_t ---
	tdsp_params_init           :: proc(state: rawptr, nparams: c.size_t) -> ^ABI_Params ---
	tdsp_params_at             :: proc(ps: ^ABI_Params, i: c.size_t) -> ^ABI_Param ---
	tdsp_param_name            :: proc(p: ^ABI_Param, name: ABI_Bytes) -> ABI_Rc ---
	tdsp_param_flags           :: proc(p: ^ABI_Param, flags: u32) -> ABI_Rc ---
	tdsp_param_set             :: proc(p: ^ABI_Param, kind: i32, v: ABI_Value, scale: u8) -> ABI_Rc ---
	tdsp_param_decimal         :: proc(p: ^ABI_Param, v: ^ABI_Decimal, precision: u8, scale: u8) -> ABI_Rc ---
	tdsp_param_uniqueidentifier:: proc(p: ^ABI_Param, uuid: ^[16]u8) -> ABI_Rc ---
	tdsp_param_nvarchar        :: proc(p: ^ABI_Param, ptr: rawptr, len: u32, max_len: u16) -> ABI_Rc ---
	tdsp_param_varbinary       :: proc(p: ^ABI_Param, ptr: rawptr, len: u32, max_len: u16) -> ABI_Rc ---
	tdsp_param_xml             :: proc(p: ^ABI_Param, ptr: rawptr, len: u32) -> ABI_Rc ---
	tdsp_param_total           :: proc(p: ^ABI_Param, total: u64) -> ABI_Rc ---
	tdsp_param_udt             :: proc(p: ^ABI_Param, tname: ^ABI_Type_Name, value: ABI_Bytes) -> ABI_Rc ---
	tdsp_param_sql_variant     :: proc(p: ^ABI_Param, v: ^ABI_Sql_Variant) -> ABI_Rc ---
	tdsp_param_table           :: proc(p: ^ABI_Param, t: ^ABI_Tvp) -> ABI_Rc ---
	tdsp_type_name_size        :: proc() -> c.size_t ---
	tdsp_type_name_init        :: proc(state: rawptr) -> ^ABI_Type_Name ---
	tdsp_type_name_set         :: proc(n: ^ABI_Type_Name, db: ABI_Bytes, schema: ABI_Bytes, type: ABI_Bytes) -> ABI_Rc ---
	tdsp_type_name_get         :: proc(n: ^ABI_Type_Name, db: ^ABI_Bytes, schema: ^ABI_Bytes, type: ^ABI_Bytes) -> ABI_Rc ---
	tdsp_tvp_size              :: proc(ncols: u16) -> c.size_t ---
	tdsp_tvp_col_size          :: proc() -> c.size_t ---
	tdsp_tvp_init              :: proc(state: rawptr, ncols: u16, nrows: u32) -> ^ABI_Tvp ---
	tdsp_tvp_type              :: proc(t: ^ABI_Tvp, schema: ABI_Bytes, type: ABI_Bytes) -> ABI_Rc ---
	tdsp_tvp_col_shape         :: proc(t: ^ABI_Tvp, i: u16, kind: i32, nullable: u8, precision: u8, scale: u8, max_len: u16) -> ABI_Rc ---
	tdsp_tvp_col_values        :: proc(t: ^ABI_Tvp, i: u16, v: ABI_Value_Arrays) -> ABI_Rc ---
	tdsp_tvp_col_nulls         :: proc(t: ^ABI_Tvp, i: u16, nulls: [^]u8) -> ABI_Rc ---
	tdsp_tvp_col_udt           :: proc(t: ^ABI_Tvp, i: u16, udt: ^ABI_Type_Name) -> ABI_Rc ---

	// --------------------------------------------------------------- bulk copy
	tdsp_bulk_size             :: proc(ncols: u16) -> c.size_t ---
	tdsp_bulk_init             :: proc(state: rawptr, ncols: u16) -> ^ABI_Bulk ---
	tdsp_bulk_table            :: proc(b: ^ABI_Bulk, table: ^ABI_Type_Name) -> ABI_Rc ---
	tdsp_bulk_col              :: proc(b: ^ABI_Bulk, i: u16, name: ABI_Bytes, kind: i32, nullable: u8, precision: u8, scale: u8, max_len: u16) -> ABI_Rc ---
	tdsp_bulk_options          :: proc(b: ^ABI_Bulk, flags: u32) -> ABI_Rc ---
	tdsp_bulk_begin            :: proc(core: ^ABI_Core, b: ^ABI_Bulk) -> ABI_Rc ---
	tdsp_bulk_values           :: proc(core: ^ABI_Core, b: ^ABI_Bulk, i: u16, v: ABI_Value_Arrays) -> ABI_Rc ---
	tdsp_bulk_nulls            :: proc(core: ^ABI_Core, b: ^ABI_Bulk, i: u16, nulls: [^]u8) -> ABI_Rc ---
	tdsp_bulk_rows             :: proc(core: ^ABI_Core, b: ^ABI_Bulk, nrows: u32) -> ABI_Rc ---
	tdsp_bulk_end              :: proc(core: ^ABI_Core, b: ^ABI_Bulk) -> ABI_Rc ---

	// --------------------------------------------------------- event data
	tdsp_error_number          :: proc(core: ^ABI_Core) -> i32 ---
	tdsp_error_class           :: proc(core: ^ABI_Core) -> u8 ---
	tdsp_error_state           :: proc(core: ^ABI_Core) -> u8 ---
	tdsp_error_text            :: proc(core: ^ABI_Core, off: ^u32, len: ^u32) ---
	tdsp_required              :: proc(core: ^ABI_Core) -> u32 ---
	tdsp_done_affected         :: proc(core: ^ABI_Core) -> u64 ---
	tdsp_done_flags            :: proc(core: ^ABI_Core) -> u16 ---
	tdsp_envchange             :: proc(core: ^ABI_Core, kind: ^u8, off: ^u32, len: ^u32, packet_size: ^u16) ---
	tdsp_login                 :: proc(core: ^ABI_Core, tds: ^u32, major: ^u16, minor: ^u16, build: ^u16) ---
	tdsp_routing               :: proc(core: ^ABI_Core, off: ^u32, len: ^u32, port: ^u16) ---

	// --------------------------------------------------------------- result
	tdsp_ncols                 :: proc(core: ^ABI_Core) -> u16 ---
	tdsp_col_kind              :: proc(core: ^ABI_Core, i: u16) -> ABI_Cell_Kind ---
	tdsp_col_tds_type          :: proc(core: ^ABI_Core, i: u16) -> u8 ---
	tdsp_col_elem              :: proc(core: ^ABI_Core, i: u16) -> u16 ---
	tdsp_col_max_len           :: proc(core: ^ABI_Core, i: u16) -> u16 ---
	tdsp_col_scale             :: proc(core: ^ABI_Core, i: u16) -> u8 ---
	tdsp_col_precision         :: proc(core: ^ABI_Core, i: u16) -> u8 ---
	tdsp_col_nullable          :: proc(core: ^ABI_Core, i: u16) -> u8 ---
	tdsp_col_encoding          :: proc(core: ^ABI_Core, i: u16) -> ABI_Encoding ---
	tdsp_col_codepage          :: proc(core: ^ABI_Core, i: u16) -> u16 ---
	tdsp_col_collation         :: proc(core: ^ABI_Core, i: u16, out: [^]u8) ---
	tdsp_col_name_utf8_size    :: proc(core: ^ABI_Core, i: u16) -> u32 ---
	tdsp_col_name_utf8         :: proc(core: ^ABI_Core, i: u16, dst: [^]u8, cap: c.size_t, used: ^c.size_t) -> ABI_Rc ---
	tdsp_col_name_ref          :: proc(core: ^ABI_Core, i: u16, off: ^u32, len: ^u16) ---
	tdsp_name_utf8             :: proc(src: rawptr, len: u32, dst: [^]u8, cap: c.size_t, used: ^c.size_t) -> ABI_Rc ---
	tdsp_col_udt_db            :: proc(core: ^ABI_Core, i: u16, off: ^u32, len: ^u16) ---
	tdsp_col_udt_schema        :: proc(core: ^ABI_Core, i: u16, off: ^u32, len: ^u16) ---
	tdsp_col_udt_type          :: proc(core: ^ABI_Core, i: u16, off: ^u32, len: ^u16) ---
	tdsp_col_udt_assembly      :: proc(core: ^ABI_Core, i: u16, off: ^u32, len: ^u16) ---

	// -------------------------------------------------------------- streams
	tdsp_stream_view           :: proc(core: ^ABI_Core, off: ^u32, len: ^u32, more: ^c.int) -> ABI_Rc ---
	tdsp_stream_raw            :: proc(core: ^ABI_Core, dst: rawptr, cap: c.size_t, used: ^c.size_t, more: ^c.int) -> ABI_Rc ---
	tdsp_stream_utf8           :: proc(core: ^ABI_Core, dst: rawptr, cap: c.size_t, used: ^c.size_t, more: ^c.int) -> ABI_Rc ---
	tdsp_stream_utf16          :: proc(core: ^ABI_Core, dst: rawptr, cap: c.size_t, used: ^c.size_t, more: ^c.int) -> ABI_Rc ---
	tdsp_stream_skip           :: proc(core: ^ABI_Core) -> ABI_Rc ---

	// ------------------------------------------------------- inline text
	tdsp_utf8                  :: proc(core: ^ABI_Core, col: u16, src: rawptr, len: u32, dst: rawptr, cap: c.size_t, used: ^c.size_t) -> ABI_Rc ---
	tdsp_utf16                 :: proc(core: ^ABI_Core, col: u16, src: rawptr, len: u32, dst: rawptr, cap: c.size_t, used: ^c.size_t) -> ABI_Rc ---
	tdsp_text_utf8             :: proc(encoding: ABI_Encoding, collation: [^]u8, src: rawptr, len: u32, dst: [^]u8, cap: c.size_t, used: ^c.size_t) -> ABI_Rc ---
	tdsp_text_utf16            :: proc(encoding: ABI_Encoding, collation: [^]u8, src: rawptr, len: u32, dst: rawptr, cap: c.size_t, used: ^c.size_t) -> ABI_Rc ---

	tdsp_sql_variant_decode    :: proc(src: rawptr, len: u32, out: ^ABI_Sql_Variant, encoding: ^u8) -> ABI_Rc ---

	// ------------------------------------------------------------- auth
	tdsp_auth_token            :: proc(core: ^ABI_Core, off: ^u32, len: ^u32) ---
	tdsp_auth                  :: proc(core: ^ABI_Core, token: rawptr, len: c.size_t) -> ABI_Rc ---
	tdsp_tls_started           :: proc(core: ^ABI_Core) -> ABI_Rc ---
	tdsp_tls_stopped           :: proc(core: ^ABI_Core) -> ABI_Rc ---
}
