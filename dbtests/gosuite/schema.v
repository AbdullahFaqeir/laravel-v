module gosuite

import context
import time
import laravel.db
import laravel.schema

// These are the Go port's schema_test.go tests.

fn schema_cases() []Case {
	return [
		Case{"created tables keep every column type's values", created_tables_keep_values},
		Case{'defaults fill columns that an insert leaves out', defaults_fill_columns},
		Case{'unique indexes and foreign keys', unique_indexes_and_foreign_keys},
		Case{'alter changes tables with rows', alter_changes_tables_with_rows},
		Case{'rename and drop tables', rename_and_drop_tables},
		Case{'checks refuse rows that break them until dropped', checks_refuse_rows},
		Case{'without foreign key constraints deletes parents before children', deletes_parents_first},
		Case{'set and spatial columns', set_and_spatial_columns},
		Case{'column index modifiers, placement and large table options', modifiers_and_placement},
	]
}

fn drop(ctx context.Context, names ...string) {
	for table in names {
		schema.drop_if_exists(ctx, table) or {}
	}
}

struct ColumnRow {
	title      string
	code       string
	body       ?string
	votes      i64
	views      i64
	price      string
	published  bool
	status     string
	happens_at time.Time
	seen_at    ?time.Time
	vintage    i64
	avatar     []u8
	ulid       string
	created_at ?time.Time
}

fn created_tables_keep_values(ctx context.Context) ! {
	create(ctx, 'schematest_columns', fn (mut table schema.Blueprint) {
		table.id()
		table.string('title').length(100)
		table.char('code').length(3)
		table.text('body').nullable()
		table.integer('votes')
		table.big_integer('views').unsigned()
		table.small_integer('rank')
		table.tiny_integer('level')
		table.float('ratio')
		table.double('score')
		table.decimal('price', 8, 2)
		table.boolean('published')
		table.enumeration('status', 'draft', 'published')
		table.json('tags')
		table.date('published_on')
		table.time('starts_at')
		table.date_time('happens_at')
		table.timestamp('seen_at').nullable()
		table.year('vintage')
		table.binary('avatar')
		table.uuid('uuid')
		table.ulid('ulid')
		table.ip_address('ip')
		table.mac_address('mac')
		table.timestamps()
	})!
	defer {
		drop(ctx, 'schematest_columns')
	}

	at := time.new(year: 2026, month: 11, day: 10, hour: 9, minute: 30, second: 15)
	mut values := db.Values{}
	values['title'] = 'Hello'
	values['code'] = 'abc'
	values['votes'] = -3
	values['views'] = i64(9_000_000_000)
	values['rank'] = 7
	values['level'] = 1
	values['ratio'] = 0.5
	values['score'] = 1.25
	values['price'] = '19.99'
	values['published'] = true
	values['status'] = 'published'
	values['tags'] = '["go"]'
	values['published_on'] = '2026-11-10'
	values['starts_at'] = '09:30:15'
	values['happens_at'] = at
	values['vintage'] = 2026
	values['avatar'] = [u8(0), 1, 2]
	values['uuid'] = '8a1d4e1c-7a8f-4d5b-9f3e-2c6b1a0e9d47'
	values['ulid'] = '01JCDX0000000000000000ABCD'
	values['ip'] = '192.168.0.1'
	values['mac'] = '08:00:2b:01:02:03'
	id := db.table('schematest_columns').insert_get_id(ctx, values)!

	row := db.table('schematest_columns').find[ColumnRow](ctx, id)!
	no_body := if _ := row.body { false } else { true }
	not_seen := if _ := row.seen_at { false } else { true }
	check(row.title == 'Hello' && row.code == 'abc' && no_body && row.votes == -3
		&& row.views == 9_000_000_000 && row.price == '19.99' && row.published
		&& row.status == 'published' && row.happens_at.unix() == at.unix() && not_seen
		&& row.vintage == 2026 && row.avatar == [u8(0), 1, 2]
		&& row.ulid == '01JCDX0000000000000000ABCD', 'read back ${row}')!

	// Columns are not null unless they're nullable, and an enum refuses
	// a value it doesn't list.
	mut missing := values.clone()
	missing.delete('title')
	if _ := db.table('schematest_columns').insert_get_id(ctx, missing) {
		return error('a row without its title was inserted')
	}
	values['status'] = 'archived'
	if _ := db.table('schematest_columns').insert_get_id(ctx, values) {
		return error("an enum took a value it doesn't list")
	}
}

struct DefaultRow {
	status        string
	seats         i64
	international bool
	charter       bool
	movies        string
	booked_at     time.Time
	flown_on      time.Time
}

fn defaults_fill_columns(ctx context.Context) ! {
	create(ctx, 'schematest_defaults', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.string('status').default("it's scheduled")
		table.integer('seats').default(180)
		table.boolean('international').default(false)
		table.boolean('charter').default(true)
		table.json('movies').default('[]')
		table.timestamp('booked_at').use_current()
		table.date('flown_on').default(db.raw('(current_date)'))
	})!
	defer {
		drop(ctx, 'schematest_defaults')
	}

	id := db.table('schematest_defaults').insert_get_id(ctx, {
		'name': 'LAX'
	})!
	row := db.table('schematest_defaults').find[DefaultRow](ctx, id)!
	check(row.status == "it's scheduled" && row.seats == 180 && !row.international && row.charter
		&& row.movies == '[]', 'defaults are ${row}')!
	since := time.utc().unix() - row.booked_at.unix()
	check(since >= -60 && since <= 60 && row.flown_on.year > 2000, 'booked_at is ${row.booked_at} and flown_on ${row.flown_on}, want about now')!
}

fn unique_indexes_and_foreign_keys(ctx context.Context) ! {
	drop(ctx, 'schematest_comments')
	create(ctx, 'schematest_categories', fn (mut table schema.Blueprint) {
		table.id()
		table.string('slug').unique()
	})!
	create(ctx, 'schematest_comments', fn (mut table schema.Blueprint) {
		table.id()
		table.foreign_id('schematest_category_id').constrained().cascade_on_delete()
		table.string('body')
		table.index('schematest_category_id', 'body')
	})!
	defer {
		drop(ctx, 'schematest_comments', 'schematest_categories')
	}

	category := db.table('schematest_categories').insert_get_id(ctx, {
		'slug': 'go'
	})!
	if _ := db.table('schematest_categories').insert_get_id(ctx, {
		'slug': 'go'
	})
	{
		return error('a second slug was inserted, want a unique violation')
	} else {
		check(db.is_unique_violation(err), 'a second slug failed with ${err.msg()}, want a unique violation')!
	}
	db.table('schematest_comments').insert(ctx, {
		'schematest_category_id': category
		'body':                   'Nice'
	})!
	db.table('schematest_comments').insert(ctx, {
		'schematest_category_id': category + 100
		'body':                   'Orphan'
	}) or {
		check(db.failure_of(err) == .foreign_key_violation, 'an orphan failed with ${err.msg()}, want a foreign key violation')!
	}
	check(db.table('schematest_comments').count(ctx)! == 1, 'an orphan comment was inserted')!

	db.table('schematest_categories').where('id', '=', category).delete(ctx)!
	count := db.table('schematest_comments').count(ctx)!
	check(count == 0, '${count} comments outlived their category, want them deleted with it')!

	// The index names are conventional, so they can be dropped by name.
	schema.alter(ctx, 'schematest_categories', fn (mut table schema.Blueprint) {
		table.drop_unique('schematest_categories_slug_unique')
	})!
	db.table('schematest_categories').insert_many(ctx, [
		{
			'slug': db.Value('go')
		},
		{
			'slug': db.Value('go')
		},
	]) or { return error('two slugs failed after dropping the unique index: ${err.msg()}') }

	schema.alter(ctx, 'schematest_comments', fn (mut table schema.Blueprint) {
		table.rename_index('schematest_comments_schematest_category_id_body_index', 'schematest_comments_lookup')
		table.drop_constrained_foreign_id('schematest_category_id')
	})!
	check(!schema.has_column(ctx, 'schematest_comments', 'schematest_category_id')!, 'the foreign id is still a column after dropping it')!
}

struct ChangedUser {
	name  ?string
	about string
	votes i64
	email ?string
}

fn alter_changes_tables_with_rows(ctx context.Context) ! {
	create(ctx, 'schematest_users', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name').length(20)
		table.string('bio')
		table.string('legacy').index()
		table.enumeration('plan', 'free', 'pro').default('free')
	})!
	defer {
		drop(ctx, 'schematest_users')
	}
	users := db.table('schematest_users')
	users.insert(ctx, {
		'name':   'Taylor'
		'bio':    'Laravel'
		'legacy': 'x'
	})!

	schema.alter(ctx, 'schematest_users', fn (mut table schema.Blueprint) {
		table.integer('votes').default(5)
		table.string('email').nullable().unique()
		table.string('name').length(100).nullable().change()
		table.enumeration('plan', 'free', 'pro', 'team').default('free').change()
		table.rename_column('bio', 'about')
		table.drop_column('legacy')
	})!

	found := users.get[ChangedUser](ctx)!
	check(found.len == 1, 'the table holds ${found.len} rows, want 1')!
	name := found[0].name or { '' }
	no_email := if _ := found[0].email { false } else { true }
	check(name == 'Taylor' && found[0].about == 'Laravel' && found[0].votes == 5 && no_email,
		'rows differ: ${found}')!
	check(!schema.has_column(ctx, 'schematest_users', 'legacy')!, 'legacy is still a column, want it dropped')!

	// The changed column takes NULL and longer names now.
	long := 'a'.repeat(60)
	users.insert_many(ctx, [
		{
			'name':  db.Value(long)
			'about': db.Value('-')
		},
		{
			'name':  db.null
			'about': db.Value('-')
		},
	]) or { return error('the changed column refused a value it should take: ${err.msg()}') }
	if _ := users.insert_many(ctx, [
		{
			'name':  db.Value('a')
			'about': db.Value('-')
			'email': db.Value('a@b.c')
		},
		{
			'name':  db.Value('b')
			'about': db.Value('-')
			'email': db.Value('a@b.c')
		},
	])
	{
		return error('a second email was inserted, want a unique violation')
	} else {
		check(db.is_unique_violation(err), 'a second email failed with ${err.msg()}, want a unique violation')!
	}

	users.insert(ctx, {
		'name':  'c'
		'about': '-'
		'plan':  'team'
	}) or { return error('the changed enum refused its new value: ${err.msg()}') }
	if _ := users.insert(ctx, {
		'name':  'd'
		'about': '-'
		'plan':  'gold'
	})
	{
		return error("the changed enum took a value it doesn't list")
	}
	schema.alter(ctx, 'schematest_users', fn (mut table schema.Blueprint) {
		table.string('plan').default('free').change()
	})!
	users.insert(ctx, {
		'name':  'e'
		'about': '-'
		'plan':  'gold'
	}) or { return error('the enum changed to a string refused a value: ${err.msg()}') }
}

fn rename_and_drop_tables(ctx context.Context) ! {
	drop(ctx, 'schematest_articles')
	create(ctx, 'schematest_drafts', fn (mut table schema.Blueprint) {
		table.id()
		table.text('body')
	})!
	defer {
		drop(ctx, 'schematest_drafts', 'schematest_articles')
	}

	schema.rename(ctx, 'schematest_drafts', 'schematest_articles')!
	check(!schema.has_table(ctx, 'schematest_drafts')!, 'the old name is still a table')!
	check(schema.has_table(ctx, 'schematest_articles')!, "the new name isn't a table")!

	schema.drop(ctx, 'schematest_articles')!
	if _ := schema.drop(ctx, 'schematest_articles') {
		return error("drop of a table that doesn't exist succeeded")
	}
	schema.drop_if_exists(ctx, 'schematest_articles') or {
		return error("drop_if_exists of a table that doesn't exist failed: ${err.msg()}")
	}
}

fn checks_refuse_rows(ctx context.Context) ! {
	create(ctx, 'dbtest_products', fn (mut table schema.Blueprint) {
		table.id()
		table.integer('price')
		table.check('dbtest_products_price_check', 'price >= 0')
	})!
	defer {
		drop(ctx, 'dbtest_products')
	}
	products := db.table('dbtest_products')
	products.insert(ctx, {
		'price': 5
	})!
	if _ := products.insert(ctx, {
		'price': -1
	})
	{
		return error('a negative price was inserted, want the check to refuse it')
	}

	schema.alter(ctx, 'dbtest_products', fn (mut table schema.Blueprint) {
		table.drop_check('dbtest_products_price_check')
		table.check('dbtest_products_price_cap', 'price < 1000')
	})!
	products.insert(ctx, {
		'price': -1
	}) or { return error('a negative price failed after its check was dropped: ${err.msg()}') }
	if _ := products.insert(ctx, {
		'price': 2000
	})
	{
		return error('a price of 2000 was inserted, want the added check to refuse it')
	}
	count := products.count(ctx)!
	check(count == 2, 'the table holds ${count} rows, want the 2 inserted before and after the change')!
}

fn deletes_parents_first(ctx context.Context) ! {
	drop(ctx, 'dbtest_pets')
	create(ctx, 'dbtest_owners', fn (mut table schema.Blueprint) {
		table.id()
	})!
	create(ctx, 'dbtest_pets', fn (mut table schema.Blueprint) {
		table.id()
		table.foreign_id('owner_id').references('dbtest_owners').deferrable()
	})!
	defer {
		drop(ctx, 'dbtest_pets', 'dbtest_owners')
	}
	owner := insert(ctx, 'dbtest_owners', {
		'id': 1
	})!
	insert(ctx, 'dbtest_pets', {
		'owner_id': owner
	})!

	schema.without_foreign_key_constraints(ctx, fn (tx context.Context) ! {
		db.table('dbtest_owners').delete(tx)!
		db.table('dbtest_pets').delete(tx)!
	}) or { return error('deleting the owners before their pets failed: ${err.msg()}') }

	if _ := db.table('dbtest_pets').insert(ctx, {
		'owner_id': 99
	})
	{
		return error('an orphan was inserted afterward, want the checks back on')
	} else {
		check(db.failure_of(err) == .foreign_key_violation, 'an orphan inserted afterward failed with ${err.msg()}, want the checks back on')!
	}

	message := failure(fn [ctx] () ! {
		schema.without_foreign_key_constraints(ctx, fn (tx context.Context) ! {
			db.table('dbtest_pets').insert(tx, {
				'owner_id': 99
			})!
		})!
	})
	if db.dialect_of(ctx)! in [.mysql, .mariadb] {
		check(message == '', 'MySQL refused an orphan with the checks off: ${message}')!
	} else {
		check(message != '', 'an orphan left when the work ended committed, want the check at the end to refuse it')!
	}
}

fn set_and_spatial_columns(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	mysql := dialect in [.mysql, .mariadb]
	if !mysql {
		message := failure(fn [ctx] () ! {
			schema.create(ctx, 'dbtest_places', fn (mut table schema.Blueprint) {
				table.set('tags', 'a')
			})!
		})
		check(message.contains('MySQL and MariaDB'), 'a set column outside MySQL was created with "${message}", want an error')!
	}
	if dialect == .sqlite {
		message := failure(fn [ctx] () ! {
			schema.create(ctx, 'dbtest_places', fn (mut table schema.Blueprint) {
				table.geometry('location')
				table.spatial_index('location')
			})!
		})
		check(message.contains('SQLite'), 'a spatial index on SQLite was created with "${message}", want an error')!
	}
	if !mysql {
		// PostgreSQL needs PostGIS for spatial columns, which the test
		// server doesn't have.
		return
	}

	create(ctx, 'dbtest_places', fn (mut table schema.Blueprint) {
		table.id()
		table.set('amenities', 'parking', 'wifi', 'pool')
		table.geometry('location')
		table.geography('area').nullable()
		table.spatial_index('location')
	})!
	defer {
		drop(ctx, 'dbtest_places')
	}
	db.table('dbtest_places').insert(ctx, {
		'amenities': 'wifi,parking'
		'location':  db.raw("ST_GeomFromText('POINT(1 2)')")
	})!
	amenities := db.table('dbtest_places').value[string](ctx, 'amenities')!
	check(amenities == 'parking,wifi', "amenities = ${amenities}, want parking,wifi in the set's order")!
	if _ := db.table('dbtest_places').insert(ctx, {
		'amenities': 'spa'
		'location':  db.raw("ST_GeomFromText('POINT(1 2)')")
	})
	{
		return error('a value outside the set was inserted, want it refused')
	}
	check(schema.has_index(ctx, 'dbtest_places', 'dbtest_places_location_spatialindex')!,
		"the spatial index doesn't exist")!
}

fn modifiers_and_placement(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	create(ctx, 'dbtest_articles', fn (mut table schema.Blueprint) {
		table.id()
		table.string('title')
		table.text('body')
		table.binary('digest').length(16).fixed()
	})!
	defer {
		drop(ctx, 'dbtest_articles')
	}

	schema.alter(ctx, 'dbtest_articles', fn (mut table schema.Blueprint) {
		table.after('id', fn (mut table schema.Blueprint) {
			table.string('slug').nullable().instant()
			table.string('subtitle').nullable().lock(.no_lock)
		})
		table.index('title').lock(.shared)
	})!
	columns := schema.columns(ctx, 'dbtest_articles')!
	found := columns.map(it.name)
	mut want := ['id', 'title', 'body', 'digest', 'slug', 'subtitle']
	if dialect in [.mysql, .mariadb] {
		want = ['id', 'slug', 'subtitle', 'title', 'body', 'digest']
		check(columns[5].type_name == 'binary(16)', 'a fixed binary column is ${columns[5].type_name}, want binary(16)')!
	}
	check(found == want, 'columns are ${found}, want ${want}')!
	check(schema.has_index(ctx, 'dbtest_articles', 'title')!, "the index built under a lock doesn't exist")!

	schema.alter(ctx, 'dbtest_articles', fn (mut table schema.Blueprint) {
		table.drop_column('subtitle').instant()
	})!
	check(!schema.has_column(ctx, 'dbtest_articles', 'subtitle')!, 'after an instant drop, subtitle exists')!

	if dialect == .sqlite {
		return
	}
	schema.alter(ctx, 'dbtest_articles', fn (mut table schema.Blueprint) {
		table.text('summary').nullable().full_text()
	})!
	check(schema.has_index(ctx, 'dbtest_articles', 'dbtest_articles_summary_fulltext')!,
		"the column's full-text index doesn't exist")!
}

// run_inspection runs the Go port's inspection test. The database must
// hold no tables, since the test lists them.
pub fn run_inspection(ctx context.Context) ! {
	inspection(ctx) or { return error('schema inspection (${db.dialect_of(ctx)!}): ${err.msg()}') }
}

fn inspection(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	db.exec(ctx, 'drop view if exists member_emails')!
	drop(ctx, 'members', 'teams')
	create(ctx, 'teams', fn (mut table schema.Blueprint) {
		table.id()
	})!
	create(ctx, 'members', fn (mut table schema.Blueprint) {
		table.id()
		table.string('email').unique().comment('Where invitations go')
		table.foreign_id('team_id').constrained().cascade_on_delete()
		table.nullable_morphs('invitable')
	})!
	db.exec(ctx, 'create view member_emails as select email from members')!
	defer {
		db.exec(ctx, 'drop view if exists member_emails') or {}
		if dialect == .postgres {
			db.exec(ctx, 'drop type if exists mood') or {}
		}
		drop(ctx, 'members', 'teams')
	}

	listed := schema.tables(ctx)!.map(it.name)
	check(listed == ['members', 'teams'], 'tables are ${listed}, want members and teams')!
	views := schema.views(ctx)!
	check(views.len == 1 && views[0].name == 'member_emails'
		&& views[0].definition.to_lower().contains('email'), 'views = ${views}, want member_emails')!
	check(schema.has_view(ctx, 'member_emails')!, 'has_view(member_emails) is false')!
	check(schema.has_view(ctx, 'MEMBER_EMAILS')!, 'has_view(MEMBER_EMAILS) is false')!
	check(!schema.has_view(ctx, 'members')!, 'has_view(members) is true')!
	check(schema.has_columns(ctx, 'members', 'email', 'TEAM_ID')!, 'has_columns(email, TEAM_ID) is false')!
	check(!schema.has_columns(ctx, 'members', 'email', 'missing')!, 'has_columns(email, missing) is true')!
	check(schema.has_columns(ctx, 'members')!, 'has_columns() is false')!

	columns := schema.columns(ctx, 'members')!
	found := columns.map(it.name)
	check(found == ['id', 'email', 'team_id', 'invitable_type', 'invitable_id'], 'columns are ${found}')!
	check(columns[0].auto_increment && !columns[1].auto_increment && !columns[1].nullable
		&& columns[3].nullable && columns[4].nullable, 'columns are ${columns}, want only id auto-incrementing and the morphs nullable')!
	if dialect != .sqlite {
		check(columns[1].comment == 'Where invitations go', "email's comment is ${columns[1].comment}, want the one the blueprint gave it")!
	}

	indexes := schema.indexes(ctx, 'members')!
	primary := indexes.filter(it.primary)
	check(primary.len == 1 && primary[0].columns == ['id'], 'indexes are ${indexes}, want a primary key on id')!
	check(schema.has_unique(ctx, 'members', 'email')!, 'no unique index on email')!
	check(schema.has_unique(ctx, 'members', 'members_email_unique')!, 'no unique index named members_email_unique')!
	check(schema.has_index(ctx, 'members', 'invitable_type', 'invitable_id')!, "no index on the morphs' columns")!
	check(schema.has_index(ctx, 'members', 'members_invitable_type_invitable_id_index')!,
		"no index of the morphs' name")!
	check(!schema.has_unique(ctx, 'members', 'invitable_type', 'invitable_id')!, "the morphs' index is unique")!
	check(!schema.has_index(ctx, 'members', 'invitable_id', 'invitable_type')!, 'an index matched its columns in another order')!

	keys := schema.foreign_keys(ctx, 'members')!
	check(keys.len == 1 && keys[0].columns == ['team_id'] && keys[0].foreign_table == 'teams'
		&& keys[0].foreign_columns == ['id'] && keys[0].on_delete == 'cascade', 'foreign keys are ${keys}, want team_id referencing teams.id, cascading on delete')!
	if dialect != .sqlite {
		check(keys[0].name == 'members_team_id_foreign', 'the foreign key is named ${keys[0].name}, want members_team_id_foreign')!
	}

	schema.alter(ctx, 'members', fn (mut table schema.Blueprint) {
		table.drop_morphs('invitable')
	})!
	check(!schema.has_index(ctx, 'members', 'invitable_type', 'invitable_id')!, "after drop_morphs, the morphs' index exists")!
	check(!schema.has_column(ctx, 'members', 'invitable_id')!, 'after drop_morphs, invitable_id exists')!

	if dialect != .postgres {
		if _ := schema.types(ctx) {
			return error('types succeeded outside PostgreSQL, want an error')
		}
		return
	}
	db.exec(ctx, "create type mood as enum ('happy', 'sad')")!
	types := schema.types(ctx)!
	check(types.any(it.name == 'mood' && it.schema == 'public' && it.kind == 'enum'),
		'types = ${types}, want the mood enum')!
}

struct MomentRow {
	at    time.Time
	local time.Time
}

// run_time_precision runs the Go port's time precision test on a
// connection that keeps `digits` digits of a second.
pub fn run_time_precision(ctx context.Context, digits int) ! {
	time_precision(ctx, digits) or {
		return error('time precision of ${digits} digits (${db.dialect_of(ctx)!}): ${err.msg()}')
	}
}

fn time_precision(ctx context.Context, digits int) ! {
	// Rounding would read 12:00:00.123457, and with whole seconds,
	// 12:00:01, a moment after the time was written.
	nanoseconds := match digits {
		6 { 123_456_000 }
		3 { 123_000_000 }
		0 { 0 }
		else { return error('the test knows 6, 3 and 0 digits') }
	}
	want := time.new(year: 2026, month: 11, day: 10, hour: 12, nanosecond: nanoseconds)
	create(ctx, 'dbtest_moments', fn (mut table schema.Blueprint) {
		table.id()
		table.timestamp('at')
		table.date_time('local')
	})!
	defer {
		drop(ctx, 'dbtest_moments')
	}

	// 12:00:00.999999999 less 0.876543210 seconds is 12:00:00.123456789.
	written := time.new(year: 2026, month: 11, day: 10, hour: 12, nanosecond: 123_456_789)
	db.table('dbtest_moments').insert(ctx, {
		'at':    written
		'local': written
	})!
	got := db.table('dbtest_moments').select('at', 'local').first[MomentRow](ctx)!
	check(got.at.unix_nano() == want.unix_nano() && got.local.unix_nano() == want.unix_nano(),
		'wrote ${written.format_ss_nano()} and read ${got.at.format_ss_nano()} and ${got.local.format_ss_nano()}, want ${want.format_ss_nano()}')!
	check(db.table('dbtest_moments').where('at', '<=', written).exists(ctx)!, "the row isn't at or before the time it was written at")!
}

// run_sqlite_schema runs the Go port's schema tests that are about
// SQLite alone. open returns a context on a new SQLite database: a file's
// when file is true, and one in memory otherwise.
pub fn run_sqlite_schema(open fn (file bool) !context.Context) ! {
	sqlite_rebuilds_keep_rows(open(true)!) or {
		return error('SQLite rebuilds keep the rows that refer to the table: ${err.msg()}')
	}
	sqlite_rebuilds_fail_with_orphans(open(true)!) or {
		return error('SQLite rebuilds fail when they leave orphans: ${err.msg()}')
	}
	constrained_finds_the_table(open(false)!) or {
		return error("constrained finds the table from the column's name: ${err.msg()}")
	}
	blueprint_mistakes(open(false)!) or {
		return error('blueprint mistakes fail before any SQL: ${err.msg()}')
	}
}

struct RebuildCounts {
	comments i64
	posts    i64
	titles   i64
	indexes  i64
}

struct ParentRow {
	parent_id ?i64
}

fn sqlite_rebuilds_keep_rows(ctx context.Context) ! {
	create(ctx, 'posts', fn (mut table schema.Blueprint) {
		table.id()
		table.foreign_id('parent_id').nullable().references('posts').null_on_delete()
		table.string('title').index()
	})!
	create(ctx, 'comments', fn (mut table schema.Blueprint) {
		table.id()
		table.foreign_id('post_id').constrained().cascade_on_delete()
	})!
	db.exec(ctx, 'create view titles as select title from posts')!
	db.table('posts').insert_many(ctx, [
		{
			'id':        db.Value(1)
			'parent_id': db.null
			'title':     db.Value('First')
		},
		{
			'id':        db.Value(2)
			'parent_id': db.Value(1)
			'title':     db.Value('Second')
		},
	])!
	db.table('comments').insert_many(ctx, [
		{
			'post_id': db.Value(1)
		},
		{
			'post_id': db.Value(2)
		},
	])!

	// In a transaction with the checks on, dropping posts would delete
	// the comments, so the rebuild refuses.
	refused := failure(fn [ctx] () ! {
		db.transaction(ctx, fn (tx context.Context) ! {
			schema.alter(tx, 'posts', fn (mut table schema.Blueprint) {
				table.string('title').length(50).change()
			})!
		})!
	})
	check(refused.contains('`comments` refers to it'), 'the rebuild with checks on failed with "${refused}"')!

	schema.alter(ctx, 'posts', fn (mut table schema.Blueprint) {
		table.string('title').length(50).nullable().change()
		table.timestamp('published_at').use_current()
	})!

	counts := db.select_one[RebuildCounts](ctx, "select (select count(*) from comments) as comments, (select count(*) from posts where published_at is not null) as posts,
		(select count(*) from titles) as titles, (select count(*) from sqlite_master where type = 'index' and name = 'posts_title_index') as indexes")!
	check(counts.comments == 2 && counts.posts == 2 && counts.titles == 2 && counts.indexes == 1,
		'after the rebuild: ${counts}, want 2 comments, 2 posts, 2 titles, and the index')!

	// The foreign keys still hold, both ways.
	if _ := db.table('comments').insert(ctx, {
		'post_id': 99
	})
	{
		return error('an orphan comment was inserted, want a foreign key violation')
	} else {
		check(db.failure_of(err) == .foreign_key_violation, 'an orphan comment failed with ${err.msg()}, want a foreign key violation')!
	}
	db.table('posts').where('id', '=', 1).delete(ctx)!
	second := db.table('posts').where('id', '=', 2).select('parent_id').first[ParentRow](ctx)!
	if id := second.parent_id {
		return error("the second post's parent is ${id}, want it set to NULL")
	}
}

fn sqlite_rebuilds_fail_with_orphans(ctx context.Context) ! {
	create(ctx, 'users', fn (mut table schema.Blueprint) {
		table.id()
	})!
	create(ctx, 'posts', fn (mut table schema.Blueprint) {
		table.id()
		table.foreign_id('user_id')
	})!
	db.table('posts').insert(ctx, {
		'user_id': 7
	})!

	message := failure(fn [ctx] () ! {
		schema.alter(ctx, 'posts', fn (mut table schema.Blueprint) {
			table.foreign('user_id').references('users')
		})!
	})
	check(message.contains('leaves rows in `posts` that refer to rows missing from `users`'),
		'adding a foreign key that rows break failed with "${message}"')!
	check(!schema.has_table(ctx, '__temp__posts')!, 'the failed rebuild left its table behind')!
}

fn constrained_finds_the_table(ctx context.Context) ! {
	for pair in [['analyses', 'analysis_id'], ['staff', 'staff_id'],
		['salespeople', 'salesperson_id']] {
		table := pair[0]
		column := pair[1]
		create(ctx, table, fn (mut table schema.Blueprint) {
			table.id()
		})!
		create(ctx, 'schematest_${table}_notes', fn [column] (mut table schema.Blueprint) {
			table.foreign_id(column).constrained()
		})!
		db.table(table).insert(ctx, {
			'id': 1
		})!
		mut note := db.Values{}
		note[column] = 1
		db.table('schematest_${table}_notes').insert(ctx, note) or {
			return error("a row of ${table}'s notes failed: ${err.msg()}")
		}
	}
}

fn blueprint_mistakes(ctx context.Context) ! {
	mut message := failure(fn [ctx] () ! {
		schema.create(ctx, 'schematest_mistakes', fn (mut table schema.Blueprint) {
			table.id()
			table.foreign('user_id')
		})!
	})
	check(message.contains('`schematest_mistakes_user_id_foreign` references no table'),
		'a foreign key without a table failed with "${message}"')!
	check(!schema.has_table(ctx, 'schematest_mistakes')!, 'the table was created anyway')!

	message = failure(fn [ctx] () ! {
		schema.create(ctx, 'schematest_mistakes', fn (mut table schema.Blueprint) {
			table.string('token').fixed()
		})!
	})
	check(message.contains('fixed is for binary columns'), 'fixed on a string column failed with "${message}", want an error')!

	message = failure(fn [ctx] () ! {
		schema.create(ctx, 'schematest_fulltext_mod', fn (mut table schema.Blueprint) {
			table.text('body').full_text()
		})!
	})
	check(message.contains('full-text indexes'), 'Column.full_text on SQLite returned "${message}", want an error')!
	check(!schema.has_table(ctx, 'schematest_fulltext_mod')!, 'Column.full_text created the table on SQLite anyway')!

	message = failure(fn [ctx] () ! {
		schema.create(ctx, 'schematest_spatial_mod', fn (mut table schema.Blueprint) {
			table.geometry('location').spatial_index()
		})!
	})
	check(message.contains('spatial indexes'), 'Column.spatial_index on SQLite returned "${message}", want an error')!
	check(!schema.has_table(ctx, 'schematest_spatial_mod')!, 'Column.spatial_index created the table on SQLite anyway')!
}

// These three are from the Go port's query_test.go: they need tables that
// the schema builder makes.

fn query_schema_cases() []Case {
	return [
		Case{'full-text searches find and rank words', full_text_searches},
		Case{'where_like overrides a MySQL case-sensitive collation', like_overrides_collation},
		Case{'failures classify check violations', failures_classify_checks},
	]
}

fn full_text_searches(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	search := db.FullText{
		columns: ['title', 'body']
		terms:   'database'
	}
	if dialect == .sqlite {
		mut message := failure(fn [ctx, search] () ! {
			db.table('articles').where_full_text(search).count(ctx)!
		})
		check(message.contains('not SQLite'), 'a search on SQLite ran with "${message}", want an error')!
		message = failure(fn [ctx] () ! {
			schema.create(ctx, 'dbtest_articles', fn (mut table schema.Blueprint) {
				table.full_text('title')
			})!
		})
		check(message.contains('not SQLite'), 'a full-text index on SQLite was created with "${message}", want an error')!
		return
	}

	create(ctx, 'dbtest_articles', fn (mut table schema.Blueprint) {
		table.id()
		table.string('title')
		table.text('body').nullable()
		table.full_text('title', 'body')
	})!
	defer {
		drop(ctx, 'dbtest_articles')
	}
	articles := db.table('dbtest_articles')
	articles.insert_many(ctx, [
		{
			'title': db.Value('Gardening')
			'body':  db.Value('Tomatoes need sun and water')
		},
		{
			'title': db.Value('Database tips')
			'body':  db.Value('Index the database columns that your database queries filter')
		},
		{
			'title': db.Value('Cooking')
			'body':  db.Value('A database of recipes')
		},
		{
			'title': db.Value('Nothing')
			'body':  db.null
		},
	])!

	same(ctx, articles.where_full_text(search).order_by_relevance(search), ['Database tips', 'Cooking'],
		'a search by relevance')!

	other := if dialect == .postgres { db.SearchMode.web_search } else { db.SearchMode.boolean }
	same(ctx, articles.where_full_text(db.FullText{
		columns: ['title', 'body']
		terms:   'database -recipes'
		mode:    other
	}), ['Database tips'], 'a ${other} search')!

	wrong := if dialect == .postgres { db.SearchMode.boolean } else { db.SearchMode.web_search }
	message := failure(fn [ctx, articles, wrong] () ! {
		articles.where_full_text(db.FullText{
			columns: ['title']
			terms:   'x'
			mode:    wrong
		}).count(ctx)!
	})
	check(message.contains('search mode runs on'), 'another database\'s mode ran with "${message}", want an error')!
}

fn like_overrides_collation(ctx context.Context) ! {
	if db.dialect_of(ctx)! !in [.mysql, .mariadb] {
		// The test uses a MySQL and MariaDB collation.
		return
	}
	create(ctx, 'querytest_coupons', fn (mut table schema.Blueprint) {
		table.string('code').charset('utf8mb4').collation('utf8mb4_bin')
	})!
	defer {
		drop(ctx, 'querytest_coupons')
	}
	coupons := db.table('querytest_coupons').order_by('code')
	coupons.insert_many(ctx, [
		{
			'code': db.Value('SUMMER25')
		},
		{
			'code': db.Value('winter25')
		},
	])!

	mut codes := coupons.where_like('code', 'summer%', false).pluck[string](ctx, 'code')!
	check(codes == ['SUMMER25'], 'case-insensitive matches = ${codes}; want [SUMMER25]')!
	codes = coupons.where_not_like('code', 'summer%', false).pluck[string](ctx, 'code')!
	check(codes == ['winter25'], 'case-insensitive non-matches = ${codes}; want [winter25]')!
}

fn failures_classify_checks(ctx context.Context) ! {
	create(ctx, 'dbtest_prices', fn (mut table schema.Blueprint) {
		table.id()
		table.integer('price')
		table.check('dbtest_prices_price_check', 'price >= 0')
	})!
	defer {
		drop(ctx, 'dbtest_prices')
	}
	if _ := db.table('dbtest_prices').insert(ctx, {
		'price': -1
	})
	{
		return error('a negative price was inserted, want a check violation')
	} else {
		check(db.failure_of(err) == .check_violation, 'a negative price failed as ${db.failure_of(err)} (${err.msg()}), want a check violation')!
	}
	db.table('dbtest_prices').insert(ctx, {
		'price': 1
		'id':    1
	})!
	if _ := db.table('dbtest_prices').insert(ctx, {
		'price': 1
		'id':    1
	})
	{
		return error('a duplicate key was inserted, want a unique violation')
	} else {
		check(db.failure_of(err) == .unique_violation, 'a duplicate key failed as ${db.failure_of(err)}, want a unique violation')!
	}
}

// These two are the Go port's json_column_test.go tests. A field marked
// @[laravel.db.JsonColumn] takes the place of the Go port's db.JSON[T].

pub struct Preferences {
pub:
	theme  string
	digest bool
}

struct Account {
	id          i64 @[json: '-']
	name        string
	steps       []string     @[laravel.db.JsonColumn]
	preferences ?Preferences @[laravel.db.JsonColumn]
}

struct NoteRow {
	steps []string @[laravel.db.JsonColumn]
}

fn json_column_cases() []Case {
	return [
		Case{'JSON columns bind, scan and encode their value', json_columns_bind_and_scan},
		Case{'JSON columns reject invalid JSON', json_columns_reject_invalid_json},
	]
}

fn json_columns_bind_and_scan(ctx context.Context) ! {
	create(ctx, 'jsontest_accounts', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.json('steps')
		table.jsonb('preferences').nullable()
	})!
	defer {
		drop(ctx, 'jsontest_accounts')
	}
	accounts := db.table('jsontest_accounts')
	accounts.insert_many(ctx, [
		{
			'name':        db.Value('taylor')
			'steps':       db.json(['Log in', 'Open "Billing"'])
			'preferences': db.json(Preferences{
				theme:  'dark'
				digest: true
			})
		},
		{
			'name':        db.Value('abigail')
			'steps':       db.json([]string{})
			'preferences': db.null
		},
	])!

	dark := accounts.where('preferences->theme', '=', 'dark').pluck[string](ctx, 'name')!
	check(dark == ['taylor'], 'the accounts whose preferences->theme is dark are ${dark}, want [taylor]')!

	found := accounts.order_by('id').get[Account](ctx)!
	check(found.len == 2, 'got ${found.len} accounts, want 2')!
	taylor := found[0]
	second := found[1]
	preferences := taylor.preferences or { return error("taylor's preferences scan as none") }
	check(taylor.steps == ['Log in', 'Open "Billing"'] && preferences.theme == 'dark'
		&& preferences.digest, 'taylor scans as ${taylor.steps} and ${preferences}')!
	no_preferences := if _ := second.preferences { false } else { true }
	check(second.steps.len == 0 && no_preferences, 'abigail scans as ${second.steps} and ${second.preferences}, want an empty list and none')!
}

fn json_columns_reject_invalid_json(ctx context.Context) ! {
	create(ctx, 'jsontest_notes', fn (mut table schema.Blueprint) {
		table.id()
		table.text('steps')
	})!
	defer {
		drop(ctx, 'jsontest_notes')
	}
	db.exec(ctx, 'insert into jsontest_notes (steps) values (?)', 'not json')!
	if _ := db.select_one[NoteRow](ctx, 'select steps from jsontest_notes') {
		return error("scanning text that isn't JSON succeeded")
	}
}
