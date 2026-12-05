module pcg

import os
import strconv

// testdata/go_rand.txt holds what Go 1.24's math/rand/v2 draws from PCG
// generators seeded as the factories seed theirs
// (tools/pcg/randvec.go).
fn test_draws_equal_go() {
	lines := os.read_lines(os.join_path(@DIR, 'testdata', 'go_rand.txt'))!
	mut gens := map[string]Rand{}
	mut checked := 0
	for line in lines {
		parts := line.split(' ')
		seed := parts[0]
		if seed !in gens {
			s := strconv.parse_uint(seed, 10, 64)!
			gens[seed] = new(new_pcg(s, s ^ u64(0x9e3779b97f4a7c15)))
		}
		mut r := gens[seed] or { panic('no generator') }
		match parts[1] {
			'u64' {
				assert r.u64().str() == parts[2], line
			}
			'u64n' {
				assert r.u64n(strconv.parse_uint(parts[2], 10, 64)!).str() == parts[3], line
			}
			'intn' {
				assert r.intn(parts[2].int()).str() == parts[3], line
			}
			'f64' {
				assert r.f64() == strconv.atof64(parts[2])!, line
			}
			'i64n' {
				assert r.i64n(parts[2].i64()).str() == parts[3], line
			}
			else {
				assert false, line
			}
		}
		gens[seed] = r
		checked++
	}
	assert checked == 160
}
