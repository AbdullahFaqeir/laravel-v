module model

import context
import laravel.db

// A model runs its own code before a write by having a method with a
// hook's name. Each runs in a transaction with its write, so what it
// writes with the context it is given is undone when the write fails,
// and an error it returns stops the write and is the write's error.
//
// creating runs before create, first_or_create and update_or_create
// insert a row, and the row gets the fields it sets:
//
//	fn (mut a Article) creating(ctx context.Context) ! {
//		a.slug = slug(a.title)
//	}
//
// updating runs before update, save, increment and update_or_create
// change a row. It is given the columns about to be written, and may add
// to them, change them or remove them. For update the model holds its
// fields as they were, and for save as your code set them:
//
//	fn (a Article) updating(ctx context.Context, mut values db.Values) ! {
//		if a.locked {
//			return error('the article is locked')
//		}
//		if title := values['title'] {
//			values['slug'] = slug(title.string_or(''))
//		}
//	}
//
// deleting runs before delete and destroy remove a row:
//
//	fn (a Article) deleting(ctx context.Context) ! {
//		if a.locked {
//			return error('the article is locked')
//		}
//	}
//
// A hook is found by its name and its parameters together, so a method
// named creating with other parameters is an ordinary method, and never
// runs: the Go port stops the program for one, and V has no way to tell
// here without a cost to every build. hooks_of lists the hooks a model
// has, for a test to check:
//
//	assert model.hooks_of[Article]() == ['creating', 'updating', 'deleting']
//
// Writes of many rows at once (a query's update and delete, upsert and
// insert_many) run no hooks.
//
// The hooks are found through these interfaces, and not by listing the
// model's methods at compile time: V 0.5.2 checks every generic call
// again in a program that lists a type's methods, and compiling the
// model tests took 4 GB of memory that way.

// CreatingHook is a model with a creating hook.
pub interface CreatingHook {
mut:
	creating(ctx context.Context) !
}

// UpdatingHook is a model with an updating hook.
pub interface UpdatingHook {
	updating(ctx context.Context, mut values db.Values) !
}

// DeletingHook is a model with a deleting hook.
pub interface DeletingHook {
	deleting(ctx context.Context) !
}

// hooks_of lists the hooks a model has, of creating, updating and
// deleting, in that order.
pub fn hooks_of[T]() []string {
	return ['creating', 'updating', 'deleting'].filter(has_hook[T](it))
}

// has_hook reports whether a model has a hook.
fn has_hook[T](name string) bool {
	$if T is CreatingHook {
		if name == 'creating' {
			return true
		}
	}
	$if T is UpdatingHook {
		if name == 'updating' {
			return true
		}
	}
	$if T is DeletingHook {
		if name == 'deleting' {
			return true
		}
	}
	return false
}

fn run_creating[T](ctx context.Context, mut m T) ! {
	$if T is CreatingHook {
		m.creating(ctx)!
	}
}

fn run_updating[T](ctx context.Context, mut m T, mut values db.Values) ! {
	$if T is UpdatingHook {
		m.updating(ctx, mut values)!
	}
}

fn run_deleting[T](ctx context.Context, mut m T) ! {
	$if T is DeletingHook {
		m.deleting(ctx)!
	}
}

// creating_row runs a model's creating hook on a model filled from the
// row about to be inserted, and returns the row with the columns whose
// fields the hook changed. Without a hook it returns the row as it is.
fn creating_row[T](ctx context.Context, mut m T, row db.Values) !db.Values {
	if !has_hook[T]('creating') {
		return row
	}
	name := name_of[T]()
	mut names := row.keys()
	names.sort()
	for column in names {
		value := db.normalize(row[column] or { db.null })
		if value is db.Null {
			// The field stays at its zero value.
			continue
		}
		db.merge(mut m, db.Row{
			columns: [column]
			values:  [value]
		}) or {
			return error('model: ${name}\'s creating hook needs a ${name}, but the value for ${column} can\'t fill it: ${err.msg()}')
		}
	}
	before := db.values_of(m)
	run_creating(ctx, mut m)!
	mut changed := row.clone()
	for column, value in db.values_of(m) {
		if !db.same_value(before[column] or { db.null }, value) {
			changed[column] = value
		}
	}
	return changed
}
