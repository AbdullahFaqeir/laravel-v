module gosuite

import context
import time
import laravel.db
import laravel.str

fn concurrency_cases() []Case {
	return [
		Case{"a canceled savepoint doesn't commit its writes", canceled_savepoint},
		Case{'concurrent work in a transaction takes turns', concurrent_turns},
		Case{'work that would wait for itself in a transaction fails', would_wait_for_itself},
		Case{'a stream reads NULL columns', stream_reads_nulls},
		Case{'select_sets reads each result set', sets_of_a_procedure},
		Case{'prepared statements take turns in a transaction', prepared_turns},
		Case{'raw queries and streams take turns in a transaction', raw_turns},
	]
}

fn canceled_savepoint(ctx context.Context) ! {
	for callback_fails in [true, false] {
		db.transaction(ctx, fn [callback_fails] (outer context.Context) ! {
			mut parent := outer
			child, cancel := context.with_cancel(mut parent)
			defer {
				cancel()
			}
			db.transaction(child, fn [callback_fails, cancel] (inner context.Context) ! {
				db.table('dbtest_users').insert(inner, {
					'name':  'Transient'
					'email': 'transient@example.com'
				})!
				cancel()
				if callback_fails {
					mut c := inner
					return c.err()
				}
			}) or {
				if !db.is_canceled(err) {
					return error('the nested transaction returned ${err.msg()}, want the cancellation')
				}
				return
			}
			return error('the nested transaction succeeded, want the cancellation')
		})!
		n := db.table('dbtest_users').count(ctx)!
		check(n == 1, 'after a canceled savepoint, callback_fails=${callback_fails}: users = ${n}, want the original user only')!
	}

	// When another thread still holds the savepoint's level as its context
	// cancels, the rollback waits for it, rolls the savepoint back, and
	// lets the outer transaction go on.
	db.transaction(ctx, fn (outer context.Context) ! {
		mut parent := outer
		child, cancel := context.with_cancel(mut parent)
		defer {
			cancel()
		}
		done := chan bool{cap: 1}
		db.transaction(child, fn [cancel, done] (inner context.Context) ! {
			db.table('dbtest_users').insert(inner, {
				'name':  'Transient'
				'email': 'transient@example.com'
			})!
			held := chan bool{cap: 1}
			spawn fn [inner, held, done] () {
				defer {
					done <- true
				}
				mut users := db.table('dbtest_users').select('name').cursor[string](db.concurrent(db.without_cancel(inner))) or {
					return
				}
				if users.next() or { false } {
					held <- true
					mut c := inner
					w := c.done()
					_ := <-w
					time.sleep(20 * time.millisecond)
				}
				users.close()
			}()
			_ := <-held
			cancel()
			mut c := inner
			return c.err()
		}) or {
			_ := <-done
			if !db.is_canceled(err) {
				return error('the nested transaction returned ${err.msg()}, want the cancellation')
			}
			n := db.table('dbtest_users').count(outer) or {
				return error('a query of the outer transaction after the canceled savepoint failed: ${err.msg()}')
			}
			if n != 1 {
				return error('the outer transaction sees ${n} users after the canceled savepoint, want 1')
			}
			return
		}
		return error('the nested transaction succeeded, want the cancellation')
	})!
}

fn concurrent_turns(ctx context.Context) ! {
	db.transaction(ctx, fn (tx context.Context) ! {
		errs := chan string{cap: 16}
		mut threads := []thread{}
		for i in 0 .. 8 {
			threads << spawn fn [tx, i, errs] () {
				work := db.concurrent(tx)
				for _ in 0 .. 5 {
					posts := db.table('dbtest_posts').order_by('id').get[Post](work) or {
						errs <- err.msg()
						return
					}
					db.table('dbtest_posts').where('id', '=', posts[i % 3].id).increment(work,
						'votes', 1) or {
						errs <- err.msg()
						return
					}
					db.transaction(work, fn [i] (nested context.Context) ! {
						db.table('dbtest_users').insert_get_id(nested, {
							'name':  'Nested'
							'email': str.uuid()
						})!
						if i % 2 == 0 {
							return error('roll back')
						}
					}) or {
						if err.msg() != 'roll back' {
							errs <- err.msg()
							return
						}
					}
				}
			}()
		}
		threads.wait()
		errs.close()
		for {
			problem := <-errs or { break }
			return error(problem)
		}
	})!
	votes := db.table('dbtest_posts').sum[i64](ctx, 'votes')!
	check(votes == 611 + 40, 'the posts have ${votes} votes, want each of the 40 increments')!
	nested := db.table('dbtest_users').where('name', '=', 'Nested').count(ctx)!
	check(nested == 20, '${nested} nested inserts committed, want the 20 whose savepoints were released')!
}

fn would_wait_for_itself(ctx context.Context) ! {
	db.transaction(ctx, fn (outer context.Context) ! {
		db.transaction(outer, fn [outer] (_ context.Context) ! {
			db.table('dbtest_posts').count(outer)!
		}) or {
			if err.msg() != db.error_savepoint_open {
				return error('a query with the outer context inside a nested transaction returned ${err.msg()}, want error_savepoint_open')
			}
		}
		mut posts := db.cursor[Post](outer, 'select * from dbtest_posts')!
		if posts.next()! {
			if _ := db.table('dbtest_posts').count(outer) {
				return error('a query inside a cursor loop succeeded, want error_cursor_open')
			} else {
				check(err.msg() == db.error_cursor_open, 'a query inside a cursor loop returned ${err.msg()}, want error_cursor_open')!
			}
		}
		posts.close()
		db.table('dbtest_posts').count(outer)!
	})!
}

fn read_bodies(ctx context.Context) ![]db.Value {
	mut rows := db.stream(ctx, 'select body from dbtest_posts order by id')!
	defer {
		rows.close()
	}
	mut bodies := []db.Value{}
	for rows.next()! {
		bodies << rows.row().values[0]
	}
	return bodies
}

fn stream_reads_nulls(ctx context.Context) ! {
	bodies := read_bodies(ctx)!
	check(bodies.len == 3 && bodies.all(it is db.Null), 'the stream read ${bodies}, want three NULL bodies')!
	inside := db.transaction_value[[]db.Value](ctx, fn (tx context.Context) ![]db.Value {
		return read_bodies(tx)
	})!
	check(inside.len == 3 && inside.all(it is db.Null), 'the stream in a transaction read ${inside}, want three NULL bodies')!
}

fn sets_of_a_procedure(ctx context.Context) ! {
	if db.dialect_of(ctx)! !in [.mysql, .mariadb] {
		// Only MySQL's procedures return several result sets.
		return
	}
	for statement in ['drop procedure if exists dbtest_summary',
		'create procedure dbtest_summary(in minimum int) begin select name from dbtest_users; select title from dbtest_posts where votes > minimum order by id; end'] {
		db.exec(ctx, statement)!
	}
	sets := db.select_sets(ctx, 'call dbtest_summary(?)', 50)!
	first := sets.read[string](0)!
	check(first == ['Taylor'], 'the first set is ${first}, want [Taylor]')!
	popular := sets.read[string](1)!
	check(popular == ['Popular', 'Draft'], 'the second set is ${popular}, want [Popular, Draft]')!
	one := db.select_sets(ctx, 'select name from dbtest_users')!
	if _ := one.read[string](2) {
		return error('reading a third set of a query that returned one succeeded, want an error')
	}
	db.exec(ctx, 'drop procedure dbtest_summary')!
}

fn prepared_turns(ctx context.Context) ! {
	db.transaction(ctx, fn (tx context.Context) ! {
		mut title := db.statement(tx, 'select title from dbtest_posts where votes >= ? order by id')!
		defer {
			title.close()
		}
		mut vote := db.statement(tx, 'update dbtest_posts set votes = votes + 1 where id = ?')!
		defer {
			vote.close()
		}
		errs := chan string{cap: 8}
		mut threads := []thread{}
		for _ in 0 .. 8 {
			threads << spawn fn [tx, mut title, mut vote, errs] () {
				work := db.concurrent(tx)
				for _ in 0 .. 10 {
					first := title.select_one[string](work, 0) or {
						errs <- err.msg()
						return
					}
					if first == '' {
						errs <- 'select_one read an empty title'
						return
					}
					every := title.select[string](work, 0) or {
						errs <- err.msg()
						return
					}
					if every.len != 3 {
						errs <- 'select read ${every}'
						return
					}
					posts := db.table('dbtest_posts').get[Post](work) or {
						errs <- err.msg()
						return
					}
					vote.exec(work, posts[0].id) or {
						errs <- err.msg()
						return
					}
				}
			}()
		}
		threads.wait()
		errs.close()
		for {
			problem := <-errs or { break }
			return error(problem)
		}
		votes := db.table('dbtest_posts').sum[i64](tx, 'votes')!
		check(votes == 611 + 80, 'the posts have ${votes} votes, want each of the 80 prepared updates')!
	})!
}

// raw_turns is the Go test of database/sql's methods taking turns in a
// transaction, with the raw queries and streams that stand for them here:
// each one's rows are read before another's query runs.
fn raw_turns(ctx context.Context) ! {
	db.transaction(ctx, fn (tx context.Context) ! {
		errs := chan string{cap: 8}
		mut threads := []thread{}
		for _ in 0 .. 8 {
			threads << spawn fn [tx, errs] () {
				work := db.concurrent(tx)
				for _ in 0 .. 10 {
					count := db.select_one[int](work, 'select count(*) from dbtest_posts') or {
						errs <- err.msg()
						return
					}
					if count != 3 {
						errs <- 'select_one counted ${count} posts'
						return
					}
					mut rows := db.stream(work, 'select title from dbtest_posts order by id') or {
						errs <- err.msg()
						return
					}
					mut read := []string{}
					for {
						more := rows.next() or {
							errs <- err.msg()
							rows.close()
							return
						}
						if !more {
							break
						}
						read << rows.row().values[0].string_or('')
					}
					rows.close()
					if read.len != 3 {
						errs <- 'the stream read ${read}'
						return
					}
				}
			}()
		}
		threads.wait()
		errs.close()
		for {
			problem := <-errs or { break }
			return error(problem)
		}
	})!
}
