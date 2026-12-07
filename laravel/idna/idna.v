// Module idna converts internationalized domain names to their ASCII
// form, as golang.org/x/net/idna does (UTS #46 with the tables of Unicode
// 17), which the Go port of Laravel uses to check email addresses and
// URLs.
//
//	idna.lookup.to_ascii('bücher.example.com')! // xn--bcher-kva.example.com
module idna

// Profile holds the options of a conversion.
pub struct Profile {
pub:
	transitional      bool
	use_std3_rules    bool
	check_hyphens     bool
	check_joiners     bool
	verify_dns_length bool
	// map_for_lookup maps and normalizes the name, as UTS #46 does for a
	// lookup; without it the name is only normalized.
	map_for_lookup bool
	// validate_labels checks hyphens, joiners, normalization and the
	// runes of each label.
	validate_labels bool
	bidi_rule       bool
}

// lookup is the profile the Go port checks email domains and URL hosts
// with: idna.New(MapForLookup(), StrictDomainName(true),
// ValidateLabels(true), VerifyDNSLength(true), BidiRule()).
pub const lookup = Profile{
	use_std3_rules:    true
	check_hyphens:     true
	check_joiners:     true
	verify_dns_length: true
	map_for_lookup:    true
	validate_labels:   true
	bidi_rule:         true
}

// x_lookup is golang.org/x/net/idna's own Lookup profile, which Go's
// proxy settings read hosts with: lookup's rules without the DNS length
// checks, so an empty label, as in .example.com, is allowed.
pub const x_lookup = Profile{
	use_std3_rules:  true
	check_hyphens:   true
	check_joiners:   true
	map_for_lookup:  true
	validate_labels: true
	bidi_rule:       true
}

// LabelError reports a label that breaks a rule of UTS #46, by the rule's
// code.
pub struct LabelError {
	Error
pub:
	label string
	code  string
}

// msg describes the error.
pub fn (e LabelError) msg() string {
	return 'idna: invalid label "${e.label}"'
}

// RuneError reports a rune a domain name may not hold.
pub struct RuneError {
	Error
pub:
	r    rune
	code string
}

// msg describes the error.
pub fn (e RuneError) msg() string {
	return 'idna: disallowed rune ${u32(e.r):X}'
}

const ace_prefix = 'xn--'

// Categories of runes, as UTS #46 has them.
const cat_unknown = 0
const cat_mapped = 1
const cat_disallowed_std3_mapped = 2
const cat_deviation = 3
const cat_valid = 0x08
const cat_valid_nv8 = 0x18
const cat_valid_xv8 = 0x28
const cat_disallowed = 0x40
const cat_disallowed_std3_valid = 0x80
const cat_ignored = 0xC0

// Join types.
const joining_l = 1
const joining_d = 2
const joining_t = 3
const joining_r = 4
const join_zwj = 5
const join_zwnj = 6
const join_virama = 7

struct Info {
	category      int
	join_type     int
	modifier      bool
	virama        bool
	is_bidi       bool
	may_need_norm bool
	mapped        bool
	valid_utf8    bool
}

// info looks up the rune at s[i..] and returns its properties and size; a
// size of 0 for invalid UTF-8.
fn info_at(s string, i int) (Info, int) {
	r, size := decode_rune(s, i)
	if r == 0xFFFD && size == 1 {
		return Info{}, 0
	}
	p := lookup_range(idna_props[..], r)
	mapped := p & (1 << 16) != 0
	return Info{
		category:      int(p & 0xFF)
		join_type:     if mapped { 0 } else { int((p >> 8) & 0x7) }
		modifier:      p & (1 << 12) != 0
		virama:        p & (1 << 13) != 0
		is_bidi:       p & (1 << 14) != 0
		may_need_norm: p & (1 << 15) != 0
		mapped:        mapped
		valid_utf8:    true
	}, size
}

fn (p &Profile) simplify(cat int) int {
	return match cat {
		cat_disallowed_std3_mapped {
			if p.use_std3_rules { cat_disallowed } else { cat_mapped }
		}
		cat_disallowed_std3_valid {
			if p.use_std3_rules { cat_disallowed } else { cat_valid }
		}
		cat_deviation {
			if !p.transitional { cat_valid } else { cat }
		}
		cat_valid_nv8, cat_valid_xv8 {
			cat_valid
		}
		else {
			cat
		}
	}
}

// to_ascii converts a domain name to its ASCII form: bücher.example.com
// becomes xn--bcher-kva.example.com.
pub fn (p &Profile) to_ascii(s string) !string {
	return p.process(s, true)
}

// to_unicode converts a domain name to its Unicode form.
pub fn (p &Profile) to_unicode(s string) !string {
	q := Profile{
		...*p
		transitional: false
	}
	return q.process(s, false)
}

struct LabelIter {
	orig string
mut:
	slice     []string
	has_slice bool
	cur_start int
	cur_end   int
	i         int
}

fn (mut l LabelIter) reset() {
	l.cur_start = 0
	l.cur_end = 0
	l.i = 0
}

fn (l &LabelIter) done() bool {
	return l.cur_start >= l.orig.len
}

fn (l &LabelIter) result() string {
	if l.has_slice {
		return l.slice.join('.')
	}
	return l.orig
}

fn (mut l LabelIter) label() string {
	if l.has_slice {
		return l.slice[l.i]
	}
	rest := l.orig[l.cur_start..]
	p := rest.index_u8(`.`)
	l.cur_end = l.cur_start + p
	if p == -1 {
		l.cur_end = l.orig.len
	}
	return l.orig[l.cur_start..l.cur_end]
}

// next moves to the next label, skipping the last one when it is empty.
fn (mut l LabelIter) next() {
	l.i++
	if l.has_slice {
		if l.i >= l.slice.len || (l.i == l.slice.len - 1 && l.slice[l.i] == '') {
			l.cur_start = l.orig.len
		}
	} else {
		l.cur_start = l.cur_end + 1
		if l.cur_start == l.orig.len - 1 && l.orig[l.cur_start] == `.` {
			l.cur_start = l.orig.len
		}
	}
}

fn (mut l LabelIter) set(s string) {
	if !l.has_slice {
		l.slice = l.orig.split('.')
		l.has_slice = true
	}
	l.slice[l.i] = s
}

fn (p &Profile) process(input string, to_ascii bool) !string {
	mut s := input
	mut first_err := IError(none)
	mut has_err := false
	mut is_bidi := false
	if p.map_for_lookup {
		mapped, bidi, invalid := validate_and_map(p, s)
		s, is_bidi = mapped, bidi
		if invalid {
			first_err, has_err = RuneError{
				r:    0xFFFD
				code: 'P1'
			}, true
		}
	} else if p.validate_labels {
		s = nfc(s)
		is_bidi = direction_is_rtl(s)
	}
	label_code := if to_ascii { 'A4' } else { 'X4_2' }
	if !has_err && p.verify_dns_length && s == '' {
		first_err, has_err = LabelError{
			label: s
			code:  label_code
		}, true
	}
	mut labels := LabelIter{
		orig: s
	}
	for !labels.done() {
		label := labels.label()
		if label == '' {
			if !has_err && p.verify_dns_length {
				first_err, has_err = LabelError{
					label: s
					code:  label_code
				}, true
			}
			labels.next()
			continue
		}
		if label.starts_with(ace_prefix) {
			enc := label[ace_prefix.len..]
			u := decode(enc) or {
				if !has_err {
					first_err, has_err = err, true
				}
				labels.next()
				continue
			}
			if !has_err && u.len > 0 && is_ascii(u) {
				first_err, has_err = puny_error(enc), true
			}
			is_bidi = is_bidi || direction_is_rtl(u)
			labels.set(u)
			if !has_err && p.validate_labels {
				validate_from_punycode(p, u) or { first_err, has_err = err, true }
			}
			if !has_err {
				p.validate_label(u, label_code) or { first_err, has_err = err, true }
			}
		} else if !has_err {
			p.validate_label(label, label_code) or { first_err, has_err = err, true }
		}
		labels.next()
	}
	if is_bidi && p.bidi_rule && !has_err {
		labels.reset()
		for !labels.done() {
			if !valid_bidi(labels.label()) {
				first_err, has_err = LabelError{
					label: s
					code:  'B'
				}, true
				break
			}
			labels.next()
		}
	}
	if to_ascii {
		labels.reset()
		for !labels.done() {
			mut label := labels.label()
			if !is_ascii(label) {
				a := encode(ace_prefix, label) or {
					if !has_err {
						first_err, has_err = err, true
					}
					''
				}
				label = a
				labels.set(a)
			}
			n := label.len
			if p.verify_dns_length && !has_err && (n == 0 || n > 63) {
				first_err, has_err = LabelError{
					label: label
					code:  label_code
				}, true
			}
			labels.next()
		}
	}
	s = labels.result()
	if to_ascii && p.verify_dns_length && !has_err {
		if s.ends_with('.') {
			first_err, has_err = LabelError{
				label: s
				code:  label_code
			}, true
		}
		mut n := s.len
		if n > 0 && s[n - 1] == `.` {
			n--
		}
		if s.len < 1 || n > 253 {
			first_err, has_err = LabelError{
				label: s
				code:  label_code
			}, true
		}
	}
	if has_err {
		return first_err
	}
	return s
}

// validate_and_map maps and normalizes s; the third result reports invalid
// UTF-8.
fn validate_and_map(p &Profile, s string) (string, bool, bool) {
	mut b := []u8{}
	mut k := 0
	mut has_err := false
	mut bidi := false
	mut may_need_norm := false
	mut i := 0
	for i < s.len {
		inf, sz := info_at(s, i)
		if sz == 0 {
			b << s[k..i].bytes()
			b << '\ufffd'.bytes()
			k = s.len
			has_err = true
			break
		}
		may_need_norm = may_need_norm || inf.may_need_norm
		bidi = bidi || inf.is_bidi
		start := i
		i += sz
		match p.simplify(inf.category) {
			cat_valid {
				continue
			}
			cat_disallowed {
				// Unicode 16 leaves the error to the label check.
				continue
			}
			cat_deviation, cat_mapped {
				b << s[k..start].bytes()
				if p.transitional && s[start..i] == 'ẞ' {
					b << 'ss'.bytes()
				} else {
					r, _ := decode_rune(s, start)
					b << (norm_data.mappings[u32(r)] or { '' }).bytes()
				}
			}
			cat_ignored {
				b << s[k..start].bytes()
			}
			cat_unknown {
				b << s[k..start].bytes()
				b << '\ufffd'.bytes()
			}
			else {}
		}
		k = i
	}
	mut out := s
	if k == 0 {
		if may_need_norm {
			out = nfc(s)
		}
	} else {
		b << s[k..].bytes()
		out = nfc(b.bytestr())
	}
	return out, bidi, has_err
}

fn validate_from_punycode(p &Profile, s string) ! {
	if !is_nfc(s) {
		return LabelError{
			label: s
			code:  'V1'
		}
	}
	mut i := 0
	for i < s.len {
		inf, sz := info_at(s, i)
		if sz == 0 {
			return RuneError{
				r:    0xFFFD
				code: 'P1'
			}
		}
		c := p.simplify(inf.category)
		if c != cat_valid && c != cat_deviation {
			return LabelError{
				label: s
				code:  'V7'
			}
		}
		i += sz
	}
}

// join_states is the joiner state machine of golang.org/x/net/idna, by
// state (start, virama, before, before virama, after, fail) and join type
// (none, L, D, T, R, ZWJ, ZWNJ, virama).
const join_table = [
	[0, 2, 2, 0, 0, 5, 5, 1],
	[0, 2, 2, 0, 0, 0, 0, 0],
	[0, 2, 2, 2, 0, 5, 4, 3],
	[0, 2, 2, 2, 0, 0, 0, 0],
	[0, 5, 2, 4, 0, 5, 5, 4],
	[5, 5, 5, 5, 5, 5, 5, 5],
]

const state_start = 0
const state_after = 4
const state_fail = 5

fn allowed_std3(r rune) bool {
	return r >= 0x80 || (r >= `a` && r <= `z`) || (r >= `0` && r <= `9`) || r == `-` || r == `.`
}

fn (p &Profile) validate_label(s string, label_code string) ! {
	if s == '' {
		if p.verify_dns_length {
			return LabelError{
				label: s
				code:  label_code
			}
		}
		return
	}
	if p.check_hyphens {
		if s.len > 4 && s[2] == `-` && s[3] == `-` {
			return LabelError{
				label: s
				code:  'V2'
			}
		}
		if s[0] == `-` || s[s.len - 1] == `-` {
			return LabelError{
				label: s
				code:  'V3'
			}
		}
	}
	if p.validate_labels {
		mut i := 0
		for i < s.len {
			inf, sz := info_at(s, i)
			if sz == 0 {
				return RuneError{
					r:    0xFFFD
					code: 'P1'
				}
			}
			c := p.simplify(inf.category)
			if c != cat_valid && (!p.transitional || c != cat_deviation) {
				return LabelError{
					label: s
					code:  'V7'
				}
			}
			if sz == 1 && p.use_std3_rules && !allowed_std3(rune(s[i])) {
				return RuneError{
					r:    rune(s[i])
					code: 'U1'
				}
			}
			i += sz
		}
	}
	if !p.check_joiners {
		return
	}
	mut x, mut sz := info_at(s, 0)
	if x.modifier {
		return LabelError{
			label: s
			code:  'V6'
		}
	}
	if !s.contains('‍') && !s.contains('‌') {
		return
	}
	mut st := state_start
	mut i := 0
	for {
		mut jt := x.join_type
		if s[i..i + sz] == '‍' {
			jt = join_zwj
		} else if s[i..i + sz] == '‌' {
			jt = join_zwnj
		}
		st = next_state(st, jt)
		if x.virama {
			st = next_state(st, join_virama)
		}
		i += sz
		if i == s.len {
			break
		}
		x, sz = info_at(s, i)
	}
	if st == state_fail || st == state_after {
		return LabelError{
			label: s
			code:  'C'
		}
	}
}

// next_state follows the join state machine of golang.org/x/net/idna.
fn next_state(st int, jt int) int {
	return join_table[st][jt]
}

fn is_ascii(s string) bool {
	for c in s {
		if c >= 0x80 {
			return false
		}
	}
	return true
}
