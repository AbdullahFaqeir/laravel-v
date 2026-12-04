module schema

import os
import laravel.db

// The statements the Go port's schema builder writes for these tables,
// on each database, are in testdata/go_schema_sql.txt: they came from
// running the Go port's own blueprint and grammar code over the same
// definitions (testdata/go_scenarios.go.txt). The V builder must write
// every one of them, character for character.

struct Scenario {
	name     string
	creating bool
	digits   int = 6
	define   fn (mut t Blueprint) = unsafe { nil }
}

fn creates(name string, define fn (mut t Blueprint)) Scenario {
	return Scenario{
		name:     name
		creating: true
		define:   define
	}
}

fn alters(name string, define fn (mut t Blueprint)) Scenario {
	return Scenario{
		name:   name
		define: define
	}
}

fn scenarios() []Scenario {
	return [
		creates('integers', fn (mut t Blueprint) {
			t.id()
			t.integer('a')
			t.big_integer('b')
			t.medium_integer('c')
			t.small_integer('d')
			t.tiny_integer('e')
			t.integer('f').unsigned()
			t.big_integer('g').unsigned().nullable()
		}),
		creates('increments', fn (mut t Blueprint) {
			t.increments('id')
		}),
		creates('big_increments', fn (mut t Blueprint) {
			t.big_increments('id')
		}),
		creates('medium_increments', fn (mut t Blueprint) {
			t.medium_increments('id')
		}),
		creates('small_increments', fn (mut t Blueprint) {
			t.small_increments('id')
		}),
		creates('tiny_increments', fn (mut t Blueprint) {
			t.tiny_increments('id')
		}),
		creates('numbers', fn (mut t Blueprint) {
			t.float('a')
			t.float('b').precision(24)
			t.double('c')
			t.decimal('d', 8, 2)
			t.float('e').unsigned()
			t.double('f').unsigned()
			t.decimal('g', 10, 4).unsigned().nullable()
			t.boolean('h')
		}),
		creates('texts', fn (mut t Blueprint) {
			t.char('a')
			t.char('b').length(3)
			t.string('c')
			t.string('d').length(100)
			t.tiny_text('e')
			t.text('f')
			t.medium_text('g')
			t.long_text('h')
			t.enumeration('i', 'draft', "it's live")
			t.json('j')
			t.jsonb('k')
		}),
		creates('times', fn (mut t Blueprint) {
			t.date('a')
			t.time('b')
			t.time_tz('c')
			t.date_time('d')
			t.timestamp('e')
			t.year('f')
			t.timestamp('g').precision(0)
			t.time('h').precision(3)
			t.date_time('i').precision(2).nullable()
		}),
		Scenario{
			name:     'times_whole_seconds'
			creating: true
			digits:   0
			define:   fn (mut t Blueprint) {
				t.time('a')
				t.time_tz('b')
				t.date_time('c')
				t.timestamp('d').use_current().use_current_on_update()
				t.timestamps()
				t.soft_deletes()
			}
		},
		Scenario{
			name:     'times_milliseconds'
			creating: true
			digits:   3
			define:   fn (mut t Blueprint) {
				t.time('a')
				t.timestamp('d').use_current().use_current_on_update()
			}
		},
		creates('others', fn (mut t Blueprint) {
			t.binary('a')
			t.binary('b').length(16)
			t.binary('c').length(16).fixed()
			t.uuid('d')
			t.ulid('e')
			t.ip_address('f')
			t.mac_address('g')
			t.geometry('h')
			t.geography('i')
			t.foreign_id('j')
			t.foreign_uuid('k')
			t.foreign_ulid('l')
			t.remember_token()
			t.timestamps()
			t.soft_deletes()
		}),
		creates('set', fn (mut t Blueprint) {
			t.set('a', 'x', 'y')
		}),
		creates('set_empty', fn (mut t Blueprint) {
			t.set('a')
		}),
		creates('enum_empty', fn (mut t Blueprint) {
			t.enumeration('a')
		}),
		creates('vector', fn (mut t Blueprint) {
			t.id()
			t.vector('embedding', 3)
			t.vector_index('embedding')
		}),
		creates('vector_column_index', fn (mut t Blueprint) {
			t.vector('embedding', 4).index()
		}),
		creates('vector_no_dimensions', fn (mut t Blueprint) {
			t.vector('embedding', 0)
		}),
		creates('defaults', fn (mut t Blueprint) {
			t.string('a').default("it's \\ here")
			t.integer('b').default(180)
			t.boolean('c').default(false)
			t.boolean('d').default(true)
			t.json('e').default('[]')
			t.text('f').default('none')
			t.double('g').default(1.5)
			t.date('h').default(db.raw('(current_date)'))
			t.enumeration('i', 'a', 'b').default('a')
			t.binary('j').default('x')
			t.tiny_text('k').default('t')
			t.jsonb('l').default('{}')
			t.big_integer('m').default(i64(9000000000))
			t.string('n').nullable().default(db.null)
			t.long_text('o').default('long')
			t.medium_text('p').default('medium')
		}),
		creates('default_placeholder', fn (mut t Blueprint) {
			t.integer('a').default(db.raw('?', 1))
		}),
		creates('default_wrong_type', fn (mut t Blueprint) {
			t.integer('a').default('x'.bytes())
		}),
		creates('current', fn (mut t Blueprint) {
			t.timestamp('a').use_current()
			t.date_time('b').use_current().use_current_on_update()
			t.date('c').use_current()
			t.year('d').use_current()
			t.time('e').use_current()
			t.timestamp('f').precision(0).use_current().use_current_on_update()
			t.timestamp('g').nullable().use_current_on_update()
			t.timestamp('h').default('2026-01-01 00:00:00').use_current()
		}),
		creates('modifiers', fn (mut t Blueprint) {
			t.id().starting_value(1000)
			t.string('a').comment("it's a comment")
			t.string('b').charset('utf8mb4').collation('utf8mb4_bin')
			t.string('c').collation('nocase')
			t.string('d').invisible()
			t.integer('e').stored_as('id * 2')
			t.integer('f').virtual_as('id * 3')
			t.integer('g').virtual_as('id * 3').nullable()
			t.string('h').first()
			t.string('i').after('a')
			t.integer('j').stored_as('id + 1').default(5)
		}),
		creates('table_options', fn (mut t Blueprint) {
			t.temporary()
			t.engine('InnoDB')
			t.charset('utf8mb4')
			t.collation('utf8mb4_unicode_ci')
			t.comment("it's a table")
			t.id()
			t.integer('price')
			t.check('prices_price_check', 'price >= 0')
		}),
		creates('indexes', fn (mut t Blueprint) {
			t.id()
			t.string('a').unique()
			t.string('b').index()
			t.string('c')
			t.string('d')
			t.unique('c', 'd')
			t.index('d', 'c').name('lookup')
			t.index('c').algorithm('hash')
			t.unique('d').algorithm('btree')
			t.index('a').lock(.shared)
			t.unique('a', 'b').lock(.no_lock)
		}),
		creates('index_online', fn (mut t Blueprint) {
			t.string('a')
			t.index('a').online()
			t.unique('a').online()
		}),
		creates('primary_composite', fn (mut t Blueprint) {
			t.big_integer('user_id')
			t.big_integer('role_id')
			t.primary('user_id', 'role_id')
		}),
		creates('primary_with_increments', fn (mut t Blueprint) {
			t.integer('n').auto_increment()
			t.string('code')
			t.primary('code', 'n').algorithm('btree')
		}),
		creates('primary_column', fn (mut t Blueprint) {
			t.uuid('id').primary()
			t.string('Name-With.Dots').index()
		}),
		creates('full_text', fn (mut t Blueprint) {
			t.text('title')
			t.text('body').full_text()
			t.full_text('title', 'body')
			t.full_text('title').language('spanish').name('spanish_titles')
		}),
		creates('full_text_bad_language', fn (mut t Blueprint) {
			t.text('title')
			t.full_text('title').language('bad-name')
		}),
		creates('spatial', fn (mut t Blueprint) {
			t.geometry('a').spatial_index()
			t.geometry('b')
			t.spatial_index('b')
		}),
		creates('index_without_columns', fn (mut t Blueprint) {
			t.id()
			t.index()
		}),
		creates('foreign_keys', fn (mut t Blueprint) {
			t.id()
			t.foreign_id('user_id').constrained().cascade_on_delete()
			t.foreign_id('team_id').references('teams').restrict_on_delete().cascade_on_update()
			t.foreign_id('owner_id').nullable().references('users', 'uid').null_on_delete().null_on_update()
			t.foreign_id('a_id').references('as').no_action_on_delete().no_action_on_update()
			t.foreign_id('b_id').references('bs').restrict_on_update().deferrable()
			t.foreign_uuid('c_id').constrained().name('custom_fk').lock(.shared)
			t.string('x')
			t.string('y')
			t.foreign('x', 'y').references('pairs', 'x', 'y')
		}),
		creates('foreign_without_table', fn (mut t Blueprint) {
			t.id()
			t.foreign('user_id')
		}),
		creates('morphs', fn (mut t Blueprint) {
			t.morphs('taggable')
			t.nullable_morphs('ownable')
			t.uuid_morphs('a')
			t.nullable_uuid_morphs('b')
			t.ulid_morphs('c')
			t.nullable_ulid_morphs('d')
		}),
		creates('fixed_on_string', fn (mut t Blueprint) {
			t.string('token').fixed()
		}),
		creates('change_in_create', fn (mut t Blueprint) {
			t.string('token').change()
		}),
		creates('column_comment_and_table_comment', fn (mut t Blueprint) {
			t.comment('People')
			t.id()
			t.string('email').comment('Where invitations go').unique()
		}),
		alters('add_columns', fn (mut t Blueprint) {
			t.integer('votes').default(5)
			t.string('email').nullable().unique()
			t.string('slug').nullable().instant()
			t.string('subtitle').nullable().lock(.no_lock)
			t.string('both').nullable().instant().lock(.exclusive)
			t.timestamp('seen_at').use_current().comment('Last seen')
			t.big_integer('n').auto_increment().starting_value(50)
			t.foreign_id('user_id').constrained().cascade_on_delete()
			t.text('summary').nullable().full_text()
		}),
		alters('add_columns_plain', fn (mut t Blueprint) {
			t.integer('votes').default(5)
			t.string('email').nullable().unique()
			t.string('nick').nullable().index()
			t.timestamp('seen_at').use_current().comment('Last seen')
			t.integer('total').virtual_as('votes * 2')
			t.enumeration('plan', 'free', 'pro').default('free')
			t.foreign_id('user_id').constrained().cascade_on_delete()
		}),
		alters('add_after', fn (mut t Blueprint) {
			t.after('id', fn (mut t Blueprint) {
				t.string('slug').nullable()
				t.string('subtitle').nullable()
				t.string('last').first()
				t.string('placed').after('title')
				t.string('next')
			})
			t.string('free')
		}),
		alters('add_indexes', fn (mut t Blueprint) {
			t.primary('id')
			t.unique('email')
			t.index('title').lock(.shared)
			t.index('a', 'b').algorithm('hash').online()
			t.unique('slug').online()
			t.unique('code').algorithm('btree')
			t.foreign('user_id').references('users').lock(.no_lock)
			t.check('price_cap', 'price < 1000')
			t.comment("it's changed")
		}),
		alters('add_search_indexes', fn (mut t Blueprint) {
			t.full_text('title', 'body').online()
			t.spatial_index('location').online()
		}),
		alters('add_vector_index', fn (mut t Blueprint) {
			t.vector_index('embedding').online()
		}),
		alters('change_columns', fn (mut t Blueprint) {
			t.string('name').length(100).nullable().change()
			t.enumeration('plan', 'free', 'pro', 'team').default('free').change()
			t.string('plan2').default('free').change()
			t.integer('age').using('age::integer').change()
			t.big_integer('id').unsigned().auto_increment().change()
			t.big_integer('pk').unsigned().auto_increment().primary().change()
			t.string('email').comment("it's primary").collation('C').change()
			t.timestamp('at').precision(3).use_current().change()
			t.text('body').nullable().instant().lock(.shared).change()
			t.string('placed').after('id').change()
			t.boolean('active').default(true).change()
			t.decimal('price', 12, 4).unsigned().change()
			t.string('code').unique().change()
		}),
		alters('change_generated', fn (mut t Blueprint) {
			t.integer('double').stored_as('n * 2').change()
		}),
		alters('drops', fn (mut t Blueprint) {
			t.drop_column('legacy')
			t.drop_column('a', 'b').instant()
			t.drop_column('c').lock(.shared)
			t.drop_column('d').instant().lock(.exclusive)
			t.drop_timestamps()
			t.drop_soft_deletes()
			t.drop_remember_token()
			t.drop_primary()
			t.drop_unique('users_email_unique')
			t.drop_index('users_name_index')
			t.drop_full_text('users_bio_fulltext')
			t.drop_spatial_index('users_location_spatialindex')
			t.drop_vector_index('users_embedding_vectorindex')
			t.drop_check('users_age_check')
			t.drop_morphs('taggable')
			t.drop_foreign('users_team_id_foreign')
			t.drop_constrained_foreign_id('team_id')
		}),
		alters('renames', fn (mut t Blueprint) {
			t.rename_column('bio', 'about')
			t.rename_index('users_name_index', 'users_lookup')
		}),
	]
}

fn written() ([]string, []string) {
	mut lines := []string{}
	mut problems := []string{}
	for s in scenarios() {
		for d in [db.Dialect.sqlite, .postgres, .mysql, .mariadb] {
			label := '${s.name}|${d}|'
			statements := to_sql(d, 'users', s.creating, s.digits, s.define) or {
				lines << label + 'ERR'
				problems << label + err.msg()
				continue
			}
			for i, statement in statements {
				lines << '${label}${i}|${statement}'
			}
		}
	}
	return lines, problems
}

fn test_the_builder_writes_the_go_ports_statements() {
	want := os.read_lines(os.join_path(os.dir(@FILE), 'testdata', 'go_schema_sql.txt'))!
	got, _ := written()
	mut differing := 0
	for i in 0 .. if want.len > got.len { want.len } else { got.len } {
		w := if i < want.len { want[i] } else { '(nothing)' }
		g := if i < got.len { got[i] } else { '(nothing)' }
		if w != g {
			differing++
			if differing <= 12 {
				eprintln('line ${i + 1}\n  go: ${w}\n   v: ${g}')
			}
		}
	}
	assert differing == 0, '${differing} statements differ from the Go port'
	assert got.len == want.len
}

fn test_mistakes_are_reported_as_the_go_port_reports_them() {
	want := os.read_lines(os.join_path(os.dir(@FILE), 'testdata', 'schema_errors.txt'))!
	_, got := written()
	for i in 0 .. if want.len > got.len { want.len } else { got.len } {
		w := if i < want.len { want[i] } else { '(nothing)' }
		g := if i < got.len { got[i] } else { '(nothing)' }
		assert g == w
	}
}

fn test_a_whole_number_default_has_no_fraction() {
	statements := to_sql(.sqlite, 'prices', true, 6, fn (mut t Blueprint) {
		t.double('rate').default(2.0)
	})!
	assert statements == ['create table "prices" ("rate" double not null default \'2\')']
}
