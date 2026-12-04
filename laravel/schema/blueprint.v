module schema

import laravel.db
import laravel.str

// Blueprint collects the columns, indexes and changes of one table. The
// function you pass to create or alter receives one.
@[heap]
pub struct Blueprint {
mut:
	table          string
	dialect        db.Dialect
	creating       bool
	commands       []&Command
	time_precision int
	is_temporary   bool
	table_engine   string
	table_charset  string
	table_collate  string
	has_comment    bool
	table_comment  string
	problem        string
}

enum CommandKind {
	add_column
	change_column
	rename_column
	drop_column
	add_index
	add_foreign
	drop_primary
	drop_index
	drop_foreign
	rename_index
	table_comment
	add_check
	drop_check
}

@[heap]
struct Command {
mut:
	kind      CommandKind
	column    &Column     = unsafe { nil }
	index     &Index      = unsafe { nil }
	foreign   &ForeignKey = unsafe { nil }
	columns   []string
	name      string
	to        string
	condition string
	instant   bool
	locking   TableLock
}

fn (mut b Blueprint) add(command &Command) {
	b.commands << command
}

fn (mut b Blueprint) fail(problem string) {
	if b.problem == '' {
		b.problem = problem
	}
}

fn (b &Blueprint) mysql() bool {
	return b.dialect in [.mysql, .mariadb]
}

// temporary makes the table one that lasts only for the connection.
pub fn (mut b Blueprint) temporary() {
	b.is_temporary = true
}

// engine sets the table's storage engine, on MySQL and MariaDB.
pub fn (mut b Blueprint) engine(engine string) {
	b.table_engine = engine
}

// charset sets the table's default character set, on MySQL and MariaDB.
pub fn (mut b Blueprint) charset(charset string) {
	b.table_charset = charset
}

// collation sets the table's default collation, on MySQL and MariaDB.
pub fn (mut b Blueprint) collation(collation string) {
	b.table_collate = collation
}

// comment describes the table, on PostgreSQL, MySQL and MariaDB.
pub fn (mut b Blueprint) comment(comment string) {
	b.has_comment = true
	b.table_comment = comment
	if !b.creating {
		b.add(&Command{
			kind: .table_comment
		})
	}
}

fn (mut b Blueprint) column(kind ColumnKind, name string) &Column {
	mut c := &Column{
		blueprint: b
		kind:      kind
		name:      name
	}
	if kind in [.time, .time_tz, .date_time, .timestamp] {
		c.digits = b.time_precision
	}
	b.add(&Command{
		kind:   .add_column
		column: c
	})
	return c
}

// id adds an auto-incrementing 64-bit primary key named id.
pub fn (mut b Blueprint) id() &Column {
	return b.big_increments('id')
}

pub fn (mut b Blueprint) increments(name string) &Column {
	return b.integer(name).unsigned().auto_increment()
}

pub fn (mut b Blueprint) big_increments(name string) &Column {
	return b.big_integer(name).unsigned().auto_increment()
}

pub fn (mut b Blueprint) medium_increments(name string) &Column {
	return b.medium_integer(name).unsigned().auto_increment()
}

pub fn (mut b Blueprint) small_increments(name string) &Column {
	return b.small_integer(name).unsigned().auto_increment()
}

pub fn (mut b Blueprint) tiny_increments(name string) &Column {
	return b.tiny_integer(name).unsigned().auto_increment()
}

pub fn (mut b Blueprint) integer(name string) &Column {
	return b.column(.integer, name)
}

pub fn (mut b Blueprint) big_integer(name string) &Column {
	return b.column(.big_integer, name)
}

pub fn (mut b Blueprint) medium_integer(name string) &Column {
	return b.column(.medium_integer, name)
}

pub fn (mut b Blueprint) small_integer(name string) &Column {
	return b.column(.small_integer, name)
}

pub fn (mut b Blueprint) tiny_integer(name string) &Column {
	return b.column(.tiny_integer, name)
}

pub fn (mut b Blueprint) float(name string) &Column {
	mut c := b.column(.float, name)
	c.digits = 53
	return c
}

pub fn (mut b Blueprint) double(name string) &Column {
	return b.column(.double, name)
}

// decimal adds an exact number with a total number of digits, and how
// many of them follow the point.
pub fn (mut b Blueprint) decimal(name string, total int, places int) &Column {
	mut c := b.column(.decimal, name)
	c.total = total
	c.places = places
	return c
}

pub fn (mut b Blueprint) boolean(name string) &Column {
	return b.column(.boolean, name)
}

pub fn (mut b Blueprint) char(name string) &Column {
	mut c := b.column(.char, name)
	c.size = 255
	return c
}

// string adds text of at most 255 characters; length sets another limit.
pub fn (mut b Blueprint) string(name string) &Column {
	mut c := b.column(.string, name)
	c.size = 255
	return c
}

pub fn (mut b Blueprint) tiny_text(name string) &Column {
	return b.column(.tiny_text, name)
}

pub fn (mut b Blueprint) text(name string) &Column {
	return b.column(.text, name)
}

pub fn (mut b Blueprint) medium_text(name string) &Column {
	return b.column(.medium_text, name)
}

pub fn (mut b Blueprint) long_text(name string) &Column {
	return b.column(.long_text, name)
}

// enumeration adds a column that holds one of the values given. (`enum`
// is a V keyword.)
pub fn (mut b Blueprint) enumeration(name string, values ...string) &Column {
	if values.len == 0 {
		b.fail('schema: the enum column `${name}` needs at least one value')
	}
	mut c := b.column(.enumeration, name)
	c.values = values.clone()
	return c
}

pub fn (mut b Blueprint) json(name string) &Column {
	return b.column(.json, name)
}

pub fn (mut b Blueprint) jsonb(name string) &Column {
	return b.column(.jsonb, name)
}

pub fn (mut b Blueprint) date(name string) &Column {
	return b.column(.date, name)
}

pub fn (mut b Blueprint) time(name string) &Column {
	return b.column(.time, name)
}

// time_tz adds a time of day with a time zone, on PostgreSQL.
pub fn (mut b Blueprint) time_tz(name string) &Column {
	return b.column(.time_tz, name)
}

pub fn (mut b Blueprint) date_time(name string) &Column {
	return b.column(.date_time, name)
}

pub fn (mut b Blueprint) timestamp(name string) &Column {
	return b.column(.timestamp, name)
}

pub fn (mut b Blueprint) year(name string) &Column {
	return b.column(.year, name)
}

pub fn (mut b Blueprint) binary(name string) &Column {
	return b.column(.binary, name)
}

// after places the columns a function adds after a column, in order, on
// MySQL and MariaDB.
pub fn (mut b Blueprint) after(column string, add fn (mut table Blueprint)) {
	start := b.commands.len
	add(mut b)
	mut previous := column
	for command in b.commands[start..] {
		if command.kind != .add_column {
			continue
		}
		mut added := command.column
		if added.placed_after == '' && !added.is_first {
			added.placed_after = previous
		}
		previous = added.name
	}
}

pub fn (mut b Blueprint) uuid(name string) &Column {
	return b.column(.uuid, name)
}

pub fn (mut b Blueprint) ulid(name string) &Column {
	mut c := b.column(.char, name)
	c.size = 26
	return c
}

pub fn (mut b Blueprint) ip_address(name string) &Column {
	return b.column(.ip_address, name)
}

pub fn (mut b Blueprint) mac_address(name string) &Column {
	return b.column(.mac_address, name)
}

// set adds a column that holds any of the values given, on MySQL and
// MariaDB.
pub fn (mut b Blueprint) set(name string, values ...string) &Column {
	if !b.mysql() {
		b.fail('schema: the set column `${name}` runs on MySQL and MariaDB, not ${b.dialect}: use a JSON column')
	}
	if values.len == 0 {
		b.fail('schema: the set column `${name}` needs at least one value')
	}
	mut c := b.column(.set, name)
	c.values = values.clone()
	return c
}

// vector adds a column of embeddings with a number of dimensions, on
// PostgreSQL with pgvector and on MariaDB 11.7 or later.
pub fn (mut b Blueprint) vector(name string, dimensions int) &Column {
	if b.dialect !in [.postgres, .mariadb] {
		b.fail("schema: the vector column `${name}` can't be created: vectors run on PostgreSQL with pgvector and on MariaDB 11.7 or later, not ${b.dialect}")
	}
	if dimensions < 1 {
		b.fail('schema: the vector column `${name}` needs at least one dimension')
	}
	mut c := b.column(.vector, name)
	c.size = dimensions
	return c
}

pub fn (mut b Blueprint) geometry(name string) &Column {
	return b.column(.geometry, name)
}

pub fn (mut b Blueprint) geography(name string) &Column {
	return b.column(.geography, name)
}

// morphs adds name_type and name_id, for a row that belongs to a row of
// any table, and an index on the pair.
pub fn (mut b Blueprint) morphs(name string) {
	b.morph_columns(name, .id, false)
}

pub fn (mut b Blueprint) nullable_morphs(name string) {
	b.morph_columns(name, .id, true)
}

pub fn (mut b Blueprint) uuid_morphs(name string) {
	b.morph_columns(name, .uuid, false)
}

pub fn (mut b Blueprint) nullable_uuid_morphs(name string) {
	b.morph_columns(name, .uuid, true)
}

pub fn (mut b Blueprint) ulid_morphs(name string) {
	b.morph_columns(name, .ulid, false)
}

pub fn (mut b Blueprint) nullable_ulid_morphs(name string) {
	b.morph_columns(name, .ulid, true)
}

enum MorphKey {
	id
	uuid
	ulid
}

fn (mut b Blueprint) morph_columns(name string, key MorphKey, nullable bool) {
	mut kind := b.string(name + '_type')
	mut id := match key {
		.id { b.foreign_id(name + '_id') }
		.uuid { b.uuid(name + '_id') }
		.ulid { b.ulid(name + '_id') }
	}
	if nullable {
		kind.nullable()
		id.nullable()
	}
	b.index(name + '_type', name + '_id')
}

// foreign_id adds an unsigned 64-bit column for another table's id:
// table.foreign_id('user_id').constrained().cascade_on_delete().
pub fn (mut b Blueprint) foreign_id(name string) &Column {
	return b.big_integer(name).unsigned()
}

pub fn (mut b Blueprint) foreign_uuid(name string) &Column {
	return b.uuid(name)
}

pub fn (mut b Blueprint) foreign_ulid(name string) &Column {
	return b.ulid(name)
}

// timestamps adds nullable created_at and updated_at columns.
pub fn (mut b Blueprint) timestamps() {
	b.timestamp('created_at').nullable()
	b.timestamp('updated_at').nullable()
}

// soft_deletes adds a nullable deleted_at column.
pub fn (mut b Blueprint) soft_deletes() {
	b.timestamp('deleted_at').nullable()
}

pub fn (mut b Blueprint) remember_token() {
	b.string('remember_token').length(100).nullable()
}

pub fn (mut b Blueprint) primary(columns ...string) &Index {
	return b.add_index(.primary, columns)
}

pub fn (mut b Blueprint) unique(columns ...string) &Index {
	return b.add_index(.unique, columns)
}

pub fn (mut b Blueprint) index(columns ...string) &Index {
	return b.add_index(.plain, columns)
}

// full_text adds an index for full-text search of the columns, which
// db.FullText searches. SQLite has none.
pub fn (mut b Blueprint) full_text(columns ...string) &Index {
	if b.dialect == .sqlite {
		b.fail("schema: the full-text index on `${b.table}` can't be created: full-text indexes run on PostgreSQL, MySQL, and MariaDB, not SQLite")
	}
	return b.add_index(.full_text, columns)
}

pub fn (mut b Blueprint) spatial_index(columns ...string) &Index {
	if b.dialect == .sqlite {
		b.fail("schema: the spatial index on `${b.table}` can't be created: spatial indexes don't run on SQLite")
	}
	return b.add_index(.spatial, columns)
}

// vector_index adds an index for nearest-neighbour search of a vector
// column, by cosine distance.
pub fn (mut b Blueprint) vector_index(column string) &Index {
	if b.dialect !in [.postgres, .mariadb] {
		b.fail("schema: the vector index on `${b.table}` can't be created: vectors run on PostgreSQL with pgvector and on MariaDB 11.7 or later, not ${b.dialect}")
	}
	return b.add_index(.vector, [column])
}

// check adds a constraint that every row must satisfy:
// table.check('prices_price_check', 'price >= 0'). The condition is
// written into the statement, so never build it from user input.
pub fn (mut b Blueprint) check(name string, condition string) {
	b.add(&Command{
		kind:      .add_check
		name:      name
		condition: condition
	})
}

fn (mut b Blueprint) add_index(kind IndexKind, columns []string) &Index {
	if columns.len == 0 {
		b.fail('schema: an index on `${b.table}` needs at least one column')
	}
	index := &Index{
		kind:      kind
		columns:   columns.clone()
		its_name:  index_name(b.table, kind.suffix(), columns)
	}
	b.add(&Command{
		kind:  .add_index
		index: index
	})
	return index
}

// index_name returns the name an index gets when you don't name it: the
// table, the columns and the kind, as Laravel names one.
pub fn index_name(table string, kind string, columns []string) string {
	return (table + '_' + columns.join('_') + '_' + kind).to_lower().replace('-', '_').replace('.',
		'_')
}

// foreign adds a foreign key on columns:
// table.foreign('user_id').references('users').cascade_on_delete().
pub fn (mut b Blueprint) foreign(columns ...string) &ForeignKey {
	fk := &ForeignKey{
		columns:  columns.clone()
		its_name: index_name(b.table, 'foreign', columns)
	}
	b.add(&Command{
		kind:    .add_foreign
		foreign: fk
	})
	return fk
}

pub fn (mut b Blueprint) rename_column(from string, to string) {
	b.add(&Command{
		kind: .rename_column
		name: from
		to:   to
	})
}

// DroppedColumns sets how MySQL and MariaDB drop columns.
@[heap]
pub struct DroppedColumns {
mut:
	command &Command = unsafe { nil }
}

// instant drops the columns without rebuilding the table, where MySQL can.
pub fn (mut d DroppedColumns) instant() &DroppedColumns {
	d.command.instant = true
	return d
}

// lock sets how much of the table is locked while the columns are dropped.
pub fn (mut d DroppedColumns) lock(mode TableLock) &DroppedColumns {
	d.command.locking = mode
	return d
}

pub fn (mut b Blueprint) drop_column(columns ...string) &DroppedColumns {
	command := &Command{
		kind:    .drop_column
		columns: columns.clone()
	}
	b.add(command)
	return &DroppedColumns{
		command: command
	}
}

pub fn (mut b Blueprint) drop_timestamps() {
	b.drop_column('created_at', 'updated_at')
}

pub fn (mut b Blueprint) drop_soft_deletes() {
	b.drop_column('deleted_at')
}

pub fn (mut b Blueprint) drop_remember_token() {
	b.drop_column('remember_token')
}

pub fn (mut b Blueprint) drop_primary() {
	b.add(&Command{
		kind: .drop_primary
	})
}

fn (mut b Blueprint) drop_an_index(name string, kind IndexKind) {
	b.add(&Command{
		kind:  .drop_index
		name:  name
		index: &Index{
			kind: kind
		}
	})
}

// drop_unique drops a unique index by its name, such as users_email_unique.
pub fn (mut b Blueprint) drop_unique(name string) {
	b.drop_an_index(name, .unique)
}

pub fn (mut b Blueprint) drop_index(name string) {
	b.drop_an_index(name, .plain)
}

pub fn (mut b Blueprint) drop_full_text(name string) {
	b.drop_an_index(name, .full_text)
}

pub fn (mut b Blueprint) drop_spatial_index(name string) {
	b.drop_an_index(name, .spatial)
}

pub fn (mut b Blueprint) drop_vector_index(name string) {
	b.drop_an_index(name, .vector)
}

pub fn (mut b Blueprint) drop_check(name string) {
	b.add(&Command{
		kind: .drop_check
		name: name
	})
}

// drop_morphs drops the columns and the index that morphs added.
pub fn (mut b Blueprint) drop_morphs(name string) {
	b.drop_index(index_name(b.table, 'index', [name + '_type', name + '_id']))
	b.drop_column(name + '_type', name + '_id')
}

pub fn (mut b Blueprint) rename_index(from string, to string) {
	b.add(&Command{
		kind: .rename_index
		name: from
		to:   to
	})
}

// drop_foreign drops a foreign key by its name, such as
// posts_user_id_foreign.
pub fn (mut b Blueprint) drop_foreign(name string) {
	b.add(&Command{
		kind: .drop_foreign
		name: name
	})
}

// drop_constrained_foreign_id drops a column and the foreign key that
// constrained added to it.
pub fn (mut b Blueprint) drop_constrained_foreign_id(column string) {
	b.drop_foreign(index_name(b.table, 'foreign', [column]))
	b.drop_column(column)
}

// finish adds the indexes that columns asked for, and reports the first
// mistake in the table's definition.
fn (mut b Blueprint) finish() ! {
	mut defined := []&Column{}
	for command in b.commands {
		if command.kind in [.add_column, .change_column] {
			defined << command.column
		}
	}
	for c in defined {
		if c.is_primary {
			b.primary(c.name)
		} else if c.is_unique {
			b.unique(c.name)
		} else if c.is_indexed && c.kind == .vector {
			b.vector_index(c.name)
		} else if c.is_indexed {
			b.index(c.name)
		}
		if c.has_full_text {
			b.full_text(c.name)
		}
		if c.has_spatial {
			b.spatial_index(c.name)
		}
	}
	for command in b.commands {
		if command.kind == .add_foreign && command.foreign.on == '' {
			b.fail('schema: the foreign key `${command.foreign.its_name}` references no table: call references or constrained')
		}
	}
	if b.problem != '' {
		return error(b.problem)
	}
}

enum ColumnKind {
	integer
	big_integer
	medium_integer
	small_integer
	tiny_integer
	float
	double
	decimal
	boolean
	char
	string
	tiny_text
	text
	medium_text
	long_text
	enumeration
	json
	jsonb
	date
	time
	time_tz
	date_time
	timestamp
	year
	binary
	uuid
	ip_address
	mac_address
	set
	geometry
	geography
	vector
}

fn (k ColumnKind) is_integer() bool {
	return k in [.integer, .big_integer, .medium_integer, .small_integer, .tiny_integer]
}

// Column is one column of a blueprint. Its methods change the column and
// return it, to chain.
@[heap]
pub struct Column {
mut:
	blueprint      &Blueprint = unsafe { nil }
	kind           ColumnKind
	name           string
	size           int
	digits         int
	total          int
	places         int
	values         []string
	is_unsigned    bool
	increments     bool
	can_be_null    bool
	has_default    bool
	default_value  db.Value = db.Value(db.Null{})
	current        bool
	current_update bool
	starts_at      i64
	has_comment    bool
	its_comment    string
	its_charset    string
	its_collation  string
	placed_after   string
	is_first       bool
	is_invisible   bool
	stored         string
	virtual        string
	convert_using  string
	is_primary     bool
	is_unique      bool
	is_indexed     bool
	has_full_text  bool
	has_spatial    bool
	is_fixed       bool
	is_instant     bool
	its_lock       TableLock
	changing       bool
}

pub fn (mut c Column) nullable() &Column {
	c.can_be_null = true
	return c
}

// default sets the value a row gets when an insert leaves the column
// out: text, a number, a boolean, or db.raw for an expression.
pub fn (mut c Column) default(value db.Value) &Column {
	match value {
		db.Raw {
			if value.args.len > 0 {
				c.blueprint.fail("schema: the default of `${c.name}` can't have ? placeholders: write its values into the SQL")
			}
		}
		db.Null, string, bool, int, i64, u64, f64 {}
		else {
			c.blueprint.fail('schema: the default of `${c.name}` is a ${value.type_name()}: use a string, a number, a bool, or db.raw')
		}
	}
	c.has_default = value !is db.Null
	c.default_value = value
	return c
}

// use_current makes the current time the default.
pub fn (mut c Column) use_current() &Column {
	c.current = true
	return c
}

// use_current_on_update sets the column to the current time whenever its
// row is updated, on MySQL and MariaDB.
pub fn (mut c Column) use_current_on_update() &Column {
	c.current_update = true
	return c
}

pub fn (mut c Column) unsigned() &Column {
	c.is_unsigned = true
	return c
}

pub fn (mut c Column) auto_increment() &Column {
	c.increments = true
	return c
}

// starting_value sets the first number an auto-incrementing column gives.
pub fn (mut c Column) starting_value(value i64) &Column {
	c.starts_at = value
	return c
}

pub fn (mut c Column) length(length int) &Column {
	c.size = length
	return c
}

// precision sets how many digits of a second a time column keeps, or how
// many bits a float has.
pub fn (mut c Column) precision(precision int) &Column {
	c.digits = precision
	return c
}

pub fn (mut c Column) comment(comment string) &Column {
	c.has_comment = true
	c.its_comment = comment
	return c
}

pub fn (mut c Column) charset(charset string) &Column {
	c.its_charset = charset
	return c
}

pub fn (mut c Column) collation(collation string) &Column {
	c.its_collation = collation
	return c
}

// after places the column after another, on MySQL and MariaDB.
pub fn (mut c Column) after(column string) &Column {
	c.placed_after = column
	return c
}

// first places the column before every other, on MySQL and MariaDB.
pub fn (mut c Column) first() &Column {
	c.is_first = true
	return c
}

// invisible leaves the column out of `select *`, on MySQL and MariaDB.
pub fn (mut c Column) invisible() &Column {
	c.is_invisible = true
	return c
}

// stored_as makes the column one the database computes from an
// expression and stores.
pub fn (mut c Column) stored_as(expression string) &Column {
	c.stored = expression
	return c
}

// virtual_as makes the column one the database computes from an
// expression when it is read.
pub fn (mut c Column) virtual_as(expression string) &Column {
	c.virtual = expression
	return c
}

fn (c &Column) generated() bool {
	return c.stored != '' || c.virtual != ''
}

pub fn (mut c Column) primary() &Column {
	c.is_primary = true
	return c
}

pub fn (mut c Column) unique() &Column {
	c.is_unique = true
	return c
}

pub fn (mut c Column) index() &Column {
	c.is_indexed = true
	return c
}

pub fn (mut c Column) full_text() &Column {
	c.has_full_text = true
	return c
}

pub fn (mut c Column) spatial_index() &Column {
	c.has_spatial = true
	return c
}

// fixed makes a binary column with a length hold exactly that many bytes.
pub fn (mut c Column) fixed() &Column {
	if c.kind != .binary {
		c.blueprint.fail("schema: fixed is for binary columns, but `${c.name}` isn't one")
	}
	c.is_fixed = true
	return c
}

// instant adds or changes the column without rebuilding the table, where
// MySQL can.
pub fn (mut c Column) instant() &Column {
	c.is_instant = true
	return c
}

// lock sets how much of the table is locked while the column is added or
// changed, on MySQL and MariaDB.
pub fn (mut c Column) lock(mode TableLock) &Column {
	c.its_lock = mode
	return c
}

// TableLock is how much of a table MySQL or MariaDB locks during a change.
pub enum TableLock {
	unset
	no_lock
	shared
	exclusive
}

fn algorithm_sql(dialect db.Dialect, instant bool, mode TableLock) string {
	if dialect !in [.mysql, .mariadb] {
		return ''
	}
	mut text := ''
	if instant {
		text += ', algorithm=instant'
	}
	match mode {
		.unset {}
		.no_lock { text += ', lock=none' }
		.shared { text += ', lock=shared' }
		.exclusive { text += ', lock=exclusive' }
	}
	return text
}

// change makes the column's definition replace the one the table has, in
// alter: table.string('name').length(50).nullable().change(). Write the
// whole definition: what you leave out is dropped.
pub fn (mut c Column) change() &Column {
	if c.blueprint.creating {
		c.blueprint.fail("schema: the column `${c.name}` can't change in create, which makes a new table: use alter")
	}
	c.changing = true
	for i, command in c.blueprint.commands {
		if voidptr(command.column) == voidptr(c) {
			c.blueprint.commands[i].kind = .change_column
		}
	}
	return c
}

// using says how PostgreSQL converts the column's values when its type
// changes: table.integer('age').using('age::integer').change().
pub fn (mut c Column) using(expression string) &Column {
	c.convert_using = expression
	return c
}

// constrained adds a foreign key to the table the column is named after:
// user_id references users.id.
pub fn (mut c Column) constrained() &ForeignKey {
	return c.references(table_name(c.name.trim_string_right('_id')))
}

// references adds a foreign key to a table's id, or to the columns given.
pub fn (mut c Column) references(table string, columns ...string) &ForeignKey {
	mut fk := c.blueprint.foreign(c.name)
	return fk.references(table, ...columns)
}

enum IndexKind {
	primary
	unique
	plain
	full_text
	spatial
	vector
}

fn (k IndexKind) suffix() string {
	return match k {
		.primary { 'primary' }
		.unique { 'unique' }
		.plain { 'index' }
		.full_text { 'fulltext' }
		.spatial { 'spatialindex' }
		.vector { 'vectorindex' }
	}
}

// Index is one index of a blueprint.
@[heap]
pub struct Index {
mut:
	kind          IndexKind
	columns       []string
	its_name      string
	its_algorithm string
	is_online     bool
	its_language  string
	its_lock      TableLock
}

// name gives the index a name of your choosing.
pub fn (mut i Index) name(name string) &Index {
	i.its_name = name
	return i
}

// algorithm sets the index's type, such as hash or btree.
pub fn (mut i Index) algorithm(algorithm string) &Index {
	i.its_algorithm = algorithm
	return i
}

// language sets the PostgreSQL text search configuration of a full-text
// index, which is english when you name none.
pub fn (mut i Index) language(language string) &Index {
	i.its_language = language
	return i
}

// online builds the index without locking the table against writes, on
// PostgreSQL. It can't run in a transaction: mark the migration
// no_transaction.
pub fn (mut i Index) online() &Index {
	i.is_online = true
	return i
}

pub fn (mut i Index) lock(mode TableLock) &Index {
	i.its_lock = mode
	return i
}

// ForeignKey is one foreign key of a blueprint.
@[heap]
pub struct ForeignKey {
mut:
	columns       []string
	on            string
	refs          []string
	on_delete     string
	on_update     string
	its_name      string
	is_deferrable bool
	its_lock      TableLock
}

// references names the table, and the columns when they aren't id.
pub fn (mut f ForeignKey) references(table string, columns ...string) &ForeignKey {
	f.on = table
	f.refs = if columns.len == 0 { ['id'] } else { columns.clone() }
	return f
}

pub fn (mut f ForeignKey) name(name string) &ForeignKey {
	f.its_name = name
	return f
}

pub fn (mut f ForeignKey) cascade_on_delete() &ForeignKey {
	f.on_delete = 'cascade'
	return f
}

pub fn (mut f ForeignKey) restrict_on_delete() &ForeignKey {
	f.on_delete = 'restrict'
	return f
}

pub fn (mut f ForeignKey) null_on_delete() &ForeignKey {
	f.on_delete = 'set null'
	return f
}

pub fn (mut f ForeignKey) no_action_on_delete() &ForeignKey {
	f.on_delete = 'no action'
	return f
}

pub fn (mut f ForeignKey) cascade_on_update() &ForeignKey {
	f.on_update = 'cascade'
	return f
}

pub fn (mut f ForeignKey) restrict_on_update() &ForeignKey {
	f.on_update = 'restrict'
	return f
}

pub fn (mut f ForeignKey) null_on_update() &ForeignKey {
	f.on_update = 'set null'
	return f
}

pub fn (mut f ForeignKey) no_action_on_update() &ForeignKey {
	f.on_update = 'no action'
	return f
}

// deferrable lets a transaction check the key when it commits, on
// PostgreSQL and SQLite.
pub fn (mut f ForeignKey) deferrable() &ForeignKey {
	f.is_deferrable = true
	return f
}

pub fn (mut f ForeignKey) lock(mode TableLock) &ForeignKey {
	f.its_lock = mode
	return f
}

// table_name returns the table a struct or a column prefix names: Post
// and post are posts.
pub fn table_name(name string) string {
	return str.plural(str.snake(name))
}
