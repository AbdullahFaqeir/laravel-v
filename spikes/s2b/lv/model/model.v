module model

@[attribute]
pub struct Table {
pub:
	name string
}

@[attribute]
pub struct HasMany {}

@[attribute]
pub struct BelongsTo {}

// ForeignKey overrides the conventional foreign key of a relationship.
@[attribute]
pub struct ForeignKey {
pub:
	name string
}

pub struct Relation {
pub:
	field       string
	kind        string
	foreign_key string
}

pub fn table_of[T]() string {
	mut name := ''
	$for a in T.attributes {
		$if a is Table {
			name = a.name
		}
	}
	return name
}

pub fn relations_of[T]() []Relation {
	mut out := []Relation{}
	$for field in T.fields {
		mut kind := ''
		mut fk := ''
		$for a in field.attributes {
			$if a is HasMany {
				kind = 'has_many'
			} $else $if a is BelongsTo {
				kind = 'belongs_to'
			} $else $if a is ForeignKey {
				fk = a.name
			}
		}
		if kind != '' {
			out << Relation{
				field:       field.name
				kind:        kind
				foreign_key: fk
			}
		}
	}
	return out
}
