module idna

import json2
import os

// The vectors come from golang.org/x/net/idna v0.62.0 and
// golang.org/x/text v0.44.0 with Unicode 17 rules, as Go 1.27 runs them:
// the lookup profile of the Go port's email and URL rules, and NFC.

struct IdnaCase {
	in  string
	out string
	ok  bool
}

struct NfcCase {
	in  string
	out string
}

struct Vectors {
	idna []IdnaCase
	nfc  []NfcCase
}

fn vectors() Vectors {
	text := os.read_file(os.join_path(@DIR, 'testdata', 'vectors.json')) or { panic(err) }
	return json2.decode[Vectors](text) or { panic(err) }
}

fn test_to_ascii_matches_go() {
	v := vectors()
	assert v.idna.len > 3000
	mut failures := []string{}
	for c in v.idna {
		got := lookup.to_ascii(c.in) or {
			if c.ok {
				failures << '${c.in}: error ${err}, want ${c.out}'
			}
			continue
		}
		if !c.ok {
			failures << '${c.in}: ${got}, want an error'
		} else if got != c.out {
			failures << '${c.in}: ${got}, want ${c.out}'
		}
	}
	assert failures.len == 0, failures[..if failures.len > 20 { 20 } else { failures.len }].join('\n')
}

fn test_nfc_matches_go() {
	v := vectors()
	assert v.nfc.len > 20000
	mut failures := []string{}
	for c in v.nfc {
		got := nfc(c.in)
		if got != c.out {
			failures << '${c.in.runes().map(u32(it).hex())}: ${got.runes().map(u32(it).hex())}, want ${c.out.runes().map(u32(it).hex())}'
		}
	}
	assert failures.len == 0, failures[..if failures.len > 20 { 20 } else { failures.len }].join('\n')
}

fn test_punycode_round_trips() {
	assert encode('xn--', 'bücher')! == 'xn--bcher-kva'
	assert decode('bcher-kva')! == 'bücher'
	assert decode('mgbachtv')! == 'اختبار'
	if _ := decode('-') {
		assert false
	}
}
