module mimetype

// The MP3 frame finder of mimetype's internal/mp3 package.

const min_truncated_sync_matches = 2
const mp3_header_size = 4

// extract_frame finds the first MP3 frame of b, and returns where it
// starts and its size, or 0, 0.
fn extract_frame(b []u8) (int, int) {
	limit := if b.len < 2048 + mp3_header_size { b.len } else { 2048 + mp3_header_size }
	mut i := 0
	for i < limit - mp3_header_size {
		j := index_byte(b[i..limit - mp3_header_size], 0xff)
		if j < 0 {
			break
		}
		i += j
		header := Mp3Header{b[i], b[i + 1], b[i + 2], b[i + 3]}
		if header.valid() {
			frame_bytes := header.frame_bytes()
			frame_and_pad := frame_bytes + header.padding()
			valid_here := frame_bytes > 0 && i + frame_and_pad <= b.len && match_frame(b[i..])
			exact := i == 0 && frame_and_pad == b.len
			if valid_here || exact {
				return i, frame_and_pad
			}
		}
		i++
	}
	return 0, 0
}

fn match_frame(buf []u8) bool {
	max_frame_sync_matches := 10
	header := Mp3Header{buf[0], buf[1], buf[2], buf[3]}
	mut i := header.frame_bytes() + header.padding()
	for nmatch in 0 .. max_frame_sync_matches {
		if i + mp3_header_size > buf.len {
			return nmatch >= min_truncated_sync_matches
		}
		cmp := Mp3Header{buf[i], buf[i + 1], buf[i + 2], buf[i + 3]}
		if !header.compatible_with(cmp) {
			return false
		}
		i += cmp.frame_bytes() + cmp.padding()
	}
	return true
}

struct Mp3Header {
	h0 u8
	h1 u8
	h2 u8
	h3 u8
}

fn (h Mp3Header) is_free_format() bool {
	return h.h2 & 0xf0 == 0
}

fn (h Mp3Header) is_mpeg1() bool {
	return h.h1 & 0x8 != 0
}

fn (h Mp3Header) is_mpeg25() bool {
	return h.h1 & 0x10 == 0
}

fn (h Mp3Header) raw_layer() u8 {
	return (h.h1 >> 1) & 3
}

fn (h Mp3Header) raw_bitrate() u8 {
	return h.h2 >> 4
}

fn (h Mp3Header) raw_sample_rate() u8 {
	return (h.h2 >> 2) & 3
}

fn (h Mp3Header) raw_emphasis() u8 {
	return h.h3 & 0b11
}

fn (h Mp3Header) is_frame576() bool {
	return h.h1 & 14 == 2
}

fn (h Mp3Header) padding() int {
	return if h.h2 & 0x2 != 0 { 1 } else { 0 }
}

fn (h Mp3Header) valid() bool {
	return h.h0 == 0xff && ((h.h1 & 0xf0) == 0xf0 || (h.h1 & 0xfe) == 0xe2)
		&& h.raw_layer() == 1 && h.raw_bitrate() != 15 && h.raw_sample_rate() != 3
		&& h.raw_emphasis() != 2 && !h.is_free_format()
}

fn (h Mp3Header) compatible_with(o Mp3Header) bool {
	return o.valid() && (h.h1 ^ o.h1) & 0xfe == 0 && (h.h2 ^ o.h2) & 0x0c == 0
}

const halfrate = [
	[u8(0), 4, 8, 12, 16, 20, 24, 28, 32, 40, 48, 56, 64, 72, 80],
	[u8(0), 16, 20, 24, 28, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160],
]

fn (h Mp3Header) bitrate_kbps() int {
	mpeg1 := if h.is_mpeg1() { 1 } else { 0 }
	return 2 * int(halfrate[mpeg1][h.raw_bitrate()])
}

fn (h Mp3Header) sample_rate_hz() int {
	mut base := [44100, 48000, 32000][h.raw_sample_rate()]
	if !h.is_mpeg1() {
		base >>= 1
	}
	if h.is_mpeg25() {
		base >>= 1
	}
	return base
}

fn (h Mp3Header) frame_samples() int {
	return if h.is_frame576() { 576 } else { 1152 }
}

fn (h Mp3Header) frame_bytes() int {
	br := h.bitrate_kbps()
	sr := h.sample_rate_hz()
	if br == 0 || sr == 0 {
		return 0
	}
	return h.frame_samples() * br * 125 / sr
}
