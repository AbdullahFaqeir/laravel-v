// Module factory builds models filled with realistic fake data, for tests
// and seeders, after the Go port's factory package.
//
// A Factory wraps a definition that returns a model with its default
// values, and states that change them. Both get a Faker, whose clock
// follows the application's. Applications usually define their factories
// in database/factories:
//
//	pub fn user() factory.Factory[models.User] {
//		return factory.new(fn (fake &factory.Faker) models.User {
//			return models.User{
//				name:              fake.name()
//				email:             fake.unique().email()
//				email_verified_at: fake.now()
//				password:          fake.password()
//			}
//		})
//	}
//
//	pub fn unverified(_ &factory.Faker, mut user models.User) {
//		user.email_verified_at = none
//	}
//
// A factory is a value, and each method returns a new one, so one can be
// shared by many tests. The Go port's For, Has, Attach and Recycle take a
// second type, which a V method can't, so here they are functions:
//
//	posts := factory.for_factory(post(), 'user', user())
//	writers := factory.has(user(), 'posts', 3, posts)
//
// create and create_many insert models with model.create, in a
// transaction of ctx, so hooks, events and timestamps run as they do in
// the application:
//
//	users := factories.user().state(factories.unverified).create_many(ctx, 50)!
//
// Factories draw their values from the faker of the context, from
// with_faker, which db:seed and laraveltest set.
module factory

import context
import laravel.db
import laravel.model

// Factory builds and inserts models of type M from a definition, with
// states, sequences, parents, children and callbacks. Each method returns
// a new Factory and leaves the one it was called on as it was.
pub struct Factory[M] {
	definition fn (fake &Faker) M = unsafe { nil }
	states     []fn (fake &Faker, mut m M)
	sequences  []fn (fake &Faker, mut m M, i int)
	parents    []Parent[M]
	children   []Child[M]
	making     []fn (mut m M)
	after      []fn (ctx context.Context, mut m M) !
	recycled   []Recycled
}

// Parent is the model, or the factory of the model, that for_model or
// for_factory gives a BelongsTo or MorphTo relationship: set fills the
// relationship of a model being built.
struct Parent[M] {
	relation string
	set      fn (ctx context.Context, fake &Faker, recycled []Recycled, how Mode, mut m M) ! = unsafe { nil }
}

// Child is the work that has or attach does once its model is created.
struct Child[M] {
	// loads are the relationships that the work writes, which the
	// created model is loaded with.
	loads  []string
	create fn (ctx context.Context, fake &Faker, recycled []Recycled, mut m M) ! = unsafe { nil }
}

// Recycled is a model to use as a parent, by the name of its type, at the
// address of a copy.
struct Recycled {
	name  string
	model voidptr
}

// Mode is what a build is for.
enum Mode {
	// making builds a model without a database, so it skips the parents
	// that a factory would create.
	making
	creating
	// inserting can't create parents, so a parent factory is an error.
	inserting
}

// new returns a factory of models of type M, whose default values the
// definition gives.
pub fn new[M](definition fn (fake &Faker) M) Factory[M] {
	return Factory[M]{
		definition: definition
	}
}

// state returns a factory that changes each model with state, after the
// definition and the states added before. A state gets the definition's
// faker, so fake.now follows a test's travels in time:
//
//	pub fn published(fake &factory.Faker, mut post models.Post) {
//		post.published_at = fake.now().add_days(-1)
//	}
pub fn (f Factory[M]) state(state fn (fake &Faker, mut m M)) Factory[M] {
	mut g := f.clone()
	g.states << state
	return g
}

// sequence returns a factory that calls state with each model and its
// index in the call, from 0, to vary the models of one create_many:
//
//	f.sequence(fn (_ &factory.Faker, mut user models.User, i int) {
//		user.is_admin = i % 2 == 0
//	})
pub fn (f Factory[M]) sequence(state fn (fake &Faker, mut m M, i int)) Factory[M] {
	mut g := f.clone()
	g.sequences << state
	return g
}

// after_making returns a factory that calls callback on each model it
// builds, after its states, sequences and parents, and before create
// inserts it. make calls it too.
pub fn (f Factory[M]) after_making(callback fn (mut m M)) Factory[M] {
	mut g := f.clone()
	g.making << callback
	return g
}

// after_creating returns a factory that calls callback after each model
// and its children are inserted, in the same transaction. The model holds
// the relationships the factory created. An error from callback rolls the
// whole transaction back.
pub fn (f Factory[M]) after_creating(callback fn (ctx context.Context, mut m M) !) Factory[M] {
	mut g := f.clone()
	g.after << callback
	return g
}

// for_model returns a factory whose models belong to a parent that
// exists, through a BelongsTo or MorphTo relationship:
//
//	factory.for_model(posts, 'user', user)
//
// Each model holds a copy of the parent in the relationship's field. A
// later for_model or for_factory of the same relationship replaces this
// one, and a state that sets the foreign key itself skips it. It panics
// when relation isn't a BelongsTo or MorphTo of M, or the parent's id is
// zero.
pub fn for_model[M, P](f Factory[M], relation string, parent P) Factory[M] {
	check_parent[M](relation)
	if model.key_of(parent) is db.Null || db.is_zero(model.key_of(parent)) {
		panic('factory: for_model takes a ${typeof[P]().name} that exists, but its id is zero: create it first')
	}
	return f.with_parent(Parent[M]{
		relation: relation
		set:      fn [relation, parent] [M, P](_ context.Context, _ &Faker, _ []Recycled, _ Mode, mut m M) ! {
			model.associate(mut m, relation, parent)!
		}
	})
}

// for_factory returns a factory whose models each belong to a new parent
// that another factory creates, through a BelongsTo or MorphTo
// relationship:
//
//	factory.for_factory(posts, 'user', factories.user().state(factories.unverified))
//
// A recycled model of the parent's type takes the place of a new one. It
// panics when relation isn't a BelongsTo or MorphTo of M.
pub fn for_factory[M, P](f Factory[M], relation string, parent Factory[P]) Factory[M] {
	check_parent[M](relation)
	return f.with_parent(Parent[M]{
		relation: relation
		set:      fn [relation, parent] [M, P](ctx context.Context, fake &Faker, recycled []Recycled, how Mode, mut m M) ! {
			if picked := pick_recycled[P](recycled, fake) {
				model.associate(mut m, relation, picked)!
				return
			}
			match how {
				.making {
					return
				}
				.inserting {
					return error("factory: insert_many can't create a ${typeof[P]().name} for the ${relation} relationship: pass for_model a model that exists, or recycle one")
				}
				.creating {}
			}
			created := parent.create_ith(ctx, fake, with_recycled(recycled, parent.recycled),
				0, [], unsafe { nil }, insert_model[P])!
			model.associate(mut m, relation, created)!
		}
	})
}

// check_parent panics when relation isn't a BelongsTo or MorphTo of M.
fn check_parent[M](relation string) {
	holder := []M{len: 1}
	model.associated(holder[0], relation) or { panic(err.msg()) }
}

fn (f Factory[M]) with_parent(p Parent[M]) Factory[M] {
	mut g := f.clone()
	g.parents = g.parents.filter(it.relation != p.relation)
	g.parents << p
	return g
}

// has returns a factory that creates count children of each model with
// another factory, through a HasOne, HasMany, BelongsToMany, MorphOne or
// MorphMany relationship:
//
//	user := factory.has(factories.user(), 'posts', 3, factories.post()).create(ctx)!
//
// For a HasOne or HasMany, has sets each child's foreign key to the
// model's key before the child's parents are filled, so the child creates
// no parent of its own; the type and key columns of a MorphOne or
// MorphMany likewise. For a BelongsToMany it inserts the join rows. The
// created model holds its children, and theirs. It panics when relation
// isn't a relationship from M to R.
pub fn has[M, R](f Factory[M], relation string, count int, children Factory[R]) Factory[M] {
	check_child[M, R](relation)
	return f.with_child(relation, count, children, unsafe { nil })
}

// has_one is has with a count of 1, for a HasOne or MorphOne:
//
//	user := factory.has_one(factories.user(), 'profile', factories.profile()).create(ctx)!
pub fn has_one[M, R](f Factory[M], relation string, child Factory[R]) Factory[M] {
	return has(f, relation, 1, child)
}

// has_with is has for a BelongsToMany, with values for the join row of
// the ith child:
//
//	factory.has_with(posts, 'tags', 2, tags, fn (i int) db.Values {
//		return {'pinned': db.Value(i == 0)}
//	})
pub fn has_with[M, R](f Factory[M], relation string, count int, children Factory[R], values fn (i int) db.Values) Factory[M] {
	check_child[M, R](relation)
	return f.with_child(relation, count, children, values)
}

// check_child panics when relation isn't a relationship from M to R. The
// model it checks with has an id, since relate refuses one without.
fn check_child[M, R](relation string) {
	mut holder := []M{len: 1}
	db.merge(mut holder[0], db.Row{
		columns: ['id']
		values:  [db.Value(i64(1))]
	}) or {}
	mut child := []R{len: 1}
	model.relate(holder[0], relation, mut child[0]) or { panic(err.msg()) }
}

fn (f Factory[M]) with_child[R](relation string, count int, children Factory[R], values fn (i int) db.Values) Factory[M] {
	mut loads := [relation]
	for load in children.loads() {
		loads << relation + '.' + load
	}
	mut g := f.clone()
	g.children << Child[M]{
		loads:  loads
		create: fn [relation, count, children, values] [M, R](ctx context.Context, fake &Faker, recycled []Recycled, mut m M) ! {
			pool := with_recycled(recycled, children.recycled)
			parent := m
			for i in 0 .. count {
				relate := fn [parent, relation] [M, R](mut r R) ! {
					model.relate(parent, relation, mut r)!
				}
				if values == unsafe { nil } {
					children.create_ith(ctx, fake, pool, i, [], relate, fn [parent, relation] [M, R](ctx context.Context, mut r R) ! {
						model.create_related(ctx, parent, relation, mut r)!
					})!
				} else {
					row := values(i)
					children.create_ith(ctx, fake, pool, i, [], relate, fn [parent, relation, row] [M, R](ctx context.Context, mut r R) ! {
						model.create(ctx, mut r)!
						model.attach_one(ctx, parent, relation, r, row)!
					})!
				}
			}
		}
	}
	return g
}

// attach returns a factory that links each model it creates to related
// models that exist, by their keys or themselves, through a BelongsToMany
// relationship, with model.attach:
//
//	factory.attach(posts, 'tags', [go_tag, laravel_tag]).create_many(ctx, 5)!
//	factory.attach(posts, 'tags', [go_tag.id, laravel_tag.id]).create_many(ctx, 5)!
pub fn attach[M, K](f Factory[M], relation string, keys []K) Factory[M] {
	return f.with_work(relation, fn [relation, keys] [M, K](ctx context.Context, m M) ! {
		model.attach(ctx, m, relation, keys)!
	})
}

// attach_with is attach with values for each join row's other columns,
// with model.attach_with.
pub fn attach_with[M, K](f Factory[M], relation string, links map[K]db.Values) Factory[M] {
	return f.with_work(relation, fn [relation, links] [M, K](ctx context.Context, m M) ! {
		model.attach_with(ctx, m, relation, links)!
	})
}

fn (f Factory[M]) with_work(relation string, work fn (ctx context.Context, m M) !) Factory[M] {
	mut g := f.clone()
	g.children << Child[M]{
		loads:  [relation]
		create: fn [work] [M](ctx context.Context, _ &Faker, _ []Recycled, mut m M) ! {
			work(ctx, m)!
		}
	}
	return g
}

// recycle returns a factory that uses models that exist wherever it, or a
// factory of a parent or a child it creates, needs a parent of their
// type. With several models of a type, each parent is one of them at
// random:
//
//	comments := factory.recycle(factories.comment(), [user]).create_many(ctx, 3)!
//
// Here every comment, and the post made for each, belongs to user. Call
// recycle again for models of another type. It panics when a model's id
// is zero.
pub fn recycle[M, R](f Factory[M], models []R) Factory[M] {
	mut g := f.clone()
	name := typeof[R]().name
	for m in models {
		key := model.key_of(m)
		if key is db.Null || db.is_zero(key) {
			panic('factory: recycle takes a ${name} that exists, but its id is zero: create it first')
		}
		held := []R{len: 1, init: m}
		g.recycled << Recycled{
			name:  name
			model: voidptr(&held[0])
		}
	}
	return g
}

// make builds a model in memory, without writing it. It creates no
// parents and no children, though for_model with a model that exists
// still sets the foreign key. Its random values come from the faker of
// ctx.
pub fn (f Factory[M]) make(ctx context.Context) M {
	return f.make_with(ctx, [])
}

// make_with is make with states of its own, applied after the factory's
// states and sequences.
pub fn (f Factory[M]) make_with(ctx context.Context, states []fn (mut m M)) M {
	return f.build(ctx, faker_of(ctx), f.recycled, 0, states, unsafe { nil }, .making) or {
		panic(err.msg())
	}
}

// create builds and inserts one model, with its parents and children, in
// one transaction, and returns it with its id, timestamps, the database's
// defaults and the relationships it created.
pub fn (f Factory[M]) create(ctx context.Context) !M {
	return f.create_with(ctx, [])
}

// create_with is create with states of its own, applied after the
// factory's states and sequences:
//
//	factories.post().create_with(ctx, [fn [owner] (mut p Post) { p.user_id = owner.id }])!
pub fn (f Factory[M]) create_with(ctx context.Context, states []fn (mut m M)) !M {
	models := f.create_many_with(ctx, 1, states)!
	return models[0]
}

// create_many builds and inserts count models in one transaction. When an
// insert or a callback fails, it rolls back, and writes nothing.
pub fn (f Factory[M]) create_many(ctx context.Context, count int) ![]M {
	return f.create_many_with(ctx, count, [])
}

// create_many_with is create_many with states of its own.
pub fn (f Factory[M]) create_many_with(ctx context.Context, count int, states []fn (mut m M)) ![]M {
	fake := faker_of(ctx)
	return db.transaction_value[[]M](ctx, fn [f, fake, count, states] [M](tx context.Context) ![]M {
		mut models := []M{cap: count}
		for i in 0 .. count {
			models << f.create_ith(tx, fake, f.recycled, i, states, unsafe { nil }, insert_model[M])!
		}
		if f.children.len > 0 {
			model.load_many(tx, mut models, f.loads())!
		}
		return models
	})
}

// insert_many inserts count models in batches with model.insert_many, to
// seed a large table quickly. Unlike create_many it returns no models,
// runs no model hooks, dispatches no events, and calls no after_creating
// callbacks.
//
// It can't create related models, so parents must come from for_model,
// from recycle, or from a state that sets the foreign key. A factory with
// has or attach, or with a for_factory that would create a parent, fails
// before it writes anything.
pub fn (f Factory[M]) insert_many(ctx context.Context, count int) ! {
	f.insert_many_with(ctx, count, [])!
}

// insert_many_with is insert_many with states of its own.
pub fn (f Factory[M]) insert_many_with(ctx context.Context, count int, states []fn (mut m M)) ! {
	fake := faker_of(ctx)
	if f.children.len > 0 {
		return error("factory: insert_many doesn't create related models, but the ${typeof[M]().name} factory has a has or an attach: use create_many")
	}
	mut models := []M{cap: count}
	for i in 0 .. count {
		models << f.build(ctx, fake, f.recycled, i, states, unsafe { nil }, .inserting)!
	}
	model.insert_many(ctx, models)!
}

// insert_model inserts a model, for create.
fn insert_model[M](ctx context.Context, mut m M) ! {
	model.create(ctx, mut m)!
}

// build returns the model that the factory builds as the ith of a call:
// the definition's, with the factory's states, its sequences, then
// states, then before (such as setting the foreign key of a has), then
// the parents whose foreign keys aren't set yet, then the after_making
// callbacks.
fn (f Factory[M]) build(ctx context.Context, fake &Faker, recycled []Recycled, i int, states []fn (mut m M), before fn (mut m M) !, how Mode) !M {
	mut m := f.definition(fake)
	for state in f.states {
		state(fake, mut m)
	}
	for state in f.sequences {
		state(fake, mut m, i)
	}
	for state in states {
		state(mut m)
	}
	if before != unsafe { nil } {
		before(mut m)!
	}
	for p in f.parents {
		if model.associated(m, p.relation)! {
			continue
		}
		p.set(ctx, fake, recycled, how, mut m)!
	}
	for callback in f.making {
		callback(mut m)
	}
	return m
}

// create_ith builds the ith model, inserts it with insert, and finishes
// it.
fn (f Factory[M]) create_ith(ctx context.Context, fake &Faker, recycled []Recycled, i int, states []fn (mut m M), before fn (mut m M) !, insert fn (ctx context.Context, mut m M) !) !M {
	mut m := f.build(ctx, fake, recycled, i, states, before, .creating)!
	insert(ctx, mut m)!
	f.finish(ctx, fake, recycled, mut m)!
	return m
}

// finish creates the model's children and calls its after_creating
// callbacks, which see the relationships the children wrote.
fn (f Factory[M]) finish(ctx context.Context, fake &Faker, recycled []Recycled, mut m M) ! {
	for child in f.children {
		child.create(ctx, fake, recycled, mut m)!
	}
	if f.after.len == 0 {
		return
	}
	if f.children.len > 0 {
		model.load(ctx, mut m, f.loads())!
	}
	for callback in f.after {
		callback(ctx, mut m)!
	}
}

// loads returns the relationships that the factory writes: its parents',
// its children's, and theirs in turn.
fn (f Factory[M]) loads() []string {
	mut loads := []string{}
	for p in f.parents {
		loads << p.relation
	}
	for child in f.children {
		for load in child.loads {
			if load !in loads {
				loads << load
			}
		}
	}
	return loads
}

fn (f Factory[M]) clone() Factory[M] {
	return Factory[M]{
		definition: f.definition
		states:     f.states.clone()
		sequences:  f.sequences.clone()
		parents:    f.parents.clone()
		children:   f.children.clone()
		making:     f.making.clone()
		after:      f.after.clone()
		recycled:   f.recycled.clone()
	}
}

fn with_recycled(pool []Recycled, more []Recycled) []Recycled {
	if more.len == 0 {
		return pool
	}
	mut all := pool.clone()
	all << more
	return all
}

// pick_recycled returns one of the recycled models of type P, at random,
// or none when there is none.
fn pick_recycled[P](pool []Recycled, fake &Faker) ?P {
	name := typeof[P]().name
	models := pool.filter(it.name == name)
	if models.len == 0 {
		return none
	}
	picked := models[fake.number(0, models.len - 1)]
	return unsafe { *(&P(picked.model)) }
}
