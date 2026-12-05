module validation

import x.json2
import laravel.db

// Sometimes wraps a field that a request may leave out entirely, such as
// a JSON PATCH body that sends only the fields that changed. present
// reports whether the request had the field (even as null), and value
// holds what it sent:
//
//	struct EditProfile {
//		name validation.Sometimes[string]
//		bio  validation.Sometimes[?string]
//	}
//
// Binding fills a Sometimes. When the request leaves the field out,
// validation skips every rule on it, required ones included, and every
// rule on the fields inside it.
pub struct Sometimes[T] {
pub mut:
	value   T
	present bool
}

// db_value is what a database write stores for the field: its value when
// the request had it, or db.omitted, which leaves the column out, as the
// Go port's writes unwrap a Sometimes:
//
//	db.table('posts').where('id', '=', id).update(r, {'title': form.title.db_value()})!
pub fn (s Sometimes[T]) db_value() db.Value {
	if !s.present {
		return db.omitted
	}
	return db.value_of(s.value)
}

// get returns the value and whether the request had the field.
pub fn (s Sometimes[T]) get() (T, bool) {
	return s.value, s.present
}

// is_zero reports whether the request left the field out.
pub fn (s Sometimes[T]) is_zero() bool {
	return !s.present
}

// sometimes_present reports whether the request had the field.
pub fn (s Sometimes[T]) sometimes_present() bool {
	return s.present
}

// to_json encodes the value alone.
pub fn (s Sometimes[T]) to_json() string {
	return json2.encode(s.value)
}
