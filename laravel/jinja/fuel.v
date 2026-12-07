module jinja

// FuelTracker counts the fuel a render spends, as MiniJinja's with its
// fuel feature: most instructions cost one, and the bookkeeping ones
// nothing. A render's macros and includes share its tracker.
@[heap]
struct FuelTracker {
	initial u64
mut:
	remaining i64
}

fn new_fuel_tracker(fuel ?u64) &FuelTracker {
	f := fuel or { return unsafe { nil } }
	return &FuelTracker{
		initial:   f
		remaining: i64(f)
	}
}

// track spends an instruction's fuel, failing with out_of_fuel once none
// is left.
fn (mut t FuelTracker) track(op Op) ! {
	cost := fuel_for_op(op)
	if cost != 0 {
		old := t.remaining
		t.remaining -= cost
		if old - cost <= 0 {
			return error_of(.out_of_fuel)
		}
	}
}

fn (t &FuelTracker) remaining_fuel() u64 {
	return u64(t.remaining)
}

fn (t &FuelTracker) consumed() u64 {
	r := t.remaining_fuel()
	return if t.initial > r { t.initial - r } else { 0 }
}

fn fuel_for_op(op Op) i64 {
	return match op {
		.begin_capture, .push_loop, .push_did_not_iterate, .push_with, .pop_frame,
		.pop_loop_frame, .dup_top, .discard_top, .push_auto_escape, .pop_auto_escape,
		.export_locals, .load_blocks, .build_macro, .return_ {
			0
		}
		else {
			1
		}
	}
}

// fuel_levels is the fuel spent and left, when the environment sets fuel.
pub fn (s &State) fuel_levels() ?(u64, u64) {
	if isnil(s.fuel_tracker) {
		return none
	}
	return s.fuel_tracker.consumed(), s.fuel_tracker.remaining_fuel()
}
