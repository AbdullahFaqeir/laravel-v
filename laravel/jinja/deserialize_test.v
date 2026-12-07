// MiniJinja's deserialization tests (tests/test_deserialization.rs and
// test_value.rs's test_deserialize and test_via_deserialize).
module jinja

struct CountingSeq {
	ObjectBase
}

fn (o &CountingSeq) repr() ObjectRepr {
	return .seq
}

fn (o &CountingSeq) get_value(key Value) ?Value {
	idx := key.as_usize() or { return none }
	if idx < 3 {
		return from_i64(idx + 1)
	}
	return none
}

fn (o &CountingSeq) enumerate() Enumerator {
	return enumerate_seq(3)
}

struct DePoint {
	x i32
	y i32
}

enum DeLetter {
	a
	b
	c
}

struct DeUnit {
	name string
}

type DeShape = DePoint | DeUnit

struct DeSettings {
	name     string
	size     ?int
	tags     []string @[json: 'labels']
	internal string  @[skip]
}

fn test_seq() {
	assert deserialize[[]i32](from_seq([from_i64(1), from_i64(2), from_i64(3)]))! == [i32(1), 2, 3]
}

fn test_seq_object() {
	assert deserialize[[]i32](from_object(&CountingSeq{}))! == [i32(1), 2, 3]
}

fn test_map() {
	mut m := new_value_map()
	m.insert(from_str('foo'), from_i64(1))
	m.insert(from_str('bar'), from_i64(2))
	assert deserialize[map[string]int](from_map(m))! == {
		'foo': 1
		'bar': 2
	}
}

fn test_basics() {
	assert deserialize[bool](from_bool(true))! == true
	assert deserialize[bool](from_bool(false))! == false
	assert deserialize[f32](from_f64(1.0))! == 1.0
	assert deserialize[i32](from_i64(2))! == 2
	assert deserialize[string](from_str('foo'))! == 'foo'
	s := deserialize[DeSettings](from_json('{"name": "a", "size": 2, "labels": []}')!)!
	assert s.size? == 2
	t := deserialize[DeSettings](from_json('{"name": "a", "size": null, "labels": ["x"]}')!)!
	assert t.size == none && t.tags == ['x']
}

fn test_enum() {
	assert deserialize[DeLetter](from_str('a'))! == .a
	assert deserialize[DeLetter](from_str('b'))! == .b
	assert deserialize[DeLetter](from_json('{"c": null}')!)! == .c
	deserialize[DeLetter](from_str('d')) or {
		assert err.msg() == 'cannot deserialize: unknown variant `d`, expected one of `a`, `b`, `c`'
		return
	}
	assert false
}

fn test_invalid() {
	v := from_error(new_error(.bad_serialization, 'meh'))
	assert v.str() == '<invalid value: could not serialize to value: meh>'
	deserialize[bool](v) or {
		assert err.msg() == 'cannot deserialize: could not serialize to value: meh'
		return
	}
	assert false
}

fn test_deserialize() {
	point := deserialize[DePoint](from_json('{"x": 42, "y": -23}')!)!
	assert point == DePoint{42, -23}
	shape := deserialize[DeShape](from_json('{"DeUnit": {"name": "hello"}}')!)!
	assert shape is DeUnit && (shape as DeUnit).name == 'hello'
	// serde's derived structs read sequences too.
	assert deserialize[DePoint](from_json('[1, 2]')!)! == DePoint{1, 2}
}

fn test_via_deserialize() {
	mut env := new_environment()
	env.add_filter('foo', fn (mut state State, args []Value) !Value {
		point := via_deserialize[DePoint](if args.len > 0 { ?Value(args[0]) } else { none })!
		return from_str('${point.x}, ${point.y}')
	})
	mut state := env.empty_state()
	assert state.apply_filter('foo', [from_json('{"x": 42, "y": -23}')!])!.str() == '42, -23'
}

fn test_errors_read_as_serde_s() {
	cases := {
		'"foo"':      'invalid type: string "foo", expected i32'
		'1.5':        'invalid type: floating point `1.5`, expected i32'
		'3000000000': 'invalid value: integer `3000000000`, expected i32'
		'null':       'invalid type: unit value, expected i32'
		'[1]':        'invalid type: sequence, expected i32'
		'{}':         'invalid type: map, expected i32'
	}
	for json, want in cases {
		deserialize[i32](from_json(json)!) or {
			assert err.msg() == 'cannot deserialize: ${want}', json
			continue
		}
		assert false, json
	}
	deserialize[DePoint](from_json('{"x": 1}')!) or {
		assert err.msg() == 'cannot deserialize: missing field `y`'
		return
	}
	assert false
}
