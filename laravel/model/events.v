module model

import context
import laravel.db
import laravel.event

// Created is the event dispatched after create, first_or_create,
// update_or_create or create_related inserts a model's row. model holds
// the row as the database stored it.
pub struct Created[T] {
pub:
	model T
}

// Updated is the event dispatched after update, save, increment or
// update_or_create changes a model's row. model holds the row as it is
// now, and changes lists each column whose value changed.
pub struct Updated[T] {
pub:
	model   T
	changes []Change
}

// changed returns the change of a column, or none when the update left it
// as it was:
//
//	if change := e.changed('email') {
//		// tell the previous address, change.before
//	}
pub fn (e Updated[T]) changed(column string) ?Change {
	for change in e.changes {
		if change.column == column {
			return change
		}
	}
	return none
}

// Change is one column that an update changed, with its value before and
// after the write: the Go port's Old and New. (A field named new breaks
// V 0.5.2's build of a generic call whose argument is a function named
// new, such as laravel.build_services(services.new).)
pub struct Change {
pub:
	// column is the column's name.
	column string
	// before is the field's value before the update.
	before db.Value
	// after is the field's value after the update.
	after db.Value
}

// Deleted is the event dispatched after delete or destroy removes a
// model's row. model holds the model as it was.
pub struct Deleted[T] {
pub:
	model T
}

// dispatch_event delivers a model event to the listeners of the
// application that ctx carries, if it carries one.
fn dispatch_event[E](ctx context.Context, e E) ! {
	mut d := event.dispatcher_of(ctx) or { return }
	d.dispatch(ctx, e)!
}

// changes returns the columns among those written whose values differ
// between before and after, in the order of the model's fields.
fn changes[T](before T, after T, values db.Values) []Change {
	mut written := map[string]bool{}
	for column, _ in values {
		written[column.all_before('->').trim_space()] = true
	}
	old := db.values_of(before)
	now := db.values_of(after)
	mut out := []Change{}
	for column in columns_of[T]() {
		if !written[column] {
			continue
		}
		a := old[column] or { db.null }
		b := now[column] or { db.null }
		if !db.same_value(a, b) {
			out << Change{
				column: column
				before: a
				after:  b
			}
		}
	}
	return out
}
