module httpclient

import io
import json2

// Event is one server-sent event that events reads.
pub struct Event {
pub:
	// name is the event's type, from its event: field, or empty.
	name string
	// data is the event's data: lines, joined by line breaks.
	data string
	// id is the last id: field's value, or empty.
	id string
}

// json reads an event's data as T:
//
//	chunk := event.json[ChatChunk]()!
pub fn (e Event) json[T]() !T {
	return json2.decode[T](e.data)
}

// Events reads server-sent events from a body, such as a stream's. next
// returns each whole event, and false at the end.
pub struct Events {
mut:
	body  Body
	buf   []u8
	eof   bool
	first bool = true
	id    string
	done  bool
}

// events reads the server-sent events of a body, such as a stream's:
//
//	mut stream := httpclient.token(key).json(payload).ensure_successful().stream(ctx, 'POST', 'https://api.openai.com/v1/chat/completions')!
//	defer {
//		stream.body.close()
//	}
//	mut events := httpclient.events(stream.body)
//	for {
//		event, ok := events.next()!
//		if !ok || event.data == '[DONE]' {
//			break
//		}
//		// ...
//	}
//
// Comments and an unfinished event at the end are skipped. A body that
// fails to read fails next once, and the events end.
pub fn events(body Body) Events {
	return Events{
		body: body
	}
}

// next returns the next event, and false when there are no more.
pub fn (mut e Events) next() !(Event, bool) {
	if e.done {
		return Event{}, false
	}
	mut name := ''
	mut data := []string{}
	mut has_data := false
	for {
		mut line, ok := e.line() or {
			e.done = true
			return err
		}
		if !ok {
			e.done = true
			return Event{}, false
		}
		if e.first {
			e.first = false
			if line.starts_with('﻿') {
				line = line['﻿'.len..]
			}
		}
		if line == '' {
			if has_data {
				return Event{
					name: name
					data: data.join('\n')
					id:   e.id
				}, true
			}
			name = ''
			data = []string{}
			continue
		}
		field, value := if colon := line.index(':') {
			line[..colon], line[colon + 1..]
		} else {
			line, ''
		}
		if line.contains(':') && field == '' {
			continue
		}
		v := if value.starts_with(' ') { value[1..] } else { value }
		match field {
			'event' {
				name = v
			}
			'data' {
				data << v
				has_data = true
			}
			'id' {
				if !v.contains('\0') {
					e.id = v
				}
			}
			else {}
		}
	}
	return Event{}, false
}

// line returns the next line, which may end with \r\n, \n or \r, and
// false at the end of the body.
fn (mut e Events) line() !(string, bool) {
	for {
		for i, b in e.buf {
			if b == `\n` {
				line := e.buf[..i].bytestr()
				e.buf = e.buf[i + 1..].clone()
				return line, true
			}
			if b == `\r` {
				// A \r at the end of what's arrived may start \r\n.
				if i + 1 == e.buf.len && !e.eof {
					break
				}
				line := e.buf[..i].bytestr()
				skip := if i + 1 < e.buf.len && e.buf[i + 1] == `\n` { 2 } else { 1 }
				e.buf = e.buf[i + skip..].clone()
				return line, true
			}
		}
		if e.eof {
			if e.buf.len > 0 {
				line := e.buf.bytestr()
				e.buf = []u8{}
				return line, true
			}
			return '', false
		}
		mut chunk := []u8{len: 4096}
		n := e.read_chunk(mut chunk)!
		if n < 0 {
			e.eof = true
			continue
		}
		e.buf << chunk[..n]
		if e.buf.len > 1 << 20 {
			return error('httpclient: an event line is longer than 1 MiB')
		}
	}
	return '', false
}

fn (mut e Events) read_chunk(mut chunk []u8) !int {
	return e.body.read(mut chunk) or {
		if err is io.Eof {
			return -1
		}
		return err
	}
}

// TextBody is a body read from a string, such as a test's events.
pub struct TextBody {
mut:
	data []u8
	pos  int
}

// text_body returns a body that reads text.
pub fn text_body(text string) &TextBody {
	return &TextBody{
		data: text.bytes()
	}
}

pub fn (mut t TextBody) read(mut buf []u8) !int {
	if t.pos >= t.data.len {
		return io.Eof{}
	}
	n := copy(mut buf, t.data[t.pos..])
	t.pos += n
	return n
}

pub fn (mut t TextBody) close() {}
