module validation

// Validate declares Laravel-style pipe rules on an input field.
@[attribute]
pub struct Validate {
pub:
	rules string
}

// Input renames the field in form/JSON input.
@[attribute]
pub struct Input {
pub:
	name string
}

pub struct FieldRules {
pub:
	field string
	input string
	rules string
}

// rules_of collects each field's declared rules at compile time.
pub fn rules_of[T]() []FieldRules {
	mut out := []FieldRules{}
	$for field in T.fields {
		mut input := field.name
		mut rules := ''
		$for a in field.attributes {
			$if a is Validate {
				rules = a.rules
			} $else $if a is Input {
				input = a.name
			}
		}
		out << FieldRules{
			field: field.name
			input: input
			rules: rules
		}
	}
	return out
}
