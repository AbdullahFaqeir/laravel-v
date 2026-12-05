module factory

import context
import os
import time
import laravel.date
import laravel.hash
import laravel.numeric
import sync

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

// The Go port's faker_test.go, but for the tests of its panics: V can't
// recover from a panic.

fn sample_values(fake &Faker) string {
	return [fake.name(), fake.email(), fake.sentence(), fake.uuid(), fake.alphanumeric(8)].join('|')
}

fn test_fakers_with_the_same_seed_make_the_same_values() {
	first := sample_values(&Faker{
		seed: 42
	})
	assert first == sample_values(&Faker{ seed: 42 })
	assert first != sample_values(&Faker{ seed: 43 })
}

fn test_fake_values_have_their_shape() {
	fake := &Faker{
		seed: 7
	}
	for _ in 0 .. 200 {
		email := fake.email()
		local, domain := email.all_before('@'), email.all_after('@')
		assert email.contains('@') && domain in ['example.com', 'example.org', 'example.net'], email
		assert local.contains('.') && local.all_before('.') != '' && local.all_after('.') != '', email
		assert local.replace('.', '').bytes().all((it >= `a` && it <= `z`) || (it >= `0` && it <= `9`)), email
		n := fake.number(3, 5)
		assert n >= 3 && n <= 5
		uuid := fake.uuid()
		assert uuid.len == 36 && uuid[14] == `4` && uuid[19] in [`8`, `9`, `a`, `b`], uuid
		sentence := fake.sentence()
		assert sentence.ends_with('.') && sentence[..1].to_upper() == sentence[..1], sentence
	}
	assert !fake.boolean(0) && fake.boolean(100)
	assert fake.pick(['draft']) == 'draft'
}

fn test_fake_numbers_times_and_addresses_stay_in_their_ranges() {
	now := time.new(year: 2026, month: 1, day: 1, nanosecond: 123_000_000)
	fake := &Faker{
		seed:  9
		clock: fn [now] () time.Time {
			return now
		}
	}
	start := time.new(year: 2025, month: 6, day: 1)
	end := time.new(year: 2025, month: 6, day: 2)
	low, high := numeric.from_int(1), numeric.from_int(999)
	mut cents := false
	for _ in 0 .. 500 {
		price := fake.decimal(1, 999, 2)
		assert price.scale() == 2 && price.cmp(low) >= 0 && price.cmp(high) <= 0, price.str()
		cents = cents || !price.equal(price.round(0))
		rating := fake.float(1.5, 2)
		assert rating >= 1.5 && rating <= 2
		at := fake.between(start, end)
		assert at.unix() >= start.unix() && at.unix() <= end.unix() && at.nanosecond == 0
		past := fake.past(time.hour)
		assert past.unix() >= now.unix() - 3600 && past.unix() <= now.unix() && past.nanosecond == 0
		future := fake.future(time.hour)
		assert future.unix() >= now.unix() && future.unix() <= now.unix() + 3600
			&& future.nanosecond == 0
		ip := fake.ipv4()
		assert ip.starts_with('192.0.2.') || ip.starts_with('198.51.100.') || ip.starts_with('203.0.113.'), ip
		last := ip.all_after_last('.').int()
		assert last >= 1 && last <= 254
		ipv6 := fake.ipv6()
		assert ipv6.starts_with('2001:db8:') && ipv6.split(':').len == 8, ipv6
		slug := fake.slug()
		assert slug.count('-') == 2 && slug == slug.to_lower() && !slug.contains(' ')
		code := fake.postal_code()
		assert code.len == 5 && code.bytes().all(it >= `0` && it <= `9`)
		country := fake.country_code()
		assert country.len == 2 && country == country.to_upper()
	}
	assert cents, 'decimal(1, 999, 2) never made a price with cents'

	// 01KDVDNA3V is 2026-01-01T00:00:00.123Z in Crockford's base32.
	first, second := fake.ulid(), fake.ulid()
	assert first.len == 26 && first.starts_with('01KDVDNA3V')
		&& first.bytes().all(crockford.contains(it.ascii_str())) && first != second
}

fn test_unique_values_dont_repeat() {
	fake := &Faker{
		seed: 1
	}
	// Far more emails than the lists of names make, so unique has to add
	// numbers to them.
	mut seen := map[string]bool{}
	for _ in 0 .. 20_000 {
		email := fake.unique().email()
		assert email !in seen, 'unique().email gave ${email} twice'
		seen[email] = true
	}
	for name, next in {
		'slug':         fn [fake] () string {
			return fake.unique().slug()
		}
		'phone_number': fn [fake] () string {
			return fake.unique().phone_number()
		}
		'url':          fn [fake] () string {
			return fake.unique().url()
		}
	} {
		mut values := map[string]bool{}
		for _ in 0 .. 5_000 {
			value := next()
			assert value !in values, 'unique().${name} gave ${value} twice'
			values[value] = true
		}
	}
	mut codes := map[string]bool{}
	for _ in 0 .. 62 * 2 {
		codes[fake.unique().alphanumeric(2)] = true
	}
	assert codes.len == 124
	mut numbers := map[int]bool{}
	for _ in 0 .. 10 {
		numbers[fake.unique().number(1, 10)] = true
	}
	assert numbers.len == 10
}

@[heap]
struct Names {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	seen  map[string]bool
	twice []string
}

fn test_unique_values_dont_repeat_across_threads() {
	fake := &Faker{}
	names := &Names{}
	mut threads := []thread{}
	for _ in 0 .. 8 {
		threads << spawn fn [fake, names] () {
			for _ in 0 .. 500 {
				name := fake.unique().name()
				mut n := unsafe { names }
				n.mu.@lock()
				if name in n.seen {
					n.twice << name
				}
				n.seen[name] = true
				n.mu.unlock()
			}
		}()
	}
	threads.wait()
	assert names.twice.len == 0 && names.seen.len == 4000
}

fn test_password_is_hashed_once_with_the_fakers_hasher() {
	fake := &Faker{
		hasher: hash.Hasher{
			rounds: 5
		}
	}
	hashed := fake.password()
	assert hash.check('password', hashed)
	assert hashed.starts_with('$2y$05$'), 'the hash has another cost: ${hashed}'
	assert fake.password() == hashed
}

fn test_fakers_from_with_share_random_values_but_keep_their_clocks_and_hashers() {
	base := &Faker{
		seed: 42
	}
	morning := time.new(year: 2026, month: 1, day: 1, hour: 9)
	evening := time.new(year: 2030, month: 6, day: 1, hour: 18)
	first := base.with(fn [morning] () time.Time {
		return morning
	}, hash.Hasher{ rounds: 4 })
	second := base.with(fn [evening] () time.Time {
		return evening
	}, hash.Hasher{ rounds: 5 })
	alone := &Faker{
		seed: 42
	}
	want := [alone.name(), alone.name(), alone.name()]
	assert [first.name(), second.name(), first.name()] == want

	mut numbers := map[int]bool{}
	for _ in 0 .. 100 {
		for fake in [base, first, second] {
			n := fake.unique().number(1, 300)
			assert n !in numbers, 'unique().number gave ${n} twice across fakers from one base'
			numbers[n] = true
		}
	}
	assert first.now() == morning
	past := second.past(time.hour)
	assert past.unix() >= evening.unix() - 3600 && past.unix() <= evening.unix()
	assert first.password().starts_with('$2y$04$') && second.password().starts_with('$2y$05$')
}

struct Draft {
mut:
	title string
	votes int
}

fn drafts() Factory[Draft] {
	return new(fn (fake &Faker) Draft {
		return Draft{
			title: fake.sentence()
			votes: 1
		}
	})
}

fn test_make_applies_states_in_order() {
	ctx := with_faker(context.background(), &Faker{})
	doubled := drafts().state(fn (_ &Faker, mut d Draft) {
		d.title = 'Draft'
		d.votes = 10
	})
	got := doubled.make_with(ctx, [fn (mut d Draft) {
		d.votes *= 2
	}])
	assert got == Draft{
		title: 'Draft'
		votes: 20
	}
	assert drafts().make(ctx).votes == 1
}

fn test_after_making_runs_after_the_states() {
	ctx := with_faker(context.background(), &Faker{})
	counted := drafts().after_making(fn (mut d Draft) {
		d.title = '${d.votes} votes'
	})
	got := counted.make_with(ctx, [fn (mut d Draft) {
		d.votes = 7
	}])
	assert got.title == '7 votes'
}

fn test_date_helpers_stay_within_bounds_and_follow_the_clock() {
	now := time.new(year: 2026, month: 6, day: 15, hour: 14, minute: 30)
	today := date.of(now)
	fake := &Faker{
		seed:  12
		clock: fn [now] () time.Time {
			return now
		}
	}
	start := date.Date{
		year:  2026
		month: 1
		day:   1
	}
	end := date.Date{
		year:  2026
		month: 1
		day:   31
	}
	for _ in 0 .. 200 {
		between := fake.date_between(start, end)
		assert !between.before(start) && !between.after(end)
		past := fake.past_date(30 * 24 * time.hour)
		assert !past.before(today.add_days(-30)) && !past.after(today)
		future := fake.future_date(14 * 24 * time.hour)
		assert !future.before(today) && !future.after(today.add_days(14))
	}
	assert fake.past_date(0) == today
	assert fake.future_date(0) == today
	assert fake.date_between(today, today) == today
}
