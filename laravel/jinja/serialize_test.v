module jinja

import time

struct Address {
	city string
}

enum Role {
	admin
	member
}

type Pet = Address | Role

struct Base {
	id i64
}

struct Person {
	Base
	name     string
	age      ?int
	home     ?&Address
	work     &Address = unsafe { nil }
	role     Role
	pet      Pet
	seen     ?time.Time
	tags     []string
	scores   map[string]f64
	password string @[json: '-']
	secret   string @[skip]
	nick     string @[json: 'nickname']
	ratio    f64
	big      u64
}

fn test_structs_become_maps_of_their_fields() {
	p := Person{
		id:       7
		name:     'Ann'
		home:     &Address{'Cairo'}
		role:     .member
		pet:      Role.admin
		seen:     time.unix(1700000000)
		tags:     ['a']
		scores:   {
			'x': 1.5
		}
		password: 'p'
		secret:   's'
		nick:     'A'
		big:      max_u64
	}
	v := to_value(p)
	assert v.display() == '{"id": 7, "name": "Ann", "age": None, "home": {"city": "Cairo"}, "work": None, "role": "member", "pet": "admin", "seen": "2023-11-14T22:13:20Z", "tags": ["a"], "scores": {"x": 1.5}, "nickname": "A", "ratio": 0.0, "big": 18446744073709551615}'
	env := new_environment()
	mut m := new_value_map()
	m.insert(from_str('p'), v)
	assert env.render_str('{{ p.name }} {{ p.age }} {{ p.home.city }} {{ p.ratio }}', from_map(m))! == 'Ann None Cairo 0.0'
}

fn test_merge_maps_lets_later_maps_win() {
	merged := merge_maps([from_json('{"a": 1, "b": 2}')!, from_json('{"b": 3}')!])
	assert (merged.get_attr('a')!).display() == '1'
	assert (merged.get_attr('b')!).display() == '3'
}
