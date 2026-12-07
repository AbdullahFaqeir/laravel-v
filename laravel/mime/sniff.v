module mime

// sniff_len is how much of a body detect_content_type reads.
pub const sniff_len = 512

// detect_content_type reads a body's media type from its first 512 bytes,
// as Go's http.DetectContentType does with the WHATWG sniffing algorithm:
// application/octet-stream when nothing matches.
pub fn detect_content_type(body []u8) string {
	data := if body.len > sniff_len { body[..sniff_len] } else { body }
	mut first := 0
	for first < data.len && is_sniff_space(data[first]) {
		first++
	}
	for sig in sniff_signatures {
		found := sig.match_data(data, first)
		if found != '' {
			return found
		}
	}
	return 'application/octet-stream'
}

fn is_sniff_space(b u8) bool {
	return b in [`\t`, `\n`, 0x0c, `\r`, ` `]
}

fn is_tag_end(b u8) bool {
	return b == ` ` || b == `>`
}

type SniffSig = ExactSig | HtmlSig | MaskedSig | Mp4Sig | TextSig

struct ExactSig {
	sig string
	ct  string
}

struct MaskedSig {
	mask    string
	pat     string
	skip_ws bool
	ct      string
}

struct HtmlSig {
	tag string
}

struct Mp4Sig {}

struct TextSig {}

fn (s SniffSig) match_data(data []u8, first int) string {
	match s {
		ExactSig {
			if data.len >= s.sig.len && data[..s.sig.len].bytestr() == s.sig {
				return s.ct
			}
			return ''
		}
		MaskedSig {
			d := if s.skip_ws { data[first..] } else { data }
			if s.pat.len != s.mask.len || d.len < s.pat.len {
				return ''
			}
			for i in 0 .. s.pat.len {
				if d[i] & s.mask[i] != s.pat[i] {
					return ''
				}
			}
			return s.ct
		}
		HtmlSig {
			d := data[first..]
			if d.len < s.tag.len + 1 {
				return ''
			}
			for i in 0 .. s.tag.len {
				b := s.tag[i]
				mut db := d[i]
				if b >= `A` && b <= `Z` {
					db &= 0xDF
				}
				if b != db {
					return ''
				}
			}
			if !is_tag_end(d[s.tag.len]) {
				return ''
			}
			return 'text/html; charset=utf-8'
		}
		Mp4Sig {
			if data.len < 12 {
				return ''
			}
			box_size := int(u32(data[0]) << 24 | u32(data[1]) << 16 | u32(data[2]) << 8 | u32(data[3]))
			if data.len < box_size || box_size % 4 != 0 {
				return ''
			}
			if data[4..8].bytestr() != 'ftyp' {
				return ''
			}
			for st := 8; st < box_size; st += 4 {
				if st == 12 {
					// The minor version number.
					continue
				}
				if data[st..st + 3].bytestr() == 'mp4' {
					return 'video/mp4'
				}
			}
			return ''
		}
		TextSig {
			for b in data[first..] {
				if b <= 0x08 || b == 0x0B || (b >= 0x0E && b <= 0x1A) || (b >= 0x1C && b <= 0x1F) {
					return ''
				}
			}
			return 'text/plain; charset=utf-8'
		}
	}
}

// sniff_signatures are Go 1.24's, in its order.
const sniff_signatures = [
	SniffSig(HtmlSig{'<!DOCTYPE HTML'}),
	HtmlSig{'<HTML'},
	HtmlSig{'<HEAD'},
	HtmlSig{'<SCRIPT'},
	HtmlSig{'<IFRAME'},
	HtmlSig{'<H1'},
	HtmlSig{'<DIV'},
	HtmlSig{'<FONT'},
	HtmlSig{'<TABLE'},
	HtmlSig{'<A'},
	HtmlSig{'<STYLE'},
	HtmlSig{'<TITLE'},
	HtmlSig{'<B'},
	HtmlSig{'<BODY'},
	HtmlSig{'<BR'},
	HtmlSig{'<P'},
	HtmlSig{'<!--'},
	MaskedSig{
		mask:    '\xFF\xFF\xFF\xFF\xFF'
		pat:     '<?xml'
		skip_ws: true
		ct:      'text/xml; charset=utf-8'
	},
	ExactSig{'%PDF-', 'application/pdf'},
	ExactSig{'%!PS-Adobe-', 'application/postscript'},
	MaskedSig{
		mask: '\xFF\xFF\x00\x00'
		pat:  '\xFE\xFF\x00\x00'
		ct:   'text/plain; charset=utf-16be'
	},
	MaskedSig{
		mask: '\xFF\xFF\x00\x00'
		pat:  '\xFF\xFE\x00\x00'
		ct:   'text/plain; charset=utf-16le'
	},
	MaskedSig{
		mask: '\xFF\xFF\xFF\x00'
		pat:  '\xEF\xBB\xBF\x00'
		ct:   'text/plain; charset=utf-8'
	},
	ExactSig{'\x00\x00\x01\x00', 'image/x-icon'},
	ExactSig{'\x00\x00\x02\x00', 'image/x-icon'},
	ExactSig{'BM', 'image/bmp'},
	ExactSig{'GIF87a', 'image/gif'},
	ExactSig{'GIF89a', 'image/gif'},
	MaskedSig{
		mask: '\xFF\xFF\xFF\xFF\x00\x00\x00\x00\xFF\xFF\xFF\xFF\xFF\xFF'
		pat:  'RIFF\x00\x00\x00\x00WEBPVP'
		ct:   'image/webp'
	},
	ExactSig{'\x89PNG\x0D\x0A\x1A\x0A', 'image/png'},
	ExactSig{'\xFF\xD8\xFF', 'image/jpeg'},
	MaskedSig{
		mask: '\xFF\xFF\xFF\xFF\x00\x00\x00\x00\xFF\xFF\xFF\xFF'
		pat:  'FORM\x00\x00\x00\x00AIFF'
		ct:   'audio/aiff'
	},
	MaskedSig{
		mask: '\xFF\xFF\xFF'
		pat:  'ID3'
		ct:   'audio/mpeg'
	},
	MaskedSig{
		mask: '\xFF\xFF\xFF\xFF\xFF'
		pat:  'OggS\x00'
		ct:   'application/ogg'
	},
	MaskedSig{
		mask: '\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF'
		pat:  'MThd\x00\x00\x00\x06'
		ct:   'audio/midi'
	},
	MaskedSig{
		mask: '\xFF\xFF\xFF\xFF\x00\x00\x00\x00\xFF\xFF\xFF\xFF'
		pat:  'RIFF\x00\x00\x00\x00AVI '
		ct:   'video/avi'
	},
	MaskedSig{
		mask: '\xFF\xFF\xFF\xFF\x00\x00\x00\x00\xFF\xFF\xFF\xFF'
		pat:  'RIFF\x00\x00\x00\x00WAVE'
		ct:   'audio/wave'
	},
	Mp4Sig{},
	ExactSig{'\x1A\x45\xDF\xA3', 'video/webm'},
	MaskedSig{
		pat:  '\x00'.repeat(34) + 'LP'
		mask: '\x00'.repeat(34) + '\xFF\xFF'
		ct:   'application/vnd.ms-fontobject'
	},
	ExactSig{'\x00\x01\x00\x00', 'font/ttf'},
	ExactSig{'OTTO', 'font/otf'},
	ExactSig{'ttcf', 'font/collection'},
	ExactSig{'wOFF', 'font/woff'},
	ExactSig{'wOF2', 'font/woff2'},
	ExactSig{'\x1F\x8B\x08', 'application/x-gzip'},
	ExactSig{'PK\x03\x04', 'application/zip'},
	ExactSig{'Rar!\x1A\x07\x00', 'application/x-rar-compressed'},
	ExactSig{'Rar!\x1A\x07\x01\x00', 'application/x-rar-compressed'},
	ExactSig{'\x00\x61\x73\x6D', 'application/wasm'},
	TextSig{},
]
