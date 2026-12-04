module main

import context
import time
import laravel.db
import laravel.db.sqlite

fn open_memory() (&db.Database, context.Context) {
	d := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	) or { panic(err) }
	mut bg := context.background()
	ctx := db.with_database(bg, d)
	db.unprepared(ctx, '
		create table users (id integer primary key, name text not null, email text unique, nickname text, votes integer not null default 0, score real, avatar blob, active integer not null default 1, joined_at text);
		create table accounts (id integer primary key, balance integer not null check (balance >= 0));
	') or { panic(err) }
	return d, ctx
}

struct User {
	id        i64
	name      string
	email     ?string
	nickname  ?string
	votes     int
	score     ?f64
	avatar    ?[]u8
	active    bool
	joined_at ?time.Time
	unread    int @[db.Skip]
}

struct Summary {
	id       i64
	fullname string @[db.Column(name: 'name')]
}

fn exec_error(ctx context.Context, stmt string, args ...db.Value) IError {
	db.exec(ctx, stmt, ...args) or { return err }
	return error('no error')
}

fn select_error(ctx context.Context, stmt string, args ...db.Value) IError {
	db.select[string](ctx, stmt, ...args) or { return err }
	return error('no error')
}

fn test_exec_select_and_typed_mapping() {
	_, ctx := open_memory()
	joined := time.parse('2026-12-04 17:30:00')!
	res := db.exec(ctx, 'insert into users (name, email, nickname, votes, score, avatar, active, joined_at) values (?, ?, ?, ?, ?, ?, ?, ?)',
		'Taylor', 'taylor@example.com', db.null, 3, 4.5, [u8(0), 1, 255], true, joined)!
	assert res.rows_affected == 1 && res.last_insert_id == 1
	db.exec(ctx, 'insert into users (name, votes, active) values (?, ?, ?)', "O'Brien; drop table users; --",
		0, false)!

	users := db.select[User](ctx, 'select * from users order by id')!
	assert users.len == 2
	assert users[0].name == 'Taylor'
	assert users[0].email or { '' } == 'taylor@example.com'
	assert users[0].nickname == none
	assert users[0].votes == 3
	assert users[0].score or { 0 } == 4.5
	assert users[0].avatar or { []u8{} } == [u8(0), 1, 255]
	assert users[0].active
	assert (users[0].joined_at or { time.Time{} }).format_ss() == '2026-12-04 17:30:00'
	assert users[1].name.starts_with("O'Brien")
	assert !users[1].active && users[1].email == none && users[1].joined_at == none

	// plain values read the first column
	assert db.select[string](ctx, 'select name from users where votes > ?', 1)! == ['Taylor']
	assert db.select_one[i64](ctx, 'select count(*) from users')! == 2
	nickname := db.select_one[db.Value](ctx, 'select nickname from users where id = 1')!
	assert nickname.is_null() && nickname.string_or('none') == 'none'
	assert db.select_one[db.Value](ctx, 'select votes from users where id = 1')!.i64_or(0) == 3
	summary := db.select_one[Summary](ctx, 'select id, name from users where id = ?', 1)!
	assert summary.fullname == 'Taylor'
	assert db.rows(ctx, 'select id, name from users')![1].get('id')? == db.Value(i64(2))
}

fn test_null_into_plain_field_and_not_found_are_errors() {
	_, ctx := open_memory()
	db.exec(ctx, 'insert into users (name) values (?)', 'Jess')!
	assert select_error(ctx, 'select email from users').msg() == "db: the column email is NULL, which a string field can't hold; make the field optional (?string)"
	db.select_one[User](ctx, 'select * from users where id = ?', 99) or {
		assert db.is_not_found(err) && err.code() == 404
		return
	}
	assert false
}

fn test_lists_and_placeholder_checks() {
	_, ctx := open_memory()
	for name in ['a', 'b', 'c'] {
		db.exec(ctx, 'insert into users (name) values (?)', name)!
	}
	assert db.select[string](ctx, 'select name from users where name in (?) and id > ? order by id',
		db.in_list(['a', 'c']), 0)! == ['a', 'c']
	// a question mark in a quoted string isn't a placeholder
	assert db.select_one[string](ctx, "select 'why?' || name from users where id = ?", 1)! == 'why?a'
	assert select_error(ctx, 'select name from users where name in (?)', db.in_list([]string{})).msg().contains('empty list')
	assert exec_error(ctx, 'update users set name = ? where id = ?', 'x').msg() == 'db: the query has more ? placeholders than the 1 values bound'
	assert exec_error(ctx, 'update users set name = ?', 'x', 'y').msg() == 'db: 2 values were bound, but the query has only 1 ? placeholders'
}

fn test_prepare_numbers_placeholders_for_postgres() {
	stmt, bound := db.prepare(.postgres, "select * from t where a = ? and b in (?) and c = '?' and d ?? e and f = ?",
		[db.Value(1), db.in_list(['x', 'y']), true])!
	assert stmt == "select * from t where a = $1 and b in ($2, $3) and c = '?' and d ? e and f = $4"
	assert bound == [db.Value(i64(1)), 'x', 'y', true]
}

fn test_query_errors_classify_failures_and_hide_values() {
	_, ctx := open_memory()
	db.exec(ctx, 'insert into users (name, email) values (?, ?)', 'A', 'a@example.com')!
	dup := exec_error(ctx, 'insert into users (name, email) values (?, ?)', 'B', 'a@example.com')
	assert db.is_unique_violation(dup)
	assert db.failure_of(dup) == .unique_violation
	assert dup.msg().contains('insert into users') && !dup.msg().contains('a@example.com')
	assert db.failure_of(exec_error(ctx, 'insert into accounts (balance) values (?)', -5)) == .check_violation
	assert db.failure_of(exec_error(ctx, 'insert into users (email) values (?)', 'c@example.com')) == .not_null_violation
	assert select_error(ctx, 'select nope from users').msg().contains('no such column')
}

fn balance(ctx context.Context, id int) i64 {
	return db.select_one[i64](ctx, 'select balance from accounts where id = ?', id) or { -1 }
}

fn transfer(ctx context.Context, from int, to int, amount int) ! {
	db.transaction(ctx, fn [from, to, amount] (tx context.Context) ! {
		db.exec(tx, 'update accounts set balance = balance + ? where id = ?', amount, to)!
		db.exec(tx, 'update accounts set balance = balance - ? where id = ?', amount, from)!
	})!
}

// Closures capture copies, so tests record into a shared struct.
@[heap]
struct Log {
mut:
	lines []string
}

fn test_transactions_commit_roll_back_and_nest() {
	_, ctx := open_memory()
	db.exec(ctx, 'insert into accounts (balance) values (100), (50)')!
	transfer(ctx, 1, 2, 30)!
	assert balance(ctx, 1) == 70 && balance(ctx, 2) == 80

	// the check constraint fails the second update, so the first rolls back
	transfer(ctx, 1, 2, 500) or { assert db.failure_of(err) == .check_violation }
	assert balance(ctx, 1) == 70 && balance(ctx, 2) == 80

	// a failed inner transaction rolls back to its savepoint only
	mut ran := &Log{}
	db.transaction(ctx, fn [mut ran] (tx context.Context) ! {
		assert db.in_transaction(tx)
		db.exec(tx, 'update accounts set balance = 1 where id = 1')!
		db.after_commit(tx, fn [mut ran] (ctx context.Context) ! {
			// the work runs outside the transaction, which has ended
			assert !db.in_transaction(ctx)
			ran.lines << 'committed'
		})!
		transfer(tx, 1, 2, 500) or { ran.lines << 'inner failed' }
		db.exec(tx, 'update accounts set balance = balance + 1 where id = 2')!
		ran.lines << 'body done'
	})!
	assert ran.lines == ['inner failed', 'body done', 'committed']
	assert balance(ctx, 1) == 1 && balance(ctx, 2) == 81
	assert !db.in_transaction(ctx)

	// after_commit never runs for a rollback
	mut skipped := &Log{}
	db.transaction(ctx, fn [mut skipped] (tx context.Context) ! {
		db.after_commit(tx, fn [mut skipped] (_ context.Context) ! {
			skipped.lines << 'ran'
		})!
		return error('nope')
	}) or { assert err.msg() == 'nope' }
	assert skipped.lines == []
}

fn test_work_held_in_a_savepoint_that_rolls_back_is_discarded() {
	_, ctx := open_memory()
	mut log := &Log{}
	db.transaction(ctx, fn [mut log] (tx context.Context) ! {
		db.transaction(tx, fn [mut log] (inner context.Context) ! {
			db.after_commit(inner, fn [mut log] (_ context.Context) ! {
				log.lines << 'from the savepoint that rolled back'
			})!
			return error('undo the savepoint')
		}) or { log.lines << 'inner failed' }
		db.transaction(tx, fn [mut log] (inner context.Context) ! {
			db.after_commit(inner, fn [mut log] (_ context.Context) ! {
				log.lines << 'from the savepoint that was kept'
			})!
		})!
		// held until the outermost transaction commits, not the savepoint
		log.lines << 'savepoints done'
	})!
	assert log.lines == ['inner failed', 'savepoints done', 'from the savepoint that was kept']

	// outside a transaction, the work runs at once and its error comes back
	db.after_commit(ctx, fn (_ context.Context) ! {
		return error('ran at once')
	}) or { assert err.msg() == 'ran at once' }

	// when held work fails, the data is committed, and the work after it doesn't run
	mut after := &Log{}
	db.transaction(ctx, fn [mut after] (tx context.Context) ! {
		db.exec(tx, 'insert into accounts (balance) values (7)')!
		db.after_commit(tx, fn (_ context.Context) ! {
			return error('the receipt could not be sent')
		})!
		db.after_commit(tx, fn [mut after] (_ context.Context) ! {
			after.lines << 'second'
		})!
	})!
	assert after.lines == []
	assert db.select[i64](ctx, 'select count(*) from accounts where balance = 7')! == [i64(1)]
}

fn test_transaction_value_and_managing_a_transaction_yourself() {
	_, ctx := open_memory()
	id := db.transaction_value[i64](ctx, fn (tx context.Context) !i64 {
		return db.exec(tx, 'insert into accounts (balance) values (5)')!.last_insert_id
	})!
	assert id == 1
	db.transaction_value[i64](ctx, fn (tx context.Context) !i64 {
		db.exec(tx, 'insert into accounts (balance) values (6)')!
		return error('no value')
	}) or { assert err.msg() == 'no value' }
	assert db.select[i64](ctx, 'select count(*) from accounts')! == [i64(1)]

	mut tx := db.begin(ctx)!
	db.exec(tx.context(), 'insert into accounts (balance) values (10)')!
	mut savepoint := db.begin(tx.context())!
	db.exec(savepoint.context(), 'insert into accounts (balance) values (20)')!
	savepoint.rollback()!
	// a query on a savepoint that has ended fails, rather than run outside it
	db.exec(savepoint.context(), 'insert into accounts (balance) values (30)') or {
		assert err.msg().contains('the transaction has ended')
	}
	tx.commit()!
	// rolling back a committed transaction does nothing
	tx.rollback()!
	assert db.select[i64](ctx, 'select balance from accounts order by id')! == [i64(5), 10]
	tx.commit() or { assert err.msg().contains('the transaction has ended') }
}

fn test_a_savepoint_keeps_what_its_context_carries() {
	_, ctx := open_memory()
	db.transaction(ctx, fn (tx context.Context) ! {
		tagged := context.with_value(tx, 'tenant', context.Any('acme'))
		db.transaction(tagged, fn (inner context.Context) ! {
			tenant := inner.value('tenant') or { context.Any('') }
			assert tenant is string && (tenant as string) == 'acme'
			assert db.in_transaction(inner)
		})!
	})!
}

@[heap]
struct Attempts {
mut:
	count int
}

fn test_transaction_with_attempts_retries_lock_failures_only() {
	_, ctx := open_memory()
	mut attempts := &Attempts{}
	db.transaction_with_attempts(ctx, 3, fn [mut attempts] (tx context.Context) ! {
		attempts.count++
		db.exec(tx, 'insert into accounts (balance) values (1)')!
		if attempts.count < 3 {
			return db.QueryError{
				message: 'deadlock detected'
				failure: .deadlock
			}
		}
	})!
	assert attempts.count == 3
	// the two failed attempts rolled back
	assert db.select[i64](ctx, 'select count(*) from accounts')! == [i64(1)]

	mut once := &Attempts{}
	db.transaction_with_attempts(ctx, 3, fn [mut once] (tx context.Context) ! {
		once.count++
		return error('not a lock failure')
	}) or { assert err.msg() == 'not a lock failure' }
	assert once.count == 1

	mut exhausted := &Attempts{}
	db.transaction_with_attempts(ctx, 2, fn [mut exhausted] (tx context.Context) ! {
		exhausted.count++
		return db.QueryError{
			message: 'lock wait timeout'
			failure: .lock_timeout
		}
	}) or { assert db.failure_of(err) == .lock_timeout }
	assert exhausted.count == 2
}

fn test_a_query_outside_the_only_connection_times_out_instead_of_hanging() {
	d := db.open(
		drivers:         [sqlite.driver]
		connections:     {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
		acquire_timeout: 100 * time.millisecond
	)!
	mut bg := context.background()
	ctx := db.with_database(bg, d)
	db.transaction(ctx, fn (tx context.Context) ! {
		db.select_one[i64](db.outside(tx), 'select 1') or {
			assert db.failure_of(err) == .lock_timeout
			assert err.msg().contains('waiting for a free connection')
			return
		}
		assert false
	})!
}

fn test_configuration_problems() {
	assert db.check(
		drivers:     [sqlite.driver]
		connections: {
			'default':   db.Connection{
				url: 'postgres://postgres@127.0.0.1/laravel'
			}
			'reporting': db.Connection{
				url: 'nonsense'
			}
		}
	) == [
		'db: DATABASE_URL uses postgres:, which no driver handles; add the postgres.driver driver to drivers in bootstrap/app.v',
		'db: the "reporting" connection is set to "nonsense", which has no scheme such as postgres:// or sqlite:',
	]
	mut bg := context.background()
	db.select[string](bg, 'select 1') or {
		assert err.msg().contains('does not carry an application')
		return
	}
	assert false
}

struct Money {
	amount   i64
	currency string
}

struct Stamps {
	created_at ?time.Time
	updated_at ?time.Time
}

struct Prefs {
	theme string
}

struct Order {
	Stamps
	id       i64
	number   string  @[laravel.db.Column(name: 'order_number')]
	status   string  @[laravel.db.Default]
	total    Money   @[laravel.db.Embed]
	refunded Money   @[laravel.db.Embed(prefix: 'refund')]
	note     ?string
	paid     bool
	prefs    ?Prefs   @[laravel.db.JsonColumn]
	tags     []string @[laravel.db.JsonColumn]
	cache    string   @[laravel.db.Skip]
}

fn held(values db.Values, name string) db.Value {
	return values[name] or { db.null }
}

fn test_a_structs_columns_and_values() {
	names := db.columns_of[Order]().map(it.name)
	assert names == ['created_at', 'updated_at', 'id', 'order_number', 'status', 'total_amount',
		'total_currency', 'refund_amount', 'refund_currency', 'note', 'paid', 'prefs', 'tags']
	assert db.columns_of[Order]().filter(it.fallback).map(it.name) == ['status']
	assert db.columns_of[Order]().filter(it.name == 'refund_amount')[0].field == 'refunded.amount'

	at := time.new(year: 2026, month: 12, day: 4, hour: 9)
	values := db.values_of(Order{
		Stamps:   Stamps{
			created_at: at
		}
		id:       7
		number:   'A-1'
		total:    Money{1500, 'USD'}
		refunded: Money{500, 'USD'}
		paid:     true
		prefs:    Prefs{'dark'}
		tags:     ['a', 'b']
		cache:    'not a column'
	})
	assert values.len == 13
	assert db.same_value(held(values, 'id'), 7) && db.same_value(held(values, 'order_number'), 'A-1')
	assert db.same_value(held(values, 'total_amount'), 1500) && db.same_value(held(values, 'refund_currency'), 'USD')
	assert db.same_value(held(values, 'created_at'), at) && held(values, 'updated_at') is db.Null
	assert held(values, 'note') is db.Null && db.same_value(held(values, 'paid'), true)
	assert db.same_value(held(values, 'prefs'), db.json_text('{"theme":"dark"}'))
	assert db.same_value(held(values, 'tags'), db.json_text('["a","b"]'))
	assert db.is_zero(held(values, 'status')) && db.is_zero(held(values, 'updated_at')) && !db.is_zero(held(values, 'id'))
	assert db.same_value(i64(3), 3) && db.same_value(3, 3.0) && !db.same_value('3', 3) && !db.same_value(db.null, 0)
	assert db.is_zero(time.Time{}) && !db.is_zero(at) && !db.is_zero(time.unix(0))
}

// A struct of an application may have the name of a struct of this
// module (db.Order is a query's order): its rows still read as its own.
fn test_a_struct_named_like_one_of_the_modules_reads_its_rows() {
	_, ctx := open_memory()
	db.exec(ctx, 'create table orders (id integer primary key, order_number text, status text default \'new\', total_amount integer, total_currency text, refund_amount integer, refund_currency text, note text, paid integer, prefs text, tags text, created_at datetime, updated_at datetime)')!
	mut values := db.values_of(Order{
		number: 'A-1'
		total:  Money{1500, 'USD'}
		tags:   ['a']
	})
	values.delete('id')
	values.delete('status')
	id := db.table('orders').insert_get_id(ctx, values)!
	found := db.table('orders').find[Order](ctx, id)!
	assert found.id == id && found.number == 'A-1' && found.status == 'new'
	assert found.total == Money{1500, 'USD'} && found.refunded == Money{0, ''}
	assert found.tags == ['a'] && found.prefs == none && found.note == none
	all := db.table('orders').get[Order](ctx)!
	assert all.len == 1 && all[0].number == 'A-1'

	// merge sets the fields a row has columns for, and leaves the rest.
	mut held := Order{
		number: 'kept'
		note:   'kept too'
		cache:  'kept'
	}
	row := db.table('orders').select('id', 'total_amount', 'total_currency', 'tags').rows(ctx)![0]
	db.merge(mut held, row)!
	assert held.id == id && held.total == Money{1500, 'USD'} && held.tags == ['a']
	assert held.number == 'kept' && held.cache == 'kept' && held.note or { '' } == 'kept too'
}
