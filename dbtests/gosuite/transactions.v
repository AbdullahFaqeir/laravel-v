module gosuite

import context
import time
import laravel.db

// These are the Go port's db_test.go tests of transactions, times and raw
// statements. Its tests of Go's database/sql methods (prepared statements,
// QueryContext, result sets) have no counterpart here.

fn transaction_cases() []Case {
	return [
		Case{'transactions commit, roll back and nest as savepoints', transactions_nest},
		Case{'a query on an ended transaction says the work outlived it', ended_transaction},
		Case{'only the outermost transaction retries a deadlock', outermost_retries},
		Case{'to_sql writes each dialect', to_sql_dialects},
		Case{'times in any location round trip', times_round_trip},
		Case{'times compare with times that SQL wrote', times_compare_with_sql},
		Case{"chunking by id replaces the query's order", chunking_replaces_order},
		Case{'after_commit waits for the outermost commit', after_commit_waits},
		Case{'after_commit failures leave the transaction committed', after_commit_failures},
		Case{'after_commit on a committed copy runs when its savepoints are released', after_commit_committed_copy},
		Case{"a committed transaction doesn't retry when its after-commit work deadlocks", committed_doesnt_retry},
		Case{'raw queries spread lists and rows', raw_lists_and_rows},
		Case{'transaction_value returns its result or rolls back', transaction_value_result},
		Case{'unprepared runs multiple statements', unprepared_statements},
	]
}

fn rename_post(ctx context.Context, from string, to string) ! {
	db.table('dbtest_posts').where('title', '=', from).update(ctx, {
		'title': to
	})!
}

fn titles_now(ctx context.Context) ![]string {
	return db.table('dbtest_posts').order_by('id').pluck[string](ctx, 'title')
}

fn transactions_nest(ctx context.Context) ! {
	db.transaction(ctx, fn (tx context.Context) ! {
		rename_post(tx, 'Hello', 'Hi')!
		inner := failure(fn [tx] () ! {
			db.transaction(tx, fn (inner context.Context) ! {
				rename_post(inner, 'Draft', 'Gone')!
				return error('failed')
			})!
		})
		check(inner == 'failed', "the savepoint returned \"${inner}\", want its callback's error")!
	})!
	mut got := titles_now(ctx)!
	check(got == ['Hi', 'Popular', 'Draft'], 'after a committed transaction with a failed savepoint: ${got}')!

	message := failure(fn [ctx] () ! {
		db.transaction(ctx, fn (tx context.Context) ! {
			rename_post(tx, 'Hi', 'Rolled back')!
			return error('failed')
		})!
	})
	check(message == 'failed', "the transaction returned \"${message}\", want its callback's error itself")!
	got = titles_now(ctx)!
	check(got == ['Hi', 'Popular', 'Draft'], 'after a failed transaction: ${got}')!

	mut tx := db.begin(ctx)!
	rename_post(tx.context(), 'Hi', 'Begun')!
	tx.rollback()!
	check('Begun' !in titles_now(ctx)!, "rollback kept the transaction's write")!
}

struct Leaked {
mut:
	committed   context.Context = context.background()
	released    context.Context = context.background()
	rolled_back context.Context = context.background()
}

fn count_posts(ctx context.Context) string {
	db.table('dbtest_posts').count(ctx) or { return err.msg() }
	return ''
}

fn ended_transaction(ctx context.Context) ! {
	mut leaked := &Leaked{}
	db.transaction(ctx, fn [mut leaked] (tx context.Context) ! {
		leaked.committed = tx
		db.transaction(tx, fn [mut leaked] (inner context.Context) ! {
			leaked.released = inner
		})!
		message := count_posts(leaked.released)
		check(message.contains('the transaction has ended'), 'a query on a released savepoint returned "${message}", want that the transaction has ended')!
		db.table('dbtest_posts').count(tx)!
	})!
	db.transaction(ctx, fn [mut leaked] (tx context.Context) ! {
		leaked.rolled_back = tx
		return error('declined')
	}) or {}

	for name, gone in {
		'committed':   leaked.committed
		'rolled back': leaked.rolled_back
	} {
		message := count_posts(gone)
		check(message.contains('the transaction has ended'), 'a query on a ${name} transaction returned "${message}", want that the transaction has ended')!
		outside := count_posts(db.outside(gone))
		check(outside == '', 'a query outside a ${name} transaction returned "${outside}", want it to run on the connection')!
	}
}

struct Counter {
mut:
	n     int
	names []string
}

fn deadlock() IError {
	return db.QueryError{
		message: 'deadlock'
		stmt:    'update dbtest_posts set votes = 1'
		failure: .deadlock
	}
}

fn outermost_retries(ctx context.Context) ! {
	mut attempts := &Counter{}
	db.transaction_with_attempts(ctx, 3, fn [mut attempts] (tx context.Context) ! {
		attempts.n++
		return deadlock()
	}) or {
		check(db.failure_of(err) == .deadlock && attempts.n == 3, 'the transaction ran ${attempts.n} times and returned ${err.msg()}, want 3 runs and the deadlock')!
	}
	check(attempts.n == 3, 'the transaction ran ${attempts.n} times, want 3')!

	// MySQL rolls back the whole transaction on a deadlock, so a
	// savepoint that ran again would write outside any transaction.
	attempts.n = 0
	db.transaction(ctx, fn [mut attempts] (tx context.Context) ! {
		db.transaction_with_attempts(tx, 3, fn [mut attempts] (inner context.Context) ! {
			attempts.n++
			return deadlock()
		})!
	}) or {
		check(db.failure_of(err) == .deadlock, 'the savepoint returned ${err.msg()}, want the deadlock')!
	}
	check(attempts.n == 1, 'the savepoint ran ${attempts.n} times, want 1 run')!
}

fn to_sql_dialects(_ context.Context) ! {
	query := db.table('users as u').select('u.name').where('u.votes', '>', 100).where('u.email',
		'LIKE', '%@laravel.com').order_by('u.name').limit(10).offset(5).lock_for_update()
	wants := {
		'postgres': 'select "u"."name" from "users" as "u" where "u"."votes" > $1 and "u"."email" like $2 order by "u"."name" asc limit 10 offset 5 for update'
		'mysql':    'select `u`.`name` from `users` as `u` where `u`.`votes` > ? and `u`.`email` like ? order by `u`.`name` asc limit 10 offset 5 for update'
		'sqlite':   'select "u"."name" from "users" as "u" where "u"."votes" > ? and "u"."email" like ? order by "u"."name" asc limit 10 offset 5'
	}
	for dialect in [db.Dialect.postgres, .mysql, .sqlite] {
		statement, args := query.to_sql(dialect)!
		check(statement == wants[dialect.str()], '${dialect}:\ngot  ${statement}\nwant ${wants[dialect.str()]}')!
		check(args.len == 2 && args[0].i64_or(0) == 100 && args[1].string_or('') == '%@laravel.com',
			'${dialect} bound ${args}')!
	}
}

fn times_round_trip(ctx context.Context) ! {
	// V's times carry no location: a local time and the same moment in
	// UTC are the two forms a time has.
	utc := time.new(year: 2026, month: 11, day: 10, hour: 15)
	local := utc.utc_to_local()
	draft := db.table('dbtest_posts').where('title', '=', 'Draft')
	for value in [utc, local] {
		draft.update(ctx, {
			'published_at': value
		})!
		stored := draft.value[time.Time](ctx, 'published_at')!
		check(stored.unix() == utc.unix(), 'a ${if value.is_local { 'local' } else { 'UTC' }} time stored ${stored}, want ${utc}')!
		// SQLite compares times as text, so every time must be written
		// in one location.
		within := draft.where_between('published_at', value.add(-time.minute), value.add(time.minute)).exists(ctx)!
		check(within, "a time isn't between a minute before and after it")!
	}
}

fn times_compare_with_sql(ctx context.Context) ! {
	// Hand-written SQL and a column's CURRENT_TIMESTAMP default write a
	// time without a zone.
	db.exec(ctx, "update dbtest_posts set published_at = '2026-11-10 15:00:00' where title = 'Draft'")!
	at := time.new(year: 2026, month: 11, day: 10, hour: 15)
	posts := db.table('dbtest_posts')
	equal := posts.where('published_at', '=', at).pluck[string](ctx, 'title')!
	before := posts.where('published_at', '<', at).where('title', '=', 'Draft').pluck[string](ctx,
		'title')!
	check(equal == ['Draft'] && before.len == 0, 'published_at = ${at} matched ${equal} and < matched ${before}, want [Draft] and none')!
}

fn chunking_replaces_order(ctx context.Context) ! {
	mut found := []string{}
	mut pages := db.table('dbtest_posts').order_by_desc('id').chunk_by_id[Post](ctx, 2, 'id')
	for {
		page := pages.next()!
		if page.len == 0 {
			break
		}
		for post in page {
			found << post.title
		}
	}
	check(found == ['Hello', 'Popular', 'Draft'], 'titles are ${found}')!
}

fn after_commit_waits(ctx context.Context) ! {
	mut ran := &Counter{}
	db.after_commit(ctx, fn [mut ran] (_ context.Context) ! {
		ran.names << 'outside'
	})!
	outside := failure(fn [ctx] () ! {
		db.after_commit(ctx, fn (_ context.Context) ! {
			return error('failed')
		})!
	})
	check(outside == 'failed', "outside a transaction, after_commit returned \"${outside}\", want the work's error")!

	db.transaction(ctx, fn [mut ran] (tx context.Context) ! {
		db.after_commit(tx, fn [mut ran] (_ context.Context) ! {
			ran.names << 'outer'
		})!
		db.transaction(tx, fn [mut ran] (inner context.Context) ! {
			db.after_commit(inner, fn [mut ran] (_ context.Context) ! {
				ran.names << 'released savepoint'
			})!
		})!
		db.transaction(tx, fn [mut ran] (inner context.Context) ! {
			db.after_commit(inner, fn [mut ran] (_ context.Context) ! {
				ran.names << 'rolled-back savepoint'
			})!
			return error('failed')
		}) or {}
		check(ran.names.len == 1, 'before the commit, ran ${ran.names}')!
		db.after_commit(tx, fn [mut ran] (_ context.Context) ! {
			ran.names << 'after the savepoints'
		})!
	})!
	db.transaction(ctx, fn [mut ran] (tx context.Context) ! {
		db.after_commit(tx, fn [mut ran] (_ context.Context) ! {
			ran.names << 'rolled-back transaction'
		})!
		return error('failed')
	}) or {}
	check(ran.names == ['outside', 'outer', 'released savepoint', 'after the savepoints'],
		'ran ${ran.names}')!

	mut tx := db.begin(ctx)!
	tx.rollback()!
	if _ := db.after_commit(tx.context(), fn (_ context.Context) ! {}) {
		return error('after_commit on a rolled-back transaction succeeded, want an error')
	}
}

fn after_commit_failures(ctx context.Context) ! {
	mut later := &Counter{}
	db.transaction(ctx, fn [mut later] (tx context.Context) ! {
		db.table('dbtest_posts').where('title', '=', 'Hello').update(tx, {
			'title': 'Committed'
		})!
		db.after_commit(tx, fn (_ context.Context) ! {
			return error('the email failed')
		})!
		db.after_commit(tx, fn [mut later] (_ context.Context) ! {
			later.n++
		})!
	}) or {
		return error('the transaction returned ${err.msg()}, want no error, since its data is committed')
	}
	check(later.n == 0, 'the work after the failure ran, want it skipped')!
	count := db.table('dbtest_posts').where('title', '=', 'Committed').count(ctx)!
	check(count == 1, "found ${count} committed posts, want the transaction's write kept")!
}

fn after_commit_committed_copy(ctx context.Context) ! {
	mut tx := db.begin(ctx)!
	defer {
		tx.rollback() or {}
	}
	tx.as_committed()
	mut ran := &Counter{}
	db.after_commit(tx.context(), fn [mut ran] (_ context.Context) ! {
		ran.n++
	})!
	check(ran.n == 1, 'after_commit on the copy ran ${ran.n} times, want once at once')!
	db.transaction(tx.context(), fn [mut ran] (inner context.Context) ! {
		db.after_commit(inner, fn [mut ran] (_ context.Context) ! {
			ran.n++
		})!
		check(ran.n == 1, 'in the savepoint, the work ran before its release')!
	})!
	check(ran.n == 2, 'after the savepoint, ran ${ran.n} times, want the work run at its release')!
}

fn committed_doesnt_retry(ctx context.Context) ! {
	mut attempts := &Counter{}
	db.transaction_with_attempts(ctx, 3, fn [mut attempts] (tx context.Context) ! {
		attempts.n++
		db.after_commit(tx, fn (_ context.Context) ! {
			return deadlock()
		})!
	}) or { return error('the transaction returned ${err.msg()}, want no error') }
	check(attempts.n == 1, 'the transaction ran ${attempts.n} times, want 1 run')!
}

fn raw_lists_and_rows(ctx context.Context) ! {
	mut got := db.select[string](ctx, 'select title from dbtest_posts where title in (?) and votes > ? order by id',
		db.in_list(['Hello', 'Draft', 'Missing']), 10)!
	check(got == ['Hello', 'Draft'], 'in_list read ${got}, want Hello and Draft')!

	empty := failure(fn [ctx] () ! {
		db.select[string](ctx, 'select title from dbtest_posts where title in (?)', db.in_list([]string{}))!
	})
	check(empty.contains('empty'), 'an empty in_list returned "${empty}", want an error that says it\'s empty')!

	users := [
		{
			'name':          db.Value('Jess')
			'email_address': db.Value('jess@laravel.com')
		},
		{
			'name':          db.Value('James')
			'email_address': db.Value('james@laravel.com')
		},
	]
	result := db.exec(ctx, 'insert into dbtest_users (name, email) values ?', db.tuples(users,
		'name', 'email_address')!)!
	check(result.rows_affected == 2, 'tuples inserted ${result.rows_affected}, want 2')!
	db.exec(ctx, 'insert into dbtest_users (email, name) values ?', db.tuples([
		{
			'name':  db.Value('Nuno')
			'email': db.Value('nuno@laravel.com')
		},
	], 'email', 'name')!)!
	got = db.select[string](ctx, 'select name from dbtest_users where email like ? order by id',
		'%@laravel.com')!
	check(got == ['Taylor', 'Jess', 'James', 'Nuno'], 'names are ${got}')!
	if _ := db.tuples(users, 'nickname') {
		return error('tuples with a missing column succeeded, want an error that names it')
	} else {
		check(err.msg().contains('nickname'), 'tuples with a missing column returned ${err.msg()}, want an error that names it')!
	}

	count := db.select_one[i64](ctx, "select count(*) from dbtest_posts where title <> '?' and votes > ?",
		db.raw('? * 2', 10))!
	check(count == 2, 'a raw argument counted ${count}, want 2 posts over 20 votes')!

	built := db.table('dbtest_posts').where_raw('title in (?)', db.in_list(['Hello', 'Popular'])).order_by('id').pluck[string](ctx,
		'title')!
	check(built.len == 2, 'where_raw with in_list read ${built}, want Hello and Popular')!
}

fn transaction_value_result(ctx context.Context) ! {
	id := db.transaction_value[i64](ctx, fn (tx context.Context) !i64 {
		return db.table('dbtest_users').insert_get_id(tx, {
			'name':  'Value'
			'email': 'value@example.com'
		})
	})!
	check(id > 0 && db.table('dbtest_users').where('id', '=', id).exists(ctx)!, "transaction_value didn't commit the row it returned")!

	if _ := db.transaction_value[i64](ctx, fn (tx context.Context) !i64 {
		db.table('dbtest_users').insert(tx, {
			'name':  'Undone'
			'email': 'undone@example.com'
		})!
		return error('declined')
	})
	{
		return error('a failed transaction_value returned a value')
	}
	check(!db.table('dbtest_users').where('name', '=', 'Undone').exists(ctx)!, 'a failed transaction_value kept its write')!
}

fn unprepared_statements(ctx context.Context) ! {
	db.unprepared(ctx, "update dbtest_posts set votes = votes + 1 where title = 'Hello'; update dbtest_posts set votes = votes + 1 where title = 'Hello'")!
	votes := db.table('dbtest_posts').where('title', '=', 'Hello').value[i64](ctx, 'votes')!
	check(votes == 14, 'after two statements, Hello has ${votes} votes, want 14')!
}
