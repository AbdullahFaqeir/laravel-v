// Module flate decompresses DEFLATE data (RFC 1951) as it is read, a port
// of Go's compress/flate decompressor (inflate.go and dict_decoder.go):
// the same Huffman tables, window and errors.
module flate

import io

const max_code_len = 16

const max_num_lit = 286

const max_num_dist = 30

const num_codes = 19

const end_block_marker = 256

const max_match_offset = 1 << 15

const huffman_chunk_bits = 9

const huffman_num_chunks = 1 << huffman_chunk_bits

const huffman_count_mask = 15

const huffman_value_shift = 4

const code_order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

// CorruptInputError is DEFLATE data that isn't valid, found before an
// offset of the compressed input.
pub struct CorruptInputError {
	Error
pub:
	offset i64
}

pub fn (e CorruptInputError) msg() string {
	return 'flate: corrupt input before offset ${e.offset}'
}

// InternalError is a mistake of the decompressor's own.
pub struct InternalError {
	Error
pub:
	message string
}

pub fn (e InternalError) msg() string {
	return 'flate: internal error: ${e.message}'
}

// UnexpectedEof is input that ended in the middle of the data, Go's
// io.ErrUnexpectedEOF.
pub struct UnexpectedEof {
	Error
}

pub fn (e UnexpectedEof) msg() string {
	return 'unexpected EOF'
}

// is_eof reports whether err is the end of input.
pub fn is_eof(err IError) bool {
	return err is io.Eof || err.msg() == 'EOF' || err.msg() == 'end of file'
}

fn no_eof(err IError) IError {
	return if is_eof(err) { IError(UnexpectedEof{}) } else { err }
}

fn reverse16(v u16) u16 {
	mut x := v
	x = ((x >> 1) & 0x5555) | ((x & 0x5555) << 1)
	x = ((x >> 2) & 0x3333) | ((x & 0x3333) << 2)
	x = ((x >> 4) & 0x0f0f) | ((x & 0x0f0f) << 4)
	return (x >> 8) | (x << 8)
}

fn reverse8(v u8) u8 {
	mut x := v
	x = ((x >> 1) & 0x55) | ((x & 0x55) << 1)
	x = ((x >> 2) & 0x33) | ((x & 0x33) << 2)
	return (x >> 4) | (x << 4)
}

// HuffmanDecoder decodes one Huffman code: a table of 9-bit chunks, and
// links for the longer codes.
struct HuffmanDecoder {
mut:
	min       int
	chunks    []u32 = []u32{len: huffman_num_chunks}
	links     [][]u32
	link_mask u32
}

fn (mut h HuffmanDecoder) init(lengths []int) bool {
	if h.min != 0 {
		h.min = 0
		h.chunks = []u32{len: huffman_num_chunks}
		h.links = [][]u32{}
		h.link_mask = 0
	}
	mut count := []int{len: max_code_len}
	mut min := 0
	mut max := 0
	for n in lengths {
		if n == 0 {
			continue
		}
		if min == 0 || n < min {
			min = n
		}
		if n > max {
			max = n
		}
		count[n]++
	}
	if max == 0 {
		return true
	}
	mut code := 0
	mut nextcode := []int{len: max_code_len}
	for i := min; i <= max; i++ {
		code <<= 1
		nextcode[i] = code
		code += count[i]
	}
	// A complete code, or the one-code tree DEFLATE allows.
	if code != 1 << u32(max) && !(code == 1 && max == 1) {
		return false
	}
	h.min = min
	if max > huffman_chunk_bits {
		num_links := 1 << (u32(max) - huffman_chunk_bits)
		h.link_mask = u32(num_links - 1)
		link := nextcode[huffman_chunk_bits + 1] >> 1
		h.links = [][]u32{len: huffman_num_chunks - link}
		for j := link; j < huffman_num_chunks; j++ {
			mut reverse := int(reverse16(u16(j)))
			reverse >>= u32(16 - huffman_chunk_bits)
			off := j - link
			h.chunks[reverse] = u32(off << huffman_value_shift | (huffman_chunk_bits + 1))
			h.links[off] = []u32{len: num_links}
		}
	}
	for i, n in lengths {
		if n == 0 {
			continue
		}
		c := nextcode[n]
		nextcode[n]++
		chunk := u32(i << huffman_value_shift | n)
		mut reverse := int(reverse16(u16(c)))
		reverse >>= u32(16 - n)
		if n <= huffman_chunk_bits {
			for off := reverse; off < h.chunks.len; off += 1 << u32(n) {
				h.chunks[off] = chunk
			}
		} else {
			j := reverse & (huffman_num_chunks - 1)
			value := h.chunks[j] >> huffman_value_shift
			reverse >>= huffman_chunk_bits
			for off := reverse; off < h.links[value].len; off += 1 << u32(n - huffman_chunk_bits) {
				h.links[value][off] = chunk
			}
		}
	}
	return true
}

fn fixed_decoder() HuffmanDecoder {
	mut bits := []int{len: 288}
	for i in 0 .. 144 {
		bits[i] = 8
	}
	for i in 144 .. 256 {
		bits[i] = 9
	}
	for i in 256 .. 280 {
		bits[i] = 7
	}
	for i in 280 .. 288 {
		bits[i] = 8
	}
	mut h := HuffmanDecoder{}
	h.init(bits)
	return h
}

// BufReader reads bytes one at a time from an io.Reader through a buffer,
// as Go's bufio.Reader does for the decompressor.
@[heap]
pub struct BufReader {
mut:
	src  io.Reader
	buf  []u8 = []u8{len: 4096}
	pos  int
	end  int
	err  ?IError
}

// new_buf_reader returns a buffered reader of src.
pub fn new_buf_reader(src io.Reader) &BufReader {
	return &BufReader{
		src: src
	}
}

fn (mut b BufReader) fill() ! {
	if failed := b.err {
		return failed
	}
	for {
		n := b.src.read(mut b.buf) or {
			b.err = err
			return err
		}
		if n > 0 {
			b.pos = 0
			b.end = n
			return
		}
	}
}

// read_byte returns the next byte, or the reader's error, io.Eof at the
// end.
pub fn (mut b BufReader) read_byte() !u8 {
	if b.pos == b.end {
		b.fill()!
	}
	c := b.buf[b.pos]
	b.pos++
	return c
}

// read reads what the buffer holds, or from the source when it's empty.
pub fn (mut b BufReader) read(mut buf []u8) !int {
	if buf.len == 0 {
		return 0
	}
	if b.pos == b.end {
		b.fill()!
	}
	n := copy(mut buf, b.buf[b.pos..b.end])
	b.pos += n
	return n
}

// read_full fills buf, or fails: io.Eof when nothing was read, and
// UnexpectedEof when the input ended part way.
pub fn (mut b BufReader) read_full(mut buf []u8) !int {
	mut got := 0
	for got < buf.len {
		mut rest := unsafe { buf[got..] }
		n := b.read(mut rest) or {
			if is_eof(err) && got > 0 {
				return UnexpectedEof{}
			}
			return err
		}
		got += n
	}
	return got
}

enum Step {
	next_block
	huffman_block
	copy_data
}

// Decompressor reads DEFLATE data from a BufReader and decompresses it as
// it is read.
@[heap]
pub struct Decompressor {
mut:
	r          &BufReader
	roffset    i64
	b          u32
	nb         u32
	h1         HuffmanDecoder
	h2         HuffmanDecoder
	fixed      HuffmanDecoder
	bits       []int = []int{len: max_num_lit + max_num_dist}
	codebits   []int = []int{len: num_codes}
	dict       DictDecoder
	step       Step
	step_dict  bool
	final      bool
	err        ?IError
	to_read    []u8
	use_fixed  bool
	copy_len   int
	copy_dist  int
}

// new_reader returns a decompressor of the DEFLATE data src holds.
pub fn new_reader(src io.Reader) &Decompressor {
	return new_reader_buffered(new_buf_reader(src))
}

// new_reader_buffered returns a decompressor reading r, which another
// reader, such as gzip's, reads too.
pub fn new_reader_buffered(r &BufReader) &Decompressor {
	mut f := &Decompressor{
		r:     r
		fixed: fixed_decoder()
	}
	f.dict.init(max_match_offset)
	return f
}

// read decompresses into buf. It returns io.Eof once the data ends.
pub fn (mut f Decompressor) read(mut buf []u8) !int {
	for {
		if f.to_read.len > 0 {
			n := copy(mut buf, f.to_read)
			f.to_read = f.to_read[n..]
			return n
		}
		if failed := f.err {
			return failed
		}
		match f.step {
			.next_block { f.next_block() }
			.huffman_block { f.huffman_block() }
			.copy_data { f.copy_data() }
		}
		if f.err != none && f.to_read.len == 0 {
			// What's left goes out before the error.
			f.to_read = f.dict.read_flush()
		}
	}
	return 0
}

fn (mut f Decompressor) next_block() {
	for f.nb < 1 + 2 {
		f.more_bits() or {
			f.err = err
			return
		}
	}
	f.final = f.b & 1 == 1
	f.b >>= 1
	typ := f.b & 3
	f.b >>= 2
	f.nb -= 1 + 2
	match typ {
		0 {
			f.data_block()
		}
		1 {
			f.use_fixed = true
			f.step_dict = false
			f.huffman_block()
		}
		2 {
			f.read_huffman() or {
				f.err = err
				return
			}
			f.use_fixed = false
			f.step_dict = false
			f.huffman_block()
		}
		else {
			f.err = CorruptInputError{
				offset: f.roffset
			}
		}
	}
}

fn (mut f Decompressor) read_huffman() ! {
	for f.nb < 5 + 5 + 4 {
		f.more_bits()!
	}
	nlit := int(f.b & 0x1F) + 257
	if nlit > max_num_lit {
		return CorruptInputError{
			offset: f.roffset
		}
	}
	f.b >>= 5
	ndist := int(f.b & 0x1F) + 1
	if ndist > max_num_dist {
		return CorruptInputError{
			offset: f.roffset
		}
	}
	f.b >>= 5
	nclen := int(f.b & 0xF) + 4
	f.b >>= 4
	f.nb -= 5 + 5 + 4
	for i in 0 .. nclen {
		for f.nb < 3 {
			f.more_bits()!
		}
		f.codebits[code_order[i]] = int(f.b & 0x7)
		f.b >>= 3
		f.nb -= 3
	}
	for i in nclen .. code_order.len {
		f.codebits[code_order[i]] = 0
	}
	if !f.h1.init(f.codebits) {
		return CorruptInputError{
			offset: f.roffset
		}
	}
	n := nlit + ndist
	mut i := 0
	for i < n {
		x := f.huff_sym(false, true)!
		if x < 16 {
			f.bits[i] = x
			i++
			continue
		}
		mut rep := 0
		mut nb := u32(0)
		mut b := 0
		match x {
			16 {
				rep = 3
				nb = 2
				if i == 0 {
					return CorruptInputError{
						offset: f.roffset
					}
				}
				b = f.bits[i - 1]
			}
			17 {
				rep = 3
				nb = 3
			}
			18 {
				rep = 11
				nb = 7
			}
			else {
				return InternalError{
					message: 'unexpected length code'
				}
			}
		}
		for f.nb < nb {
			f.more_bits()!
		}
		rep += int(f.b & u32((1 << nb) - 1))
		f.b >>= nb
		f.nb -= nb
		if i + rep > n {
			return CorruptInputError{
				offset: f.roffset
			}
		}
		for _ in 0 .. rep {
			f.bits[i] = b
			i++
		}
	}
	if !f.h1.init(f.bits[0..nlit]) || !f.h2.init(f.bits[nlit..nlit + ndist]) {
		return CorruptInputError{
			offset: f.roffset
		}
	}
	// The end-of-block code is in every block, so it bounds the shortest
	// code to read.
	if f.h1.min < f.bits[end_block_marker] {
		f.h1.min = f.bits[end_block_marker]
	}
}

// huffman_block decodes a compressed block's literals and copies until the
// window fills or the block ends.
fn (mut f Decompressor) huffman_block() {
	for {
		if !f.step_dict {
			v := f.huff_sym(f.use_fixed, true) or {
				f.err = err
				return
			}
			mut n := u32(0)
			mut length := 0
			if v < 256 {
				f.dict.write_byte(u8(v))
				if f.dict.avail_write() == 0 {
					f.to_read = f.dict.read_flush()
					f.step = .huffman_block
					f.step_dict = false
					return
				}
				continue
			} else if v == 256 {
				f.finish_block()
				return
			} else if v < 265 {
				length = v - (257 - 3)
			} else if v < 269 {
				length = v * 2 - (265 * 2 - 11)
				n = 1
			} else if v < 273 {
				length = v * 4 - (269 * 4 - 19)
				n = 2
			} else if v < 277 {
				length = v * 8 - (273 * 8 - 35)
				n = 3
			} else if v < 281 {
				length = v * 16 - (277 * 16 - 67)
				n = 4
			} else if v < 285 {
				length = v * 32 - (281 * 32 - 131)
				n = 5
			} else if v < max_num_lit {
				length = 258
			} else {
				f.err = CorruptInputError{
					offset: f.roffset
				}
				return
			}
			if n > 0 {
				for f.nb < n {
					f.more_bits() or {
						f.err = err
						return
					}
				}
				length += int(f.b & u32((1 << n) - 1))
				f.b >>= n
				f.nb -= n
			}
			mut dist := 0
			if f.use_fixed {
				for f.nb < 5 {
					f.more_bits() or {
						f.err = err
						return
					}
				}
				dist = int(reverse8(u8((f.b & 0x1F) << 3)))
				f.b >>= 5
				f.nb -= 5
			} else {
				dist = f.huff_sym(false, false) or {
					f.err = err
					return
				}
			}
			if dist < 4 {
				dist++
			} else if dist < max_num_dist {
				nb := u32(dist - 2) >> 1
				mut extra := (dist & 1) << nb
				for f.nb < nb {
					f.more_bits() or {
						f.err = err
						return
					}
				}
				extra |= int(f.b & u32((1 << nb) - 1))
				f.b >>= nb
				f.nb -= nb
				dist = (1 << (nb + 1)) + 1 + extra
			} else {
				f.err = CorruptInputError{
					offset: f.roffset
				}
				return
			}
			if dist > f.dict.hist_size() {
				f.err = CorruptInputError{
					offset: f.roffset
				}
				return
			}
			f.copy_len = length
			f.copy_dist = dist
		}
		// The copy of earlier output.
		mut cnt := f.dict.try_write_copy(f.copy_dist, f.copy_len)
		if cnt == 0 {
			cnt = f.dict.write_copy(f.copy_dist, f.copy_len)
		}
		f.copy_len -= cnt
		if f.dict.avail_write() == 0 || f.copy_len > 0 {
			f.to_read = f.dict.read_flush()
			f.step = .huffman_block
			f.step_dict = true
			return
		}
		f.step_dict = false
	}
}

fn (mut f Decompressor) data_block() {
	// Uncompressed data starts at a byte boundary.
	f.nb = 0
	f.b = 0
	mut head := []u8{len: 4}
	nr := f.r.read_full(mut head) or {
		f.err = no_eof(err)
		return
	}
	f.roffset += i64(nr)
	n := int(head[0]) | int(head[1]) << 8
	nn := int(head[2]) | int(head[3]) << 8
	if u16(nn) != u16(~n) {
		f.err = CorruptInputError{
			offset: f.roffset
		}
		return
	}
	if n == 0 {
		f.to_read = f.dict.read_flush()
		f.finish_block()
		return
	}
	f.copy_len = n
	f.copy_data()
}

fn (mut f Decompressor) copy_data() {
	mut slice := f.dict.write_slice()
	if slice.len > f.copy_len {
		slice = unsafe { slice[..f.copy_len] }
	}
	mut cnt := 0
	for cnt < slice.len {
		mut rest := unsafe { slice[cnt..] }
		n := f.r.read(mut rest) or {
			f.roffset += i64(cnt)
			f.copy_len -= cnt
			f.dict.write_mark(cnt)
			f.err = no_eof(err)
			return
		}
		cnt += n
	}
	f.roffset += i64(cnt)
	f.copy_len -= cnt
	f.dict.write_mark(cnt)
	if f.dict.avail_write() == 0 || f.copy_len > 0 {
		f.to_read = f.dict.read_flush()
		f.step = .copy_data
		return
	}
	f.finish_block()
}

fn (mut f Decompressor) finish_block() {
	if f.final {
		if f.dict.avail_read() > 0 {
			f.to_read = f.dict.read_flush()
		}
		f.err = io.Eof{}
	}
	f.step = .next_block
}

fn (mut f Decompressor) more_bits() ! {
	c := f.r.read_byte() or { return no_eof(err) }
	f.roffset++
	f.b |= u32(c) << f.nb
	f.nb += 8
}

// huff_sym reads the next symbol of the fixed code, or of h1 (lit) or h2.
fn (mut f Decompressor) huff_sym(fixed bool, lit bool) !int {
	h := if fixed { &f.fixed } else if lit { &f.h1 } else { &f.h2 }
	mut n := u32(h.min)
	mut nb := f.nb
	mut b := f.b
	for {
		for nb < n {
			c := f.r.read_byte() or {
				f.b = b
				f.nb = nb
				return no_eof(err)
			}
			f.roffset++
			b |= u32(c) << (nb & 31)
			nb += 8
		}
		mut chunk := h.chunks[b & (huffman_num_chunks - 1)]
		n = chunk & huffman_count_mask
		if n > huffman_chunk_bits {
			chunk = h.links[chunk >> huffman_value_shift][(b >> huffman_chunk_bits) & h.link_mask]
			n = chunk & huffman_count_mask
		}
		if n <= nb {
			if n == 0 {
				f.b = b
				f.nb = nb
				failed := CorruptInputError{
					offset: f.roffset
				}
				f.err = failed
				return failed
			}
			f.b = b >> (n & 31)
			f.nb = nb - n
			return int(chunk >> huffman_value_shift)
		}
	}
	return 0
}

// DictDecoder is the sliding window of the last 32 KiB of output.
struct DictDecoder {
mut:
	hist   []u8
	wr_pos int
	rd_pos int
	full   bool
}

fn (mut d DictDecoder) init(size int) {
	d.hist = []u8{len: size}
	d.wr_pos = 0
	d.rd_pos = 0
	d.full = false
}

fn (d &DictDecoder) hist_size() int {
	return if d.full { d.hist.len } else { d.wr_pos }
}

fn (d &DictDecoder) avail_read() int {
	return d.wr_pos - d.rd_pos
}

fn (d &DictDecoder) avail_write() int {
	return d.hist.len - d.wr_pos
}

fn (mut d DictDecoder) write_slice() []u8 {
	return unsafe { d.hist[d.wr_pos..] }
}

fn (mut d DictDecoder) write_mark(cnt int) {
	d.wr_pos += cnt
}

fn (mut d DictDecoder) write_byte(c u8) {
	d.hist[d.wr_pos] = c
	d.wr_pos++
}

fn (mut d DictDecoder) write_copy(dist int, length int) int {
	dst_base := d.wr_pos
	mut dst_pos := dst_base
	mut src_pos := dst_pos - dist
	mut end_pos := dst_pos + length
	if end_pos > d.hist.len {
		end_pos = d.hist.len
	}
	if src_pos < 0 {
		src_pos += d.hist.len
		mut dst := unsafe { d.hist[dst_pos..end_pos] }
		dst_pos += copy(mut dst, d.hist[src_pos..])
		src_pos = 0
	}
	for dst_pos < end_pos {
		mut dst := unsafe { d.hist[dst_pos..end_pos] }
		dst_pos += copy(mut dst, d.hist[src_pos..dst_pos])
	}
	d.wr_pos = dst_pos
	return dst_pos - dst_base
}

fn (mut d DictDecoder) try_write_copy(dist int, length int) int {
	mut dst_pos := d.wr_pos
	end_pos := dst_pos + length
	if dst_pos < dist || end_pos > d.hist.len {
		return 0
	}
	dst_base := dst_pos
	src_pos := dst_pos - dist
	for dst_pos < end_pos {
		mut dst := unsafe { d.hist[dst_pos..end_pos] }
		dst_pos += copy(mut dst, d.hist[src_pos..dst_pos])
	}
	d.wr_pos = dst_pos
	return dst_pos - dst_base
}

fn (mut d DictDecoder) read_flush() []u8 {
	to_read := d.hist[d.rd_pos..d.wr_pos].clone()
	d.rd_pos = d.wr_pos
	if d.wr_pos == d.hist.len {
		d.wr_pos = 0
		d.rd_pos = 0
		d.full = true
	}
	return to_read
}
