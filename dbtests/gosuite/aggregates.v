module gosuite

import context
import math
import laravel.db
import laravel.schema

fn aggregate_cases() []Case {
	return [
		Case{'aggregates of a subquery name columns with a table', aggregates_of_subqueries},
		Case{'pluck and value read one column of a union', pluck_and_value_of_a_union},
		Case{'upsert_set computes values from the incoming and current row', upsert_set},
		Case{'increment takes integers, floats and decimals', increment},
		Case{'a raw cursor yields rows until the loop stops', raw_cursor},
		Case{'order_by_sub sorts by a subquery value', order_by_sub},
		Case{'where comparison shorthands', where_shorthands},
		Case{'locked aggregates lock the rows they read', locked_aggregates},
		Case{'locked aggregates keep the lock on derived queries', locked_derived_aggregates},
	]
}

fn aggregates_of_subqueries(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	joined := posts.join('dbtest_users', 'dbtest_users.id', '=', 'dbtest_posts.user_id')
	aliased := db.table('dbtest_posts as p')

	mut got := posts.order_by('dbtest_posts.id').limit(2).sum[i64](ctx, 'dbtest_posts.votes')!
	check(got == 111, 'limited = ${got}, want 111')!
	// Both tables have an id, which MySQL refuses twice in a subquery.
	got = joined.order_by('dbtest_posts.id').limit(2).sum[i64](ctx, 'dbtest_posts.votes')!
	check(got == 111, 'limited join = ${got}, want 111')!
	got = joined.order_by('dbtest_posts.id').offset(1).max[i64](ctx, 'dbtest_posts.votes')!
	check(got == 500, 'offset join max = ${got}, want 500')!
	got = posts.select('dbtest_posts.title', 'dbtest_posts.votes').distinct().sum[i64](ctx,
		'dbtest_posts.votes')!
	check(got == 611, 'distinct select = ${got}, want 611')!
	got = posts.select('dbtest_posts.user_id').select_raw('sum(votes) as votes').group_by('dbtest_posts.user_id').sum[i64](ctx,
		'dbtest_posts.votes')!
	check(got == 611, 'grouped = ${got}, want 611')!
	united := posts.select('dbtest_posts.votes').where('votes', '<', 50).union(aliased.select('p.votes').where('p.votes',
		'>', 400))
	got = united.sum[i64](ctx, 'dbtest_posts.votes')!
	check(got == 512, "union, the first query's table = ${got}, want 512")!
	got = united.max[i64](ctx, 'p.votes')!
	check(got == 500, "union, the second query's table = ${got}, want 500")!
	got = joined.select('dbtest_posts.votes').where('votes', '<', 50).union(posts.select('votes').where('votes',
		'>', 400)).min[i64](ctx, 'dbtest_posts.votes')!
	check(got == 12, 'union, a joined table = ${got}, want 12')!

	n := joined.order_by('dbtest_posts.id').limit(2).count_distinct(ctx, 'dbtest_posts.user_id')!
	check(n == 1, 'CountDistinct of a limited join = ${n}, want 1')!
	avg := posts.where('votes', '>', 1000).limit(1).avg[db.Value](ctx, 'dbtest_posts.votes')!
	check(avg.is_null(), 'Avg of no rows = ${avg}, want NULL')!
}

fn pluck_and_value_of_a_union(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	united := posts.where('votes', '<', 50).union(posts.where('votes', '>', 400))

	mut got := united.order_by('dbtest_posts.votes').pluck[string](ctx, 'dbtest_posts.title')!
	check(got == ['Hello', 'Draft'], 'qualified order read ${got}')!
	got = united.order_by_desc('dbtest_posts.votes').limit(1).pluck[string](ctx, 'dbtest_posts.title')!
	check(got == ['Draft'], 'limit read ${got}')!
	got = united.order_by('votes').offset(1).limit(5).pluck[string](ctx, 'dbtest_posts.title')!
	check(got == ['Draft'], 'offset read ${got}')!
	got = united.order_by_raw('case when title = ? then 0 else 1 end', 'Draft').pluck[string](ctx,
		'dbtest_posts.title')!
	check(got == ['Draft', 'Hello'], 'raw order binds after the union: read ${got}')!

	title := united.order_by_desc('dbtest_posts.votes').value[string](ctx, 'title')!
	check(title == 'Draft', 'Value of a union = ${title}, want Draft')!
	if _ := posts.where('votes', '<', 0).union(posts.where('votes', '>', 1000)).value[string](ctx,
		'title')
	{
		return error('Value of an empty union read a value, want no rows')
	} else {
		check(db.is_not_found(err), 'Value of an empty union: ${err.msg()}, want no rows')!
	}
}

struct ViewRow {
	path  string
	views i64
}

fn upsert_set(ctx context.Context) ! {
	create(ctx, 'dbtest_page_views', fn (mut table schema.Blueprint) {
		table.id()
		table.string('path').unique()
		table.integer('views')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_page_views') or {}
	}
	views := db.table('dbtest_page_views')
	for visit in [ViewRow{'/', 1}, ViewRow{'/', 2}, ViewRow{'/about', 5}, ViewRow{'/', 4}] {
		views.upsert_set(ctx, [
			{
				'path':  visit.path
				'views': visit.views
			},
		], ['path'], {
			'views': db.raw('dbtest_page_views.views + ?', db.excluded('views'))
		})!
	}
	got := views.select('path', 'views').order_by('path').get[ViewRow](ctx)!
	check(got == [ViewRow{'/', 7}, ViewRow{'/about', 5}], 'views are ${got}')!

	views.upsert_set(ctx, [
		{
			'path':  '/'
			'views': 100
		},
	], ['path'], db.Values(map[string]db.Value{}))!
	root := views.where('path', '=', '/').value[i64](ctx, 'views')!
	check(root == 7, 'an empty set changed / to ${root}, want it left at 7')!

	message := failure(fn [ctx, views] () ! {
		views.where('path', '=', db.excluded('path')).count(ctx)!
	})
	check(message.contains('only for upsert_set'), 'Excluded outside an upsert failed with `${message}`, want an error naming upsert_set')!
}

struct AccountRow {
	balance f64
	score   f64
	logins  i64
}

fn increment(ctx context.Context) ! {
	create(ctx, 'dbtest_accounts', fn (mut table schema.Blueprint) {
		table.id()
		table.decimal('balance', 12, 2)
		table.double('score')
		table.integer('logins')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_accounts') or {}
	}
	accounts := db.table('dbtest_accounts')
	// V has no decimal type, so a decimal is given as text, which keeps
	// every digit on its way to the database.
	accounts.insert(ctx, {
		'balance': '10.10'
		'score':   1.5
		'logins':  0
	})!
	accounts.increment(ctx, 'balance', '0.25')!
	accounts.decrement(ctx, 'balance', '5.05')!
	accounts.increment(ctx, 'score', 0.25)!
	accounts.increment(ctx, 'logins', 3)!

	got := accounts.select('balance', 'score', 'logins').first[AccountRow](ctx)!
	check(math.abs(got.balance - 5.30) < 0.000001 && got.score == 1.75 && got.logins == 3,
		'read ${got}, want 5.30, 1.75, 3')!
	if db.dialect_of(ctx)! != .sqlite {
		// A decimal column gives its digits back as text. SQLite has no
		// decimals, and keeps the number as a float.
		balance := accounts.value[string](ctx, 'balance')!
		check(balance == '5.30', 'the balance reads ${balance}, want 5.30')!
	}
}

fn raw_cursor(ctx context.Context) ! {
	mut seen := []string{}
	mut posts := db.cursor[Post](ctx, 'select * from dbtest_posts where votes > ? order by votes desc',
		10)!
	for posts.next()! {
		seen << posts.row.title
		if seen.len == 2 {
			break
		}
	}
	posts.close()
	check(seen == ['Draft', 'Popular'], 'the cursor yielded ${seen}, want Draft then Popular')!

	// The break released the connection, so the query after it runs.
	db.table('dbtest_posts').count(ctx)!
	if _ := db.cursor[string](ctx, 'select title from dbtest_posts where id in (?)', db.in_list([]int{})) {
		return error('an empty list yielded rows, want an error')
	} else {
		check(err.msg().contains('empty list'), 'an empty list yielded `${err.msg()}`, want the error that names it')!
	}
}

fn order_by_sub(ctx context.Context) ! {
	abigail(ctx)!
	jess := insert(ctx, 'dbtest_users', {
		'name':  'Jess'
		'email': 'jess@laravel.com'
	})!
	insert(ctx, 'dbtest_posts', {
		'user_id': jess
		'title':   'Viral'
		'votes':   1000
	})!

	most_votes := db.table('dbtest_posts').select_raw('max(votes)').where_column('dbtest_posts.user_id',
		'=', 'dbtest_users.id')
	users := db.table('dbtest_users')
	desc := users.order_by_sub_desc(most_votes).order_by('name').pluck[string](ctx, 'name')!
	asc := users.where_not_null('id').order_by_sub(most_votes.where('votes', '>', 0)).limit(2).pluck[string](ctx,
		'name')!
	// NULL sorts first ascending on SQLite and MySQL, and last on
	// PostgreSQL, so compare the users who have posts.
	i := desc.index('Jess')
	j := desc.index('Taylor')
	check(i >= 0 && j >= 0 && i < j, 'descending by most votes read ${desc}, want Jess before Taylor')!
	check(asc.len == 2, 'ascending with a limit read ${asc}, want 2 names')!
}

fn where_shorthands(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	same(ctx, posts.where_eq('votes', 12), ['Hello'], 'WhereEq')!
	same(ctx, posts.where_ne('votes', 12).order_by('votes'), ['Popular', 'Draft'], 'WhereNe')!
	same(ctx, posts.where_gt('votes', 99), ['Draft'], 'WhereGt')!
	same(ctx, posts.where_ge('votes', 99).order_by('votes'), ['Popular', 'Draft'], 'WhereGe')!
	same(ctx, posts.where_lt('votes', 99), ['Hello'], 'WhereLt')!
	same(ctx, posts.where_le('votes', 99).order_by('votes'), ['Hello', 'Popular'], 'WhereLe')!
	same(ctx, posts.where_eq('votes', 12).or_where_eq('votes', 500).order_by('votes'),
		['Hello', 'Draft'], 'OrWhereEq')!
	same(ctx, posts.where_lt('votes', 20).or_where_gt('votes', 200).order_by('votes'),
		['Hello', 'Draft'], 'OrWhereGt')!
	same(ctx, posts.where_le('votes', 12).or_where_ge('votes', 500).order_by('votes'),
		['Hello', 'Draft'], 'OrWhereGe')!
	same(ctx, posts.where_eq('votes', 500).or_where_lt('votes', 20).order_by('votes'),
		['Hello', 'Draft'], 'OrWhereLt')!
	same(ctx, posts.where_eq('votes', 500).or_where_le('votes', 12).order_by('votes'),
		['Hello', 'Draft'], 'OrWhereLe')!
	same(ctx, posts.where_eq('votes', 12).or_where_ne('title', 'Popular').order_by('votes'),
		['Hello', 'Draft'], 'OrWhereNe')!
}

fn published_posts() db.Query {
	return db.table('dbtest_posts').where_not_null('published_at')
}

// assert_locked checks that another transaction can't lock the published
// posts without waiting.
fn assert_locked(ctx context.Context, label string) ! {
	if db.dialect_of(ctx)! == .sqlite {
		return
	}
	mut other := db.begin(ctx)!
	defer {
		other.rollback() or {}
	}
	if _ := published_posts().lock_for_update().no_wait().count(other.context()) {
		return error('${label}: a competing no_wait count ran, want a lock timeout')
	} else {
		check(db.failure_of(err) == .lock_timeout, '${label}: a competing no_wait count returned ${err.msg()}, want a lock timeout')!
	}
}

fn locked_aggregates(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	// Each aggregate runs in its own transaction so its lock is tested on its own.
	mut tx := db.begin(ctx)!
	count := published_posts().lock_for_update().count(tx.context()) or {
		tx.rollback()!
		return err
	}
	check(count == 2, 'LockForUpdate Count = ${count}, want 2')!
	assert_locked(ctx, 'Count') or {
		tx.rollback()!
		return err
	}
	tx.rollback()!

	tx = db.begin(ctx)!
	max_votes := published_posts().lock_for_update().max[i64](tx.context(), 'votes') or {
		tx.rollback()!
		return err
	}
	check(max_votes == 99, 'LockForUpdate Max = ${max_votes}, want 99')!
	assert_locked(ctx, 'Max') or {
		tx.rollback()!
		return err
	}
	tx.rollback()!

	tx = db.begin(ctx)!
	distinct_votes := published_posts().lock_for_update().count_distinct(tx.context(),
		'votes') or {
		tx.rollback()!
		return err
	}
	check(distinct_votes == 2, 'LockForUpdate CountDistinct = ${distinct_votes}, want 2')!
	assert_locked(ctx, 'CountDistinct') or {
		tx.rollback()!
		return err
	}
	tx.rollback()!

	tx = db.begin(ctx)!
	sum_votes := published_posts().shared_lock().sum[i64](tx.context(), 'votes') or {
		tx.rollback()!
		return err
	}
	check(sum_votes == 111, 'SharedLock Sum = ${sum_votes}, want 111')!
	if dialect != .sqlite {
		mut other := db.begin(ctx)!
		// A shared lock allows another shared lock without waiting.
		shared := published_posts().shared_lock().count(other.context()) or {
			other.rollback()!
			tx.rollback()!
			return err
		}
		check(shared == 2, 'competing SharedLock Count = ${shared}, want 2')!
		mut failed := db.Failure.other
		published_posts().lock_for_update().no_wait().count(other.context()) or {
			failed = db.failure_of(err)
		}
		other.rollback()!
		if failed != .lock_timeout {
			tx.rollback()!
			return error('SharedLock Sum: a competing LockForUpdate returned ${failed}, want a lock timeout')
		}
	}
	tx.rollback()!

	// Prior Select projections must not change what a plain locked aggregate reads.
	tx = db.begin(ctx)!
	defer {
		tx.rollback() or {}
	}
	mut top := published_posts().select('id').lock_for_update().max[i64](tx.context(),
		'votes')!
	check(top == 99, 'Select(id) LockForUpdate Max = ${top}, want 99')!
	top = published_posts().select('id as votes').lock_for_update().max[i64](tx.context(),
		'votes')!
	check(top == 99, 'Select(id as votes) LockForUpdate Max = ${top}, want 99')!
	total := published_posts().select_raw('sum(votes) as total').lock_for_update().count(tx.context())!
	check(total == 2, 'SelectRaw(sum) LockForUpdate Count = ${total}, want 2')!
}

fn grouped_locked() db.Query {
	return db.table('dbtest_posts').group_by('user_id').lock_for_update()
}

fn distinct_locked() db.Query {
	return db.table('dbtest_posts').select('user_id').distinct().shared_lock()
}

fn having_locked() db.Query {
	return db.table('dbtest_posts').select_raw('sum(votes) as total').having('sum(votes)',
		'>', 100).lock_for_update()
}

// row_is_locked reports whether another transaction fails to lock a post
// without waiting.
fn row_is_locked(ctx context.Context, id int) !bool {
	mut other := db.begin(ctx)!
	defer {
		other.rollback() or {}
	}
	db.table('dbtest_posts').where_eq('id', id).lock_for_update().no_wait().count(other.context()) or {
		if db.failure_of(err) == .lock_timeout {
			return true
		}
		return err
	}
	return false
}

fn locked_derived_aggregates(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	// A limited locked count locks only the limited rows.
	mut tx := db.begin(ctx)!
	count := db.table('dbtest_posts').order_by('id').limit(2).lock_for_update().count(tx.context()) or {
		tx.rollback()!
		return err
	}
	mut problem := ''
	if count != 2 {
		problem = 'limited LockForUpdate Count = ${count}, want 2'
	} else if dialect != .sqlite {
		third := row_is_locked(ctx, 3) or {
			tx.rollback()!
			return err
		}
		first := row_is_locked(ctx, 1) or {
			tx.rollback()!
			return err
		}
		if third {
			problem = 'row 3, past the limit, is locked'
		} else if !first {
			problem = 'row 1 should be locked by the limited Count'
		}
	}
	tx.rollback()!
	check(problem == '', problem)!

	queries := {
		'grouped':  grouped_locked()
		'distinct': distinct_locked()
		'having':   having_locked()
	}
	for name, query in queries {
		if dialect == .postgres {
			// PostgreSQL rejects row locks with GROUP BY, DISTINCT, and HAVING, just as on Get.
			if _ := query.count(ctx) {
				return error('${name} locked Count succeeded on PostgreSQL, want an error')
			}
			continue
		}
		tx = db.begin(ctx)!
		got := query.count(tx.context()) or {
			tx.rollback()!
			return error('${name} locked Count: ${err.msg()}')
		}
		// MariaDB reads the distinct user ids from the index that the
		// reference to dbtest_users creates, and a shared lock taken
		// through an index doesn't lock the row itself, so the probe
		// below would find row 1 free. MySQL ignores a reference written
		// in a column's definition, has no such index, and locks the rows.
		through_index := dialect == .mariadb && name == 'distinct'
		if got != 1 {
			problem = '${name} locked Count = ${got}, want 1'
		} else if dialect != .sqlite && !through_index {
			locked := row_is_locked(ctx, 1) or {
				tx.rollback()!
				return err
			}
			if !locked {
				problem = '${name} locked Count did not lock row 1'
			}
		}
		tx.rollback()!
		check(problem == '', problem)!
	}

	// Union queries can't lock rows on any dialect, including SQLite.
	a := db.table('dbtest_posts').select('id').where_lt('votes', 50)
	b := db.table('dbtest_posts').select('id').where_gt('votes', 100)
	if _ := a.union(b).lock_for_update().count(ctx) {
		return error('a locked union Count ran, want the union lock error')
	} else {
		check(err.msg().contains("can't lock its rows"), 'a locked union Count returned ${err.msg()}, want the union lock error')!
	}
}
