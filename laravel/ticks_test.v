module laravel

import time

// The Go port's TestTickJitterStaysWithinItsBounds.
fn test_tick_jitter_stays_within_its_bounds() {
	tick := Tick{
		every:  10 * time.second
		jitter: 2 * time.second
	}
	for _ in 0 .. 1000 {
		wait := tick.wait()
		assert wait >= 8 * time.second && wait <= 12 * time.second, 'waited ${wait}, want 8s to 12s'
	}
}
