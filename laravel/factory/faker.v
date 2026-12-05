module factory

import context
import math
import crypto.rand as crand
import encoding.binary
import strconv
import sync
import time
import laravel.config
import laravel.date
import laravel.hash
import laravel.numeric
import laravel.pcg

const faker_key = 'laravel.factory.faker'

// with_faker returns a copy of ctx whose factories draw their values from
// fake.
pub fn with_faker(ctx context.Context, fake &Faker) context.Context {
	return context.with_value(ctx, faker_key, context.Any(fake))
}

// faker_of returns the faker that ctx carries, from with_faker. Without
// one, it returns a new faker, with the hashing rounds and the clock of
// the application that ctx carries, if it carries one.
pub fn faker_of(ctx context.Context) &Faker {
	if v := ctx.value(faker_key) {
		if v is &Faker {
			return v
		}
	}
	cfg := config.lookup(ctx) or { return &Faker{} }
	return &Faker{
		hasher: hash.Hasher{
			rounds: cfg.hashing.rounds
		}
		clock:  fn [ctx] () time.Time {
			return date.now(ctx)
		}
	}
}

// Faker makes realistic fake data, such as names, email addresses, text
// and times, for factory definitions and states. Its methods are safe to
// call from several threads.
//
// The zero Faker has a random seed, reads time.now and hashes with 12
// bcrypt rounds. Factories read theirs from the context with faker_of;
// db:seed and laraveltest give the context one.
@[heap]
pub struct Faker {
pub:
	// hasher hashes the password that password returns. The zero value
	// uses 12 bcrypt rounds.
	hasher hash.Hasher
	// seed starts the random values, so two fakers with one seed make the
	// same values. Zero picks a random seed.
	seed u64
	// clock returns the time that now, past and future start from. Without
	// it, the faker reads time.now. Fakers from faker_of and laraveltest
	// read the application's clock, so travelling in time in a test moves
	// the times they make.
	clock fn () time.Time = unsafe { nil }
mut:
	once     &sync.Once  = sync.new_once()
	source   &Source     = unsafe { nil }
	mu       &sync.Mutex = sync.new_mutex()
	password string
}

// Source is the random values of a faker, and the values that its unique
// gave out, by the method that made them.
@[heap]
struct Source {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	rand   pcg.Rand
	unique map[string]map[string]bool
}

// with returns a faker that shares f's random values, seed and unique
// history, with its own clock and hasher, for a test that runs several
// applications from one seeded faker.
pub fn (f &Faker) with(clock fn () time.Time, hasher hash.Hasher) &Faker {
	return &Faker{
		hasher: hasher
		seed:   f.seed
		clock:  clock
		source: f.shared()
	}
}

// shared returns the faker's source, made from its seed when first used.
fn (f &Faker) shared() &Source {
	mut held := unsafe { f }
	held.once.do_with_param(fn (mut f Faker) {
		if f.source != unsafe { nil } {
			return
		}
		mut seed := f.seed
		if seed == 0 {
			seed = binary.little_endian_u64(crand.bytes(8) or { []u8{len: 8} })
		}
		f.source = &Source{
			rand: pcg.new(pcg.new_pcg(seed, seed ^ u64(0x9e3779b97f4a7c15)))
		}
	}, held)
	return held.source
}

// draw calls value with the faker's random values while it holds their
// lock.
fn draw[T](f &Faker, value fn (mut r pcg.Rand) T) T {
	mut s := f.shared()
	s.mu.@lock()
	defer {
		s.mu.unlock()
	}
	return value(mut s.rand)
}

fn pick(mut r pcg.Rand, items []string) string {
	return items[r.intn(items.len)]
}

// name returns a random full name, such as "Ayla Hirthe".
pub fn (f &Faker) name() string {
	return draw(f, fn (mut r pcg.Rand) string {
		first := pick(mut r, first_names)
		return first + ' ' + pick(mut r, last_names)
	})
}

// first_name returns a random first name.
pub fn (f &Faker) first_name() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return pick(mut r, first_names)
	})
}

// last_name returns a random last name.
pub fn (f &Faker) last_name() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return pick(mut r, last_names)
	})
}

// user_name returns a random username, such as "ayla.hirthe" or "ayla42".
pub fn (f &Faker) user_name() string {
	return draw(f, fn (mut r pcg.Rand) string {
		first := email_part(pick(mut r, first_names))
		if r.intn(2) == 0 {
			return first + '.' + email_part(pick(mut r, last_names))
		}
		return first + r.intn(100).str()
	})
}

// email returns a random email address at a reserved example domain
// (example.com, example.org or example.net), so mail sent to it reaches
// no real inbox.
pub fn (f &Faker) email() string {
	return draw(f, fn (mut r pcg.Rand) string {
		first := email_part(pick(mut r, first_names))
		last := email_part(pick(mut r, last_names))
		return first + '.' + last + '@' + pick(mut r, email_domains)
	})
}

// email_part lowercases an ASCII name for an email address or a username,
// leaving out punctuation such as apostrophes (O'Reilly is oreilly).
fn email_part(name string) string {
	mut b := []u8{cap: name.len}
	for c in name.bytes() {
		if c >= `A` && c <= `Z` {
			b << c + (`a` - `A`)
		} else if (c >= `a` && c <= `z`) || (c >= `0` && c <= `9`) {
			b << c
		}
	}
	return b.bytestr()
}

// word returns a random lorem ipsum word.
pub fn (f &Faker) word() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return pick(mut r, words)
	})
}

// words returns count random lorem ipsum words, with spaces between. It
// panics when count is negative.
pub fn (f &Faker) words(count int) string {
	if count < 0 {
		panic('factory: words needs a count that is not negative')
	}
	return draw(f, fn [count] (mut r pcg.Rand) string {
		return words_of(mut r, count)
	})
}

fn words_of(mut r pcg.Rand, count int) string {
	mut picked := []string{cap: count}
	for _ in 0 .. count {
		picked << pick(mut r, words)
	}
	return picked.join(' ')
}

// slug returns three random lorem ipsum words joined by hyphens, such as
// "dolor-sit-amet".
pub fn (f &Faker) slug() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return words_of(mut r, 3).replace(' ', '-')
	})
}

// sentence returns a lorem ipsum sentence of four to ten words.
pub fn (f &Faker) sentence() string {
	return draw(f, sentence)
}

fn sentence(mut r pcg.Rand) string {
	text := words_of(mut r, 4 + r.intn(7))
	return text[..1].to_upper() + text[1..] + '.'
}

// paragraph returns a lorem ipsum paragraph of three to six sentences.
pub fn (f &Faker) paragraph() string {
	return draw(f, paragraph)
}

fn paragraph(mut r pcg.Rand) string {
	n := 3 + r.intn(4)
	mut sentences := []string{cap: n}
	for _ in 0 .. n {
		sentences << sentence(mut r)
	}
	return sentences.join(' ')
}

// paragraphs returns count lorem ipsum paragraphs with blank lines between.
// It panics when count is negative.
pub fn (f &Faker) paragraphs(count int) string {
	if count < 0 {
		panic('factory: paragraphs needs a count that is not negative')
	}
	return draw(f, fn [count] (mut r pcg.Rand) string {
		mut all := []string{cap: count}
		for _ in 0 .. count {
			all << paragraph(mut r)
		}
		return all.join('\n\n')
	})
}

// number returns a random whole number from low to high, both included. It
// panics when low is greater than high.
pub fn (f &Faker) number(low int, high int) int {
	if low > high {
		panic('factory: number needs low to be less than or equal to high')
	}
	span := u64(i64(high)) - u64(i64(low))
	if span == max_u64 {
		return draw(f, fn (mut r pcg.Rand) int {
			return int(r.u64())
		})
	}
	return draw(f, fn [low, span] (mut r pcg.Rand) int {
		return int(u64(i64(low)) + r.u64n(span + 1))
	})
}

// decimal returns a random numeric.Decimal from low to high, both
// included, with scale digits after the point, such as a price from
// decimal(1, 999, 2). It panics when scale is outside 0 to 18, low is
// greater than high, or a bound overflows i64 once scaled.
pub fn (f &Faker) decimal(low i64, high i64, scale int) numeric.Decimal {
	if scale < 0 || scale > 18 {
		panic('factory: decimal takes 0 to 18 decimal places')
	}
	if low > high {
		panic('factory: decimal needs low to be less than or equal to high')
	}
	mut factor := i64(1)
	for _ in 0 .. scale {
		factor *= 10
	}
	low_scaled := mul_i64(low, factor) or { panic('factory: the range of decimal overflows when scaled') }
	high_scaled := mul_i64(high, factor) or {
		panic('factory: the range of decimal overflows when scaled')
	}
	span := u64(high_scaled) - u64(low_scaled)
	return draw(f, fn [span, low_scaled, scale] (mut r pcg.Rand) numeric.Decimal {
		if span == max_u64 {
			return numeric.new(i64(r.u64()), scale)
		}
		return numeric.new(i64(u64(low_scaled) + r.u64n(span + 1)), scale)
	})
}

fn mul_i64(a i64, b i64) ?i64 {
	if a == 0 || b == 0 {
		return 0
	}
	product := a * b
	if product / b != a {
		return none
	}
	return product
}

// float returns a random float from low, included, to high, not included,
// such as a rating from float(0, 5). When low equals high it returns low.
// It panics when a bound isn't finite or low is greater than high.
pub fn (f &Faker) float(low f64, high f64) f64 {
	if math.is_nan(low) || math.is_inf(low, 0) || math.is_nan(high) || math.is_inf(high, 0) {
		panic('factory: the bounds of float must be finite numbers')
	}
	if low > high {
		panic('factory: float needs low to be less than or equal to high')
	}
	if low == high {
		return low
	}
	return draw(f, fn [low, high] (mut r pcg.Rand) f64 {
		return low + r.f64() * (high - low)
	})
}

// boolean returns true with a percentage chance (0 to 100), so
// boolean(25) is true about one call in four.
pub fn (f &Faker) boolean(percent int) bool {
	return draw(f, fn [percent] (mut r pcg.Rand) bool {
		return r.intn(100) < percent
	})
}

// pick returns a random item of a list. It panics when the list is empty.
pub fn (f &Faker) pick[T](items []T) T {
	if items.len == 0 {
		panic('factory: pick needs at least one item')
	}
	i := draw(f, fn [items] [T](mut r pcg.Rand) int {
		return r.intn(items.len)
	})
	return items[i]
}

// past returns a random time up to d before now, in whole seconds. It
// panics when d is negative.
pub fn (f &Faker) past(d time.Duration) time.Time {
	return f.shifted('past', d, -1)
}

// future returns a random time up to d after now, in whole seconds. It
// panics when d is negative.
pub fn (f &Faker) future(d time.Duration) time.Time {
	return f.shifted('future', d, 1)
}

// shifted returns now in whole seconds, moved a random whole number of
// seconds, up to d, the way sign says.
fn (f &Faker) shifted(method string, d time.Duration, sign i64) time.Time {
	if d < 0 {
		panic('factory: ${method} needs a duration that is not negative')
	}
	now := whole_seconds(f.now())
	if d == 0 {
		return now
	}
	span := draw(f, fn [d] (mut r pcg.Rand) time.Duration {
		return random_span(mut r, d)
	})
	return now.add(time.Duration(sign) * span)
}

// whole_seconds cuts a time to whole seconds.
fn whole_seconds(t time.Time) time.Time {
	cut := time.unix(t.unix())
	return if t.is_local { cut.local() } else { cut }
}

// between returns a random time from start to end, both included, in
// whole seconds. It panics when start is after end.
pub fn (f &Faker) between(start time.Time, end time.Time) time.Time {
	if start.unix() > end.unix() || (start.unix() == end.unix() && start.nanosecond > end.nanosecond) {
		panic('factory: between needs start to be on or before end')
	}
	span := u64(end.unix() - start.unix())
	at := draw(f, fn [start, span] (mut r pcg.Rand) i64 {
		return start.unix() + i64(r.u64n(span + 1))
	})
	t := time.unix(at)
	return if start.is_local { t.local() } else { t }
}

// past_date returns a calendar date up to d before today. It panics when d
// is negative.
pub fn (f &Faker) past_date(d time.Duration) date.Date {
	if d < 0 {
		panic('factory: past_date needs a duration that is not negative')
	}
	now := f.now()
	return f.date_between(date.of(now.add(-d)), date.of(now))
}

// future_date returns a calendar date up to d after today. It panics when
// d is negative.
pub fn (f &Faker) future_date(d time.Duration) date.Date {
	if d < 0 {
		panic('factory: future_date needs a duration that is not negative')
	}
	now := f.now()
	return f.date_between(date.of(now), date.of(now.add(d)))
}

// date_between returns a calendar date from start to end, both included.
// It panics when start is after end.
pub fn (f &Faker) date_between(start date.Date, end date.Date) date.Date {
	if start.after(end) {
		panic('factory: date_between needs start to be on or before end')
	}
	days := start.days_until(end)
	n := draw(f, fn [days] (mut r pcg.Rand) int {
		return r.intn(days + 1)
	})
	return start.add_days(n)
}

// now returns the time of the faker's clock. Use it for the times of
// factory definitions, so a test that travels in time moves them:
//
//	email_verified_at: fake.now()
pub fn (f &Faker) now() time.Time {
	if f.clock == unsafe { nil } {
		return time.now()
	}
	return f.clock()
}

// random_span returns a whole number of seconds from one to d.
fn random_span(mut r pcg.Rand, d time.Duration) time.Duration {
	whole := i64(d / time.second)
	return time.Duration(1 + r.i64n(if whole > 1 { whole } else { 1 })) * time.second
}

// company returns a random company name, such as "Hirthe Group".
pub fn (f &Faker) company() string {
	return draw(f, fn (mut r pcg.Rand) string {
		last := pick(mut r, last_names)
		return last + ' ' + pick(mut r, company_suffixes)
	})
}

// city returns a random city name.
pub fn (f &Faker) city() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return pick(mut r, cities)
	})
}

// state returns the name of a random US state, such as "Texas".
pub fn (f &Faker) state() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return pick(mut r, states)
	})
}

// postal_code returns a random five-digit postal code, such as "04102".
pub fn (f &Faker) postal_code() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return '${501 + r.intn(99000):05}'
	})
}

// country returns a random country's name, such as "Portugal".
pub fn (f &Faker) country() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return countries[r.intn(countries.len)].name
	})
}

// country_code returns a random two-letter ISO 3166 country code, such as
// "PT".
pub fn (f &Faker) country_code() string {
	return draw(f, fn (mut r pcg.Rand) string {
		return countries[r.intn(countries.len)].code
	})
}

// street_address returns a random street address, such as "4120 Maple
// Avenue".
pub fn (f &Faker) street_address() string {
	return draw(f, fn (mut r pcg.Rand) string {
		number := 1 + r.intn(9999)
		street := pick(mut r, street_names)
		return '${number} ${street} ${pick(mut r, street_suffixes)}'
	})
}

// phone_number returns a random phone number in the reserved 555 range,
// such as "(412) 555-0187".
pub fn (f &Faker) phone_number() string {
	return draw(f, fn (mut r pcg.Rand) string {
		area := 201 + r.intn(780)
		line := 100 + r.intn(100)
		return '(${area}) 555-${line:04}'
	})
}

// url returns a random HTTPS URL on a reserved example domain.
pub fn (f &Faker) url() string {
	return draw(f, fn (mut r pcg.Rand) string {
		host := pick(mut r, words)
		return 'https://' + host + '.' + pick(mut r, email_domains)
	})
}

// ipv4 returns a random IPv4 address in a documentation range
// (192.0.2.0/24, 198.51.100.0/24 or 203.0.113.0/24), so it never reaches a
// real host.
pub fn (f &Faker) ipv4() string {
	return draw(f, fn (mut r pcg.Rand) string {
		network := pick(mut r, ['192.0.2', '198.51.100', '203.0.113'])
		return network + '.' + (1 + r.intn(254)).str()
	})
}

// ipv6 returns a random IPv6 address in the 2001:db8::/32 documentation
// range, such as "2001:db8:85a3:8d3:1319:8a2e:370:7348".
pub fn (f &Faker) ipv6() string {
	return draw(f, fn (mut r pcg.Rand) string {
		mut groups := ['2001', 'db8']
		for _ in 0 .. 6 {
			groups << strconv.format_uint(r.u64n(1 << 16), 16)
		}
		return groups.join(':')
	})
}

// uuid returns a random version 4 UUID, such as
// "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed".
pub fn (f &Faker) uuid() string {
	return draw(f, fn (mut r pcg.Rand) string {
		mut b := []u8{len: 16}
		for i in 0 .. 16 {
			b[i] = u8(r.u64n(256))
		}
		b[6] = (b[6] & 0x0f) | 0x40
		b[8] = (b[8] & 0x3f) | 0x80
		h := b.hex()
		return '${h[0..8]}-${h[8..12]}-${h[12..16]}-${h[16..20]}-${h[20..]}'
	})
}

// ulid returns a random ULID stamped with now, such as
// "01JD4V9Q8Y6X0F3W2K7RNC5MZB".
pub fn (f &Faker) ulid() string {
	ms := u64(f.now().unix_milli())
	return draw(f, fn [ms] (mut r pcg.Rand) string {
		mut hi := (ms << 16) | r.u64n(1 << 16)
		mut lo := r.u64()
		mut b := []u8{len: 26}
		for i := 25; i >= 0; i-- {
			b[i] = crockford[lo & 31]
			lo = (lo >> 5) | (hi << 59)
			hi >>= 5
		}
		return b.bytestr()
	})
}

// crockford is the alphabet of Crockford's base32, which a ULID is written
// in.
const crockford = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'

const alphanumerics = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'

// alphanumeric returns a random string of length ASCII letters and digits.
// It panics when length is negative.
pub fn (f &Faker) alphanumeric(length int) string {
	if length < 0 {
		panic('factory: alphanumeric needs a length that is not negative')
	}
	return draw(f, fn [length] (mut r pcg.Rand) string {
		mut b := []u8{len: length}
		for i in 0 .. length {
			b[i] = alphanumerics[r.intn(alphanumerics.len)]
		}
		return b.bytestr()
	})
}

// password returns a bcrypt hash of "password", so a test can sign in as
// a user that a factory made. The faker hashes it once, with its hasher,
// and gives the same hash after that, so making many users hashes once.
//
// password panics when the hasher can't hash, which happens only when its
// rounds are outside hash.min_rounds and hash.max_rounds.
pub fn (f &Faker) password() string {
	mut held := unsafe { f }
	held.mu.@lock()
	defer {
		held.mu.unlock()
	}
	if held.password == '' {
		held.password = f.hasher.make('password') or {
			panic("factory: the faker's hasher can't hash a password: ${err.msg()}")
		}
	}
	return held.password
}

// unique returns a generator, backed by the faker, that doesn't repeat a
// value a method gave, for a column with a unique index:
//
//	email: fake.unique().email()
//
// It remembers the values in memory, across the faker and the fakers
// made from it with with, not the rows of the database.
pub fn (f &Faker) unique() Unique {
	return Unique{
		f: f
	}
}

// Unique makes values that its Faker hasn't given before from the same
// method. After ten repeats in a row of a text method, it adds a number
// that counts up (such as "ayla.hirthe.2@example.net"), so it never runs
// out of values.
pub struct Unique {
	f &Faker
}

// draws is how many repeated values Unique draws before it adds a number.
const draws = 10

// numbered adds n to a value after a space, as in "Ayla Hirthe 2".
fn numbered(value string, n int) string {
	return value + ' ' + n.str()
}

// name returns a full name that unique().name hasn't given.
pub fn (u Unique) name() string {
	f := u.f
	return u.text('name', fn [f] () string {
		return f.name()
	}, numbered)
}

// first_name returns a first name that unique().first_name hasn't given.
pub fn (u Unique) first_name() string {
	f := u.f
	return u.text('first_name', fn [f] () string {
		return f.first_name()
	}, numbered)
}

// last_name returns a last name that unique().last_name hasn't given.
pub fn (u Unique) last_name() string {
	f := u.f
	return u.text('last_name', fn [f] () string {
		return f.last_name()
	}, numbered)
}

// user_name returns a username that unique().user_name hasn't given.
pub fn (u Unique) user_name() string {
	f := u.f
	return u.text('user_name', fn [f] () string {
		return f.user_name()
	}, fn (name string, n int) string {
		return '${name}${n}'
	})
}

// email returns an email address that unique().email hasn't given.
pub fn (u Unique) email() string {
	f := u.f
	return u.text('email', fn [f] () string {
		return f.email()
	}, fn (email string, n int) string {
		return '${email.all_before('@')}.${n}@${email.all_after('@')}'
	})
}

// word returns a word that unique().word hasn't given.
pub fn (u Unique) word() string {
	f := u.f
	return u.text('word', fn [f] () string {
		return f.word()
	}, fn (word string, n int) string {
		return '${word}${n}'
	})
}

// slug returns a slug that unique().slug hasn't given, such as
// "dolor-sit-amet-2".
pub fn (u Unique) slug() string {
	f := u.f
	return u.text('slug', fn [f] () string {
		return f.slug()
	}, fn (slug string, n int) string {
		return '${slug}-${n}'
	})
}

// company returns a company name that unique().company hasn't given.
pub fn (u Unique) company() string {
	f := u.f
	return u.text('company', fn [f] () string {
		return f.company()
	}, numbered)
}

// phone_number returns a phone number that unique().phone_number hasn't
// given, such as "(412) 555-0187 x2".
pub fn (u Unique) phone_number() string {
	f := u.f
	return u.text('phone_number', fn [f] () string {
		return f.phone_number()
	}, fn (phone string, n int) string {
		return '${phone} x${n}'
	})
}

// url returns an HTTPS URL that unique().url hasn't given.
pub fn (u Unique) url() string {
	f := u.f
	return u.text('url', fn [f] () string {
		return f.url()
	}, fn (url string, n int) string {
		return '${url}/${n}'
	})
}

// alphanumeric returns a random string of length ASCII letters and digits
// that unique().alphanumeric hasn't given. A number would change the
// length, so it panics after 1,000 repeats in a row. It panics when
// length is negative too.
pub fn (u Unique) alphanumeric(length int) string {
	if length < 0 {
		panic('factory: unique().alphanumeric needs a length that is not negative')
	}
	for _ in 0 .. 1000 {
		text := u.f.alphanumeric(length)
		if u.claim('alphanumeric', text) {
			return text
		}
	}
	panic('factory: unique().alphanumeric(${length}) gave out nearly every string of ${length} characters')
}

// number returns a whole number from low to high, both included, that
// unique().number hasn't given. It panics when low is greater than high,
// or once it has given every number of the range.
pub fn (u Unique) number(low int, high int) int {
	if low > high {
		panic('factory: unique().number needs low to be less than or equal to high')
	}
	for _ in 0 .. draws {
		n := u.f.number(low, high)
		if u.claim('number', n.str()) {
			return n
		}
	}
	mut n := low
	for {
		if u.claim('number', n.str()) {
			return n
		}
		if n == high {
			break
		}
		n++
	}
	panic('factory: unique().number gave out every number from ${low} to ${high}')
}

// text returns a value of next that the method hasn't given. After draws
// repeats, vary adds a number to a value until it is new.
fn (u Unique) text(method string, next fn () string, vary fn (string, int) string) string {
	for _ in 0 .. draws {
		value := next()
		if u.claim(method, value) {
			return value
		}
	}
	value := next()
	mut n := 2
	for {
		varied := vary(value, n)
		if u.claim(method, varied) {
			return varied
		}
		n++
	}
	return value
}

// claim records a value of a method, and reports whether it is new.
fn (u Unique) claim(method string, value string) bool {
	mut s := u.f.shared()
	s.mu.@lock()
	defer {
		s.mu.unlock()
	}
	if method !in s.unique {
		s.unique[method] = map[string]bool{}
	}
	if s.unique[method][value] {
		return false
	}
	s.unique[method][value] = true
	return true
}
