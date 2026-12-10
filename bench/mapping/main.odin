// Microbenchmark: mapping one result row into a struct.
//
// Three ways to write a row reader, over the same cells:
//
//   manual : constant offsets, a direct load and store per field. This is what
//            a compile-time-generated reader (the Zig model) lowers to, and the
//            compiler is free to inline it.
//   plan   : field offsets and a per-field writer resolved once per result set,
//            then an indirect writer call per cell. The `Typed_Handler` sketch.
//   switch : field offsets and type info resolved once per set, then a type
//            switch per cell — the same plan without the writer table.
//   nop    : the loop, the indirect call and the checksum only, to subtract
//            the harness from the three above.
//
// Not part of the library or the test suite. Run it by hand:
//
//   odin run bench/mapping -o:speed
//
// A cell is what a materialised row holds: `raw` is the value's bytes. Every
// row's cells point at different values, so nothing about the mapping is
// loop-invariant. Text is not copied here: the C core has already put it in the
// row (or the caller's buffer), and mapping only copies the string header, in
// every variant. The checksum consumes the mapped value, so the stores stay.

package main

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:reflect"
import "core:time"

COLS     :: 7
MCOLS    :: 8
ROWS     :: 200_000
TRIALS   :: 7
ITERS    :: 10
TEXT_ROW :: 80

Cell :: struct {
	raw: []byte,
}

User :: struct {
	id:      i64,
	age:     i32,
	score:   f64,
	active:  bool,
	name:    string,
	email:   string,
	payload: []byte,
}

Metrics :: struct {
	a, b, c, d, e, f, g, h: i64,
}

load_cell :: #force_inline proc ($T: typeid, c: Cell) -> T {
	v: T
	intrinsics.mem_copy_non_overlapping(&v, raw_data(c.raw), size_of(T))
	return v
}

//
// Hand-written readers: constant offsets, one load and store per field.
//

map_user :: proc(u: ^User, cells: []Cell) {
	u.id      = load_cell(i64,  cells[0])
	u.age     = load_cell(i32,  cells[1])
	u.score   = load_cell(f64,  cells[2])
	u.active  = load_cell(bool, cells[3])
	u.name    = string(cells[4].raw)
	u.email   = string(cells[5].raw)
	u.payload = cells[6].raw
}

map_metrics :: proc(m: ^Metrics, cells: []Cell) {
	m.a = load_cell(i64, cells[0])
	m.b = load_cell(i64, cells[1])
	m.c = load_cell(i64, cells[2])
	m.d = load_cell(i64, cells[3])
	m.e = load_cell(i64, cells[4])
	m.f = load_cell(i64, cells[5])
	m.g = load_cell(i64, cells[6])
	m.h = load_cell(i64, cells[7])
}

//
// The plan: writers chosen once from each field's type.
//

Writer :: #type proc(dst: rawptr, c: Cell) -> bool

write_i64 :: proc(dst: rawptr, c: Cell) -> bool {
	(^i64)(dst)^ = load_cell(i64, c)
	return true
}

write_i32 :: proc(dst: rawptr, c: Cell) -> bool {
	(^i32)(dst)^ = load_cell(i32, c)
	return true
}

write_f64 :: proc(dst: rawptr, c: Cell) -> bool {
	(^f64)(dst)^ = load_cell(f64, c)
	return true
}

write_bool :: proc(dst: rawptr, c: Cell) -> bool {
	(^bool)(dst)^ = load_cell(bool, c)
	return true
}

write_string :: proc(dst: rawptr, c: Cell) -> bool {
	(^string)(dst)^ = string(c.raw)
	return true
}

write_bytes :: proc(dst: rawptr, c: Cell) -> bool {
	(^[]byte)(dst)^ = c.raw
	return true
}

Field_Plan :: struct {
	offset: uintptr,
	writer: Writer,
}

Plan :: struct {
	count:  int,
	fields: [16]Field_Plan,
}

plan_build :: proc($T: typeid) -> Plan {
	p: Plan
	fields := reflect.struct_fields_zipped(T)
	p.count = len(fields.name)
	for i in 0..<p.count {
		ti := runtime.type_info_base(fields.type[i])
		w: Writer
		#partial switch _ in ti.variant {
		case ^runtime.Type_Info_Integer:
			switch ti.size {
			case 8: w = write_i64
			case 4: w = write_i32
			}
		case ^runtime.Type_Info_Float:
			w = write_f64
		case ^runtime.Type_Info_Boolean:
			w = write_bool
		case ^runtime.Type_Info_String:
			w = write_string
		case ^runtime.Type_Info_Slice:
			w = write_bytes
		}
		p.fields[i] = Field_Plan{offset = fields.offset[i], writer = w}
	}
	return p
}

map_plan :: proc(dst: rawptr, cells: []Cell, p: ^Plan) {
	for i in 0..<p.count {
		f := &p.fields[i]
		_ = f.writer(rawptr(uintptr(dst) + f.offset), cells[i])
	}
}

//
// The same plan, with the type switch per cell.
//

Switch_Field :: struct {
	offset: uintptr,
	ti:     ^runtime.Type_Info,
}

Switch_Plan :: struct {
	count:  int,
	fields: [16]Switch_Field,
}

switch_plan_build :: proc($T: typeid) -> Switch_Plan {
	p: Switch_Plan
	fields := reflect.struct_fields_zipped(T)
	p.count = len(fields.name)
	for i in 0..<p.count {
		p.fields[i] = Switch_Field{
			offset = fields.offset[i],
			ti     = runtime.type_info_base(fields.type[i]),
		}
	}
	return p
}

map_switch :: proc(dst: rawptr, cells: []Cell, p: ^Switch_Plan) {
	for i in 0..<p.count {
		f := &p.fields[i]
		at := rawptr(uintptr(dst) + f.offset)
		c := cells[i]
		#partial switch _ in f.ti.variant {
		case ^runtime.Type_Info_Integer:
			if f.ti.size == 8 {
				(^i64)(at)^ = load_cell(i64, c)
			} else {
				(^i32)(at)^ = load_cell(i32, c)
			}
		case ^runtime.Type_Info_Float:
			(^f64)(at)^ = load_cell(f64, c)
		case ^runtime.Type_Info_Boolean:
			(^bool)(at)^ = load_cell(bool, c)
		case ^runtime.Type_Info_String:
			(^string)(at)^ = string(c.raw)
		case ^runtime.Type_Info_Slice:
			(^[]byte)(at)^ = c.raw
		}
	}
}

//
// Driver.
//

Runner :: #type proc(dst: rawptr, cells: []Cell, state: rawptr)
Sum    :: #type proc(dst: rawptr) -> u64

run_user :: proc(dst: rawptr, cells: []Cell, state: rawptr) {
	map_user((^User)(dst), cells)
}

run_metrics :: proc(dst: rawptr, cells: []Cell, state: rawptr) {
	map_metrics((^Metrics)(dst), cells)
}

run_plan :: proc(dst: rawptr, cells: []Cell, state: rawptr) {
	map_plan(dst, cells, (^Plan)(state))
}

run_switch :: proc(dst: rawptr, cells: []Cell, state: rawptr) {
	map_switch(dst, cells, (^Switch_Plan)(state))
}

run_nop :: proc(dst: rawptr, cells: []Cell, state: rawptr) {
}

sum_user :: proc(dst: rawptr) -> u64 {
	u := (^User)(dst)
	s := u64(u.id) + u64(u.age) + u64(len(u.name)) + u64(len(u.email)) + u64(len(u.payload))
	if u.active {
		s += 1
	}
	return s
}

sum_metrics :: proc(dst: rawptr) -> u64 {
	m := (^Metrics)(dst)
	return u64(m.a + m.b + m.c + m.d + m.e + m.f + m.g + m.h)
}

run :: #force_no_inline proc($T: typeid, r: Runner, state: rawptr, cells: []Cell, cols: int, sum: Sum) -> (ns_per_row: f64, checksum: u64) {
	dst: T
	best := f64(1e30)
	for _ in 0..<TRIALS {
		s: u64
		start := time.tick_now()
		for _ in 0..<ITERS {
			for row in 0..<ROWS {
				r(&dst, cells[row*cols:(row+1)*cols], state)
				s += sum(&dst)
			}
		}
		d := time.tick_since(start)
		ns := f64(time.duration_nanoseconds(d)) / (f64(ROWS) * f64(ITERS))
		if ns < best {
			best = ns
			checksum = s
		}
	}
	return best, checksum
}

report :: proc(label: string, cols: int, manual, plan, sw, nop: f64, manual_cs, plan_cs, switch_cs: u64) {
	fmt.printf("%s\n", label)
	fmt.printf("  manual  %7.2f ns/row  %5.2f ns/cell  checksum %d\n", manual, manual / f64(cols), manual_cs)
	fmt.printf("  plan    %7.2f ns/row  %5.2f ns/cell  checksum %d  %.2fx manual  (%+.2f ns vs manual)\n", plan, plan / f64(cols), plan_cs, plan / manual, plan - manual)
	fmt.printf("  switch  %7.2f ns/row  %5.2f ns/cell  checksum %d  %.2fx manual  (%+.2f ns vs manual)\n", sw, sw / f64(cols), switch_cs, sw / manual, sw - manual)
	fmt.printf("  nop     %7.2f ns/row  (harness: call + checksum, no mapping)\n", nop)
}

build_cost :: proc() -> (plan_ns: f64, switch_ns: f64) {
	N :: 50_000
	s: u64

	start := time.tick_now()
	for _ in 0..<N {
		p := plan_build(User)
		s += u64(p.count) + u64(p.fields[0].offset)
	}
	plan_ns = f64(time.duration_nanoseconds(time.tick_since(start))) / N

	start = time.tick_now()
	for _ in 0..<N {
		p := switch_plan_build(User)
		s += u64(p.count) + u64(p.fields[0].offset)
	}
	switch_ns = f64(time.duration_nanoseconds(time.tick_since(start))) / N

	if s == 0 {
		fmt.println("unreachable")
	}
	return
}

main :: proc() {
	ids     := make([]i64,  ROWS)
	ages    := make([]i32,  ROWS)
	scores  := make([]f64,  ROWS)
	actives := make([]bool, ROWS)
	text    := make([]byte, ROWS * TEXT_ROW)
	numbers := make([]i64,  ROWS * MCOLS)
	defer {
		delete(ids)
		delete(ages)
		delete(scores)
		delete(actives)
		delete(text)
		delete(numbers)
	}

	for row in 0..<ROWS {
		ids[row]     = i64(row) * 3 + 1
		ages[row]    = i32(row % 100)
		scores[row]  = f64(row) * 0.25
		actives[row] = row % 2 == 0
		for k in 0..<TEXT_ROW {
			text[row*TEXT_ROW + k] = u8('a' + (row + k) % 26)
		}
		for c in 0..<MCOLS {
			numbers[row*MCOLS + c] = i64(row*MCOLS + c)
		}
	}

	user_cells := make([]Cell, ROWS * COLS)
	metrics_cells := make([]Cell, ROWS * MCOLS)
	defer {
		delete(user_cells)
		delete(metrics_cells)
	}

	for row in 0..<ROWS {
		name_len    := 4 + row % 16
		email_len   := 8 + row % 16
		payload_len := row % 24
		off := row * TEXT_ROW
		name_end    := off + name_len
		email_end   := name_end + email_len
		payload_end := email_end + payload_len

		base := row * COLS
		user_cells[base+0] = Cell{raw = mem.ptr_to_bytes(&ids[row])}
		user_cells[base+1] = Cell{raw = mem.ptr_to_bytes(&ages[row])}
		user_cells[base+2] = Cell{raw = mem.ptr_to_bytes(&scores[row])}
		user_cells[base+3] = Cell{raw = mem.ptr_to_bytes(&actives[row])}
		user_cells[base+4] = Cell{raw = text[off:name_end]}
		user_cells[base+5] = Cell{raw = text[name_end:email_end]}
		user_cells[base+6] = Cell{raw = text[email_end:payload_end]}

		mbase := row * MCOLS
		for c in 0..<MCOLS {
			metrics_cells[mbase+c] = Cell{raw = mem.ptr_to_bytes(&numbers[row*MCOLS + c])}
		}
	}

	user_plan := plan_build(User)
	user_switch_plan := switch_plan_build(User)
	metrics_plan := plan_build(Metrics)
	metrics_switch_plan := switch_plan_build(Metrics)

	u_manual, u_manual_cs := run(User, run_user, nil, user_cells, COLS, sum_user)
	u_plan, u_plan_cs := run(User, run_plan, &user_plan, user_cells, COLS, sum_user)
	u_switch, u_switch_cs := run(User, run_switch, &user_switch_plan, user_cells, COLS, sum_user)
	u_nop, _ := run(User, run_nop, nil, user_cells, COLS, sum_user)

	m_manual, m_manual_cs := run(Metrics, run_metrics, nil, metrics_cells, MCOLS, sum_metrics)
	m_plan, m_plan_cs := run(Metrics, run_plan, &metrics_plan, metrics_cells, MCOLS, sum_metrics)
	m_switch, m_switch_cs := run(Metrics, run_switch, &metrics_switch_plan, metrics_cells, MCOLS, sum_metrics)
	m_nop, _ := run(Metrics, run_nop, nil, metrics_cells, MCOLS, sum_metrics)

	build_plan_ns, build_switch_ns := build_cost()

	report("User: 4 scalars + 3 var (string, string, []byte)", COLS, u_manual, u_plan, u_switch, u_nop, u_manual_cs, u_plan_cs, u_switch_cs)
	fmt.println()
	report("Metrics: 8 i64 (scalar-only, worst case)", MCOLS, m_manual, m_plan, m_switch, m_nop, m_manual_cs, m_plan_cs, m_switch_cs)
	fmt.println()
	fmt.printf("plan build   %7.2f ns once per result set\n", build_plan_ns)
	fmt.printf("switch build %7.2f ns once per result set\n", build_switch_ns)
}
