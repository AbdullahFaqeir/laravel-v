// Module lottery draws odds, as the Go port's lottery package: work that
// should happen now and then, such as sweeping expired sessions, runs when
// a draw wins. Tests fix the draws with with_results.
module lottery

import context
import rand
import sync

// Lottery is odds of winning: wins out of out_of.
pub struct Lottery {
pub:
	wins   int
	out_of int
}

// odds returns a lottery that wins wins times out of out_of.
pub fn odds(wins int, out_of int) Lottery {
	return Lottery{wins, out_of}
}

// Result is a fixed draw: whether it won, and whether it is decided at
// all (an undecided draw is drawn at random).
pub struct Result {
pub:
	won     bool
	decided bool
}

// Results decide draws, in place of chance, for tests.
pub type Results = fn () Result

const results_key = 'laravel.lottery.results'

struct Boxed {
	results Results = unsafe { nil }
}

// with_results returns a copy of ctx whose draws results decide.
pub fn with_results(ctx context.Context, results Results) context.Context {
	return context.with_value(ctx, results_key, context.Any(&Boxed{results}))
}

// draw reports whether the lottery wins: by the results the context
// carries, or else by chance.
pub fn (l Lottery) draw(ctx context.Context) bool {
	if v := ctx.value(results_key) {
		if v is &Boxed {
			if v.results != unsafe { nil } {
				r := v.results()
				if r.decided {
					return r.won
				}
			}
		}
	}
	return l.out_of > 0 && rand.intn(l.out_of) or { 0 } < l.wins
}

// always_win decides every draw as a win.
pub fn always_win() Result {
	return Result{true, true}
}

// always_lose decides every draw as a loss.
pub fn always_lose() Result {
	return Result{false, true}
}

@[heap]
struct Fixed {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	results []bool
}

// fix decides the next draws in order, and leaves the ones after them to
// chance.
pub fn fix(results ...bool) Results {
	mut f := &Fixed{
		results: results.clone()
	}
	return fn [mut f] () Result {
		f.mu.lock()
		defer {
			f.mu.unlock()
		}
		if f.results.len == 0 {
			return Result{false, false}
		}
		won := f.results[0]
		f.results.delete(0)
		return Result{won, true}
	}
}
