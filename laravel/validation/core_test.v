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
