module validation

import context

struct Need {}

fn (n Need) validate(ctx context.Context, f Field) ! {
	if f.empty() {
		return Failure{
			rule: 'required'
		}
	}
}

fn (n Need) implicit() bool {
	return true
}

struct MaxLen {
	n int
}

fn (m MaxLen) validate(ctx context.Context, f Field) ! {
	size := f.size() or { return }
	if size > m.n {
		return Failure{
			rule:    'max'
			replace: {
				'max': m.n.str()
			}
		}
	}
}

struct Address {
	street string
}

fn (a &Address) rules() Rules {
	return rules_for(a, field_rules(&a.street, [Rule(Need{})]))
}

struct Post {
	title    string
	body     string @[json: 'content']
	tags     []string
	address  Address
	last_name string @[json: 'lastName']
}

fn (p &Post) rules() Rules {
	return rules_for(p, field_rules(&p.title, [Rule(Need{}), MaxLen{3}]), field_rules(&p.body,
		[Rule(Need{})]), field_rules(&p.last_name, [Rule(Need{})]))
}

fn test_direct_struct() {
	p := Post{
		title: 'hello'
	}
	errs := validate(context.background(), &p)!
	assert errs.to_map() == {
		'title':          ['The title field must not be greater than 3 characters.']
		'content':        ['The content field is required.']
		'address.street': ['The address.street field is required.']
		'lastName':       ['The last name field is required.']
	}
	assert errs.map(it.field) == ['title', 'content', 'address.street', 'lastName']
}

struct MapMember {
	role string
}

fn (m &MapMember) rules() Rules {
	return rules_for(m, field_rules(&m.role, [Rule(Need{})]))
}


struct MapsOfStructs {
	users  map[string]?&MapMember
	nested map[string]map[string]MapMember
	list   []?&MapMember
}

// Items of maps of maps and maps of options are read where they are, not
// through addresses V doesn't keep.
fn test_maps_of_maps_and_options_reach_their_items() {
	f := MapsOfStructs{
		users:  {
			'a': ?&MapMember(&MapMember{})
			'n': ?&MapMember(none)
		}
		nested: {
			'x': {
				'y': MapMember{}
			}
		}
		list:   [?&MapMember(&MapMember{})]
	}
	errs := validate(context.background(), &f) or { panic(err) }
	assert errs.map(it.field) == ['users.a.role', 'nested.x.y.role', 'list.0.role']
}

struct WithFunctionFields {
	flag    u8
	on_save fn () int = unsafe { nil } @[skip]
	count   int
	label   string
	on_done fn () = unsafe { nil } @[skip]
	last    u8
}

fn test_function_fields_get_their_true_offsets() {
	s := shape_of[WithFunctionFields]()
	all := s.every_field()
	assert all.map(it.name) == ['flag', 'on_save', 'count', 'label', 'on_done', 'last']
	assert all[1].offset == int(__offsetof(WithFunctionFields, on_save))
	assert all[2].offset == int(__offsetof(WithFunctionFields, count))
	assert all[4].offset == int(__offsetof(WithFunctionFields, on_done))
	assert all[5].offset == int(__offsetof(WithFunctionFields, last))
}
