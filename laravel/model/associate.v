module model

import context
import laravel.db

// create_related creates a model that a relationship of m holds, with the
// keys that link it to m:
//
//	mut comment := Comment{body: 'First!'}
//	model.create_related(r, post, 'comments', mut comment)!
//
// For HasOne and HasMany it sets the related model's foreign key to m's
// key before the insert. For BelongsToMany it inserts the model, then
// the join row, in one transaction.
pub fn create_related[T, R](ctx context.Context, m T, relation string, mut related R) ! {
	creator := creator_of[T, R](m, relation, 'create_related')!
	creator.create(ctx, mut related)!
}

// create_many_related creates several related models of m, in one
// transaction: all of them, or none.
pub fn create_many_related[T, R](ctx context.Context, m T, relation string, mut related []R) ! {
	creator := creator_of[T, R](m, relation, 'create_many_related')!
	if related.len == 0 {
		return
	}
	mut created := related.clone()
	mut target := &created
	db.transaction(ctx, fn [creator, mut target] [R](tx context.Context) ! {
		mut all := *target
		for i in 0 .. all.len {
			creator.create(tx, mut all[i])!
		}
		unsafe {
			*target = all
		}
	})!
	for i in 0 .. related.len {
		related[i] = created[i]
	}
}

// Creator creates the related models of one model's relationship.
struct Creator {
	// The column of the related model that refers to the parent, and the
	// value it gets; or the join table, for a BelongsToMany relationship.
	foreign string
	local   db.Value
	// morph_column is a MorphOne or MorphMany relationship's type column,
	// and morph the parent's morph name it gets.
	morph_column string
	morph        string
	join    ?Join
	owner   string
	name    string
	op      string
}

fn (c Creator) create[R](ctx context.Context, mut m R) ! {
	j := c.join or {
		c.relate(mut m)!
		create(ctx, mut m)!
		return
	}
	mut created := m
	mut target := &created
	db.transaction(ctx, fn [j, mut target] [R](tx context.Context) ! {
		mut one := *target
		create(tx, mut one)!
		j.insert(tx, [db.normalize(key_of(one))], []db.Values{})!
		unsafe {
			*target = one
		}
	})!
	m = created
}

// relate sets the columns of a related model that refer to its parent.
fn (c Creator) relate[R](mut m R) ! {
	relate_to(mut m, c.foreign, c.local, c.owner, c.op)!
	if c.morph_column != '' {
		relate_to(mut m, c.morph_column, db.Value(c.morph), c.owner, c.op)!
	}
}

// relate_to sets a related model's column that refers to its parent.
fn relate_to[R](mut m R, column string, value db.Value, owner string, operation string) ! {
	db.merge(mut m, db.Row{
		columns: [column]
		values:  [value]
	}) or {
		return error('model: ${operation} sets ${name_of[R]()}.${column} to the ${owner}\'s key: ${err.msg()}')
	}
}

// creator_of checks a relationship for a write of its related models,
// and returns what creates them.
fn creator_of[T, R](m T, relation string, operation string) !Creator {
	refuse_join_row[T](operation)!
	s := schema_of[T]()!
	r := s.relation(relation)!
	if r.kind == .morph_to {
		return error('model: ${operation} creates a model whose row refers to the ${s.name}, but ${s.name}\'s ${relation} is the ${s.name}\'s own type and key columns: create the parent with model.create, then set it with model.associate')
	}
	r.read_only(s, operation)!
	target := r.related()!
	given := schema_of[R]()!
	if given.name != target.name || given.table != target.table || given.holder != '' {
		return error('model: ${s.name}\'s ${relation} are ${target.shown()} models, but ${operation} was given a ${given.shown()}')
	}
	if r.kind == .belongs_to {
		return error('model: ${operation} creates a model whose row refers to the ${s.name}, but ${s.name}\'s ${relation} is the ${s.name}\'s foreign key: create the ${target.name} with model.create, then set the key')
	}
	require_id(m, operation)!
	if r.kind.joined() {
		mut j := join_of(m, relation, operation)!
		return Creator{
			join:  j
			owner: s.name
			name:  relation
			op:    operation
		}
	}
	mut morph_column := ''
	if r.kind in [.morph_one, .morph_many] {
		r.check_inverse(s, target)!
		morph_column = r.morph + '_type'
		if morph_column !in target.columns {
			return error('model: the ${r.name} relationship reads ${target.name}\'s ${morph_column} column, but ${target.name} has no field for it')
		}
	}
	k := r.keys(s, target)!
	foreign := k.remote[target.table.len + 1..]
	if foreign !in target.columns {
		return error('model: the ${r.name} relationship reads ${target.name}\'s ${foreign} column, but ${target.name} has no field for it')
	}
	if k.local !in s.columns {
		return error('model: the ${r.name} relationship reads ${s.name}\'s ${k.local} column, but ${s.name} has no field for it')
	}
	local := db.normalize(db.values_of(m)[k.local] or { db.null })
	if local is db.Null {
		return error('model: ${operation} sets the keys of ${s.name}\'s ${relation}, which refer to its ${k.local}, but this ${s.name}\'s ${k.local} is null')
	}
	return Creator{
		foreign:      foreign
		local:        local
		morph_column: morph_column
		morph:        s.morph
		owner:        s.name
		name:         relation
		op:           operation
	}
}

// relate sets the key of a related model that links it to m, without
// writing it, for a HasOne or HasMany relationship: the related model's
// foreign key gets m's key.
pub fn relate[T, R](m T, relation string, mut related R) ! {
	refuse_join_row[T]('relate')!
	s := schema_of[T]()!
	r := s.relation(relation)!
	if r.kind in [.belongs_to, .morph_to] {
		return error('model: relate sets a foreign key that refers to the ${s.name}, but ${s.name}\'s ${relation} is the ${s.name}\'s own foreign key: use model.associate')
	}
	r.read_only(s, 'relate')!
	if r.kind.joined() {
		return
	}
	creator := creator_of[T, R](m, relation, 'relate')!
	creator.relate(mut related)!
}

// associate sets a model's foreign key to the key of the parent it
// belongs to, and its relationship field to the parent, without writing
// it:
//
//	model.associate(mut comment, 'post', post)!
//	model.save(r, mut comment)!
pub fn associate[T, P](mut m T, relation string, parent P) ! {
	s, r := parent_of[T](relation, 'associate')!
	if r.kind == .morph_to {
		associate_morph(mut m, s, r, parent)!
		return
	}
	target := r.related()!
	given := schema_of[P]()!
	if given.name != target.name || given.table != target.table || given.holder != '' {
		return error('model: ${s.name}\'s ${relation} is a ${target.name}, but associate was given a ${given.shown()}')
	}
	k := r.keys(s, target)!
	owner_column := k.remote[target.table.len + 1..]
	if owner_column !in target.columns {
		return error('model: the ${r.name} relationship reads ${target.name}\'s ${owner_column} column, but ${target.name} has no field for it')
	}
	if k.local !in s.columns {
		return error('model: the ${r.name} relationship reads ${s.name}\'s ${k.local} column, but ${s.name} has no field for it')
	}
	mut owner := db.normalize(db.values_of(parent)[owner_column] or { db.null })
	if owner is db.Null {
		// A parent without a key leaves the foreign key empty.
		zero := []T{len: 1}
		owner = db.values_of(zero[0])[k.local] or { db.null }
	}
	db.merge(mut m, db.Row{
		columns: [k.local]
		values:  [owner]
	}) or {
		return error('model: associate sets ${s.name}.${k.local} to the ${target.name}\'s key: ${err.msg()}')
	}
	// The field points to a copy of the parent on the heap.
	held := []P{len: 1, init: parent}
	sample := ?&P(none)
	mut dest := field_of(&m, relation, sample)
	unsafe {
		*dest = &held[0]
	}
}

// associated reports whether a model's foreign key for a BelongsTo
// relationship holds a key, without a query.
pub fn associated[T](m T, relation string) !bool {
	s, r := parent_of[T](relation, 'associated')!
	column := if r.kind == .morph_to { relation + '_id' } else { r.keys(s, r.related()!)!.local }
	value := db.normalize(db.values_of(m)[column] or { db.null })
	return value !is db.Null && !db.is_zero(value)
}

// associate_morph sets a MorphTo relationship's type and key columns to a
// parent's morph name and key, and its field to the parent.
fn associate_morph[T, P](mut m T, s &Schema, r &Relation, parent P) ! {
	given := schema_of[P]()!
	if given.holder != '' || r.variants.all(it.model != given.name) {
		return error('model: ${s.name}\'s ${r.name} holds a ${r.morph_type}, but associate was given a ${given.shown()}, which isn\'t one of its models')
	}
	for column in [r.name + '_type', r.name + '_id'] {
		if column !in s.columns {
			return error('model: the ${r.name} relationship reads ${s.name}\'s ${column} column, but ${s.name} has no field for it')
		}
	}
	db.merge(mut m, db.Row{
		columns: [r.name + '_type', r.name + '_id']
		values:  [db.Value(given.morph), db.normalize(key_of(parent))]
	}) or {
		return error('model: associate sets ${s.name}\'s ${r.name}_type and ${r.name}_id to the ${given.name}\'s: ${err.msg()}')
	}
	$for field in T.fields {
		$if field.typ is $option {
			if field.name == r.name {
				set_morph(mut m.$(field.name), parent)
			}
		}
	}
}

fn parent_of[T](name string, operation string) !(&Schema, &Relation) {
	refuse_join_row[T](operation)!
	s := schema_of[T]()!
	r := s.relation(name)!
	if r.kind !in [.belongs_to, .morph_to] {
		return error('model: ${operation} reads a foreign key of the ${s.name}, but ${s.name}\'s ${name} is a ${r.kind.mark()} relationship, not BelongsTo or MorphTo')
	}
	return s, r
}
