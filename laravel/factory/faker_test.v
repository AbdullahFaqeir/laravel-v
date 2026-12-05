module factory

import os
import time
import laravel.date

// testdata/go_faker.tsv holds what the Go port's Faker makes with three
// seeds, call after call (tools/faker/fakervec.go, run with stubs for its
// imports). A V faker with the same seed must make the same values.
fn test_fakers_make_the_go_ports_values() {
	lines := os.read_lines(os.join_path(@DIR, 'testdata', 'go_faker.tsv'))!
	clock := fn () time.Time {
		return time.new(year: 2026, month: 11, day: 12, hour: 10, minute: 30, second: 15, nanosecond: 500)
	}
	mut fakers := map[string]&Faker{}
	mut wide := map[string]&Faker{}
	mut i := 0
	for line in lines {
		parts := line.split('\t')
		seed, method, want := parts[0], parts[1], parts[2].replace('\\n', '\n')
		if seed !in fakers {
			fakers[seed] = &Faker{
				seed:  seed.u64()
				clock: clock
			}
			wide[seed] = &Faker{
				seed: seed.u64()
			}
		}
		f := fakers[seed] or { panic('no faker') }
		w := wide[seed] or { panic('no faker') }
		got := match method {
			'name' { f.name() }
			'first_name' { f.first_name() }
			'last_name' { f.last_name() }
			'user_name' { f.user_name() }
			'email' { f.email() }
			'word' { f.word() }
			'words' { f.words(5) }
			'slug' { f.slug() }
			'sentence' { f.sentence() }
			'paragraph' { f.paragraph() }
			'paragraphs' { f.paragraphs(2) }
			'number' { f.number(-50, 50).str() }
			'decimal' { f.decimal(1, 999, 2).str() }
			'float' { f.float(0, 5).strg() }
			'boolean' { f.boolean(25).str() }
			'pick' { f.pick(['a', 'b', 'c', 'd']) }
			'past' { f.past(48 * time.hour).format_rfc3339()[..19] + 'Z' }
			'future' { f.future(30 * time.minute).format_rfc3339()[..19] + 'Z' }
			'between' { f.between(time.unix(1700000000), time.unix(1800000000)).format_rfc3339()[..19] + 'Z' }
			'past_date' { f.past_date(400 * 24 * time.hour).str() }
			'future_date' { f.future_date(10 * 24 * time.hour).str() }
			'date_between' { f.date_between(date.of(time.unix(1700000000)), date.of(time.unix(1710000000))).str() }
			'company' { f.company() }
			'city' { f.city() }
			'state' { f.state() }
			'postal_code' { f.postal_code() }
			'country' { f.country() }
			'country_code' { f.country_code() }
			'street_address' { f.street_address() }
			'phone_number' { f.phone_number() }
			'url' { f.url() }
			'ipv4' { f.ipv4() }
			'ipv6' { f.ipv6() }
			'uuid' { f.uuid() }
			'ulid' { f.ulid() }
			'alphanumeric' { f.alphanumeric(12) }
			'unique_name' { f.unique().name() }
			'unique_email' { f.unique().email() }
			'unique_word' { f.unique().word() }
			'unique_slug' { f.unique().slug() }
			'unique_number' { f.unique().number(1, 5).str() }
			'unique_alphanumeric' { f.unique().alphanumeric(3) }
			'many_words' { w.unique().word() }
			'many_numbers' { w.unique().number(1, 6).str() }
			else { 'unknown method ${method}' }
		}
		if method == 'float' {
			assert got.f64() == want.f64(), '${seed} ${method}: ${got}, want ${want}'
		} else {
			assert got == want, '${seed} ${method}: ${got}, want ${want}'
		}
		i++
	}
	assert i == 876
}
