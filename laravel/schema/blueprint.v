// Module schema creates and changes tables with the same code on every
// database:
//
//	schema.create(ctx, 'flights', fn (mut table schema.Blueprint) {
//		table.id()
//		table.string('name')
//		table.timestamps()
//	})!
module schema

import laravel.db
import laravel.str

enum Kind {
	integer
	big_integer
	medium_integer
	small_integer
	tiny_integer
	float
	double
	decimal
	boolean
	fixed
	varchar
	tiny_text
	text
	medium_text
	long_text
	enum_
	json
	jsonb
	date
	time
	date_time
	timestamp
	year
	binary
	uuid
	ip_address
	mac_address
}

fn (k Kind) is_integer() bool {
	return k in [.integer, .big_integer, .medium_integer, .small_integer, .tiny_integer]
}

// Column is one column of a blueprint. Chain modifiers onto it:
// table.string('nickname').length(50).nullable().
@[heap]
pub struct Column {
mut:
	blueprint      &Blueprint = unsafe { nil }
	name           string
	kind           Kind
	can_be_null    bool
	has_default    bool
	default_value  db.Value = db.Value(db.Null{})
	current        bool
	is_unsigned    bool
	auto           bool
	size           int = 255
	total          int = 8
	places         int = 2
	note           string
	allowed        []string
	foreign        &ForeignKey = unsafe { nil }
}

// Index is an index of a blueprint.
@[heap]
pub struct Index {
mut:
	kind    string // primary, unique or index
	columns []string
	label   string
}

// name gives the index a name of your own, in place of
// {table}_{columns}_{kind}.
pub fn (mut i Index) name(name string) &Index {
	i.label = name
	return i
}

// ForeignKey makes the database check that a row's key refers to a row
// that exists.
@[heap]
pub struct ForeignKey {
mut:
	columns    []string
	on_table   string
	on_columns []string
	on_delete  string
	on_update  string
	label      string
}

// Blueprint collects a table's columns, indexes and foreign keys.
@[heap]
pub struct Blueprint {
mut:
	table            string
	columns          []&Column
	indexes          []&Index
	foreigns         []&ForeignKey
	renamed          [][]string // pairs of old and new column names
	dropped          []string
	dropped_indexes  []string
	dropped_foreigns []string
	is_temporary     bool
}

fn (mut b Blueprint) column(name string, kind Kind) &Column {
	mut c := &Column{
		blueprint: b
		name:      name
		kind:      kind
	}
	b.columns << c
	return c
}

// id adds an auto-incrementing big integer primary key named `id`.
pub fn (mut b Blueprint) id() &Column {
	return b.big_increments('id')
}

pub fn (mut b Blueprint) increments(name string) &Column {
	mut c := b.column(name, .integer)
	c.auto = true
	c.is_unsigned = true
	return c
}

pub fn (mut b Blueprint) big_increments(name string) &Column {
	mut c := b.column(name, .big_integer)
	c.auto = true
	c.is_unsigned = true
	return c
}

pub fn (mut b Blueprint) integer(name string) &Column {
	return b.column(name, .integer)
}

pub fn (mut b Blueprint) big_integer(name string) &Column {
	return b.column(name, .big_integer)
}

pub fn (mut b Blueprint) medium_integer(name string) &Column {
	return b.column(name, .medium_integer)
}

pub fn (mut b Blueprint) small_integer(name string) &Column {
	return b.column(name, .small_integer)
}

pub fn (mut b Blueprint) tiny_integer(name string) &Column {
	return b.column(name, .tiny_integer)
}

pub fn (mut b Blueprint) float(name string) &Column {
	return b.column(name, .float)
}

pub fn (mut b Blueprint) double(name string) &Column {
	return b.column(name, .double)
}

// decimal adds an exact decimal with `total` digits, `places` of them
// after the decimal point.
pub fn (mut b Blueprint) decimal(name string, total int, places int) &Column {
	mut c := b.column(name, .decimal)
	c.total = total
	c.places = places
	return c
}

pub fn (mut b Blueprint) boolean(name string) &Column {
	return b.column(name, .boolean)
}

// string adds text of up to 255 characters; set another length with .length(n).
pub fn (mut b Blueprint) string(name string) &Column {
	return b.column(name, .varchar)
}

pub fn (mut b Blueprint) char(name string) &Column {
	return b.column(name, .fixed)
}

pub fn (mut b Blueprint) tiny_text(name string) &Column {
	return b.column(name, .tiny_text)
}

pub fn (mut b Blueprint) text(name string) &Column {
	return b.column(name, .text)
}

pub fn (mut b Blueprint) medium_text(name string) &Column {
	return b.column(name, .medium_text)
}

pub fn (mut b Blueprint) long_text(name string) &Column {
	return b.column(name, .long_text)
}

// enumeration adds text that must be one of the listed values.
pub fn (mut b Blueprint) enumeration(name string, values ...string) &Column {
	mut c := b.column(name, .enum_)
	c.allowed = values.clone()
	return c
}

pub fn (mut b Blueprint) json(name string) &Column {
	return b.column(name, .json)
}

pub fn (mut b Blueprint) jsonb(name string) &Column {
	return b.column(name, .jsonb)
}

pub fn (mut b Blueprint) date(name string) &Column {
	return b.column(name, .date)
}

pub fn (mut b Blueprint) time(name string) &Column {
	return b.column(name, .time)
}

// date_time adds a wall-clock date and time without a time zone.
pub fn (mut b Blueprint) date_time(name string) &Column {
	return b.column(name, .date_time)
}

// timestamp adds a moment in time, which Laravel writes in UTC.
pub fn (mut b Blueprint) timestamp(name string) &Column {
	return b.column(name, .timestamp)
}

// timestamps adds nullable created_at and updated_at timestamps.
pub fn (mut b Blueprint) timestamps() {
	b.timestamp('created_at').nullable()
	b.timestamp('updated_at').nullable()
}

// soft_deletes adds a nullable deleted_at timestamp.
pub fn (mut b Blueprint) soft_deletes() &Column {
	return b.timestamp('deleted_at').nullable()
}

pub fn (mut b Blueprint) year(name string) &Column {
	return b.column(name, .year)
}

pub fn (mut b Blueprint) binary(name string) &Column {
	mut c := b.column(name, .binary)
	c.size = 0
	return c
}

pub fn (mut b Blueprint) uuid(name string) &Column {
	return b.column(name, .uuid)
}

pub fn (mut b Blueprint) ulid(name string) &Column {
	mut c := b.column(name, .fixed)
	c.size = 26
	return c
}

// foreign_id adds a key of another table, ready for .constrained().
pub fn (mut b Blueprint) foreign_id(name string) &Column {
	mut c := b.column(name, .big_integer)
	c.is_unsigned = true
	return c
}

pub fn (mut b Blueprint) foreign_uuid(name string) &Column {
	return b.column(name, .uuid)
}

pub fn (mut b Blueprint) ip_address(name string) &Column {
	return b.column(name, .ip_address)
}

pub fn (mut b Blueprint) mac_address(name string) &Column {
	return b.column(name, .mac_address)
}

// remember_token adds a nullable remember_token of 100 characters.
pub fn (mut b Blueprint) remember_token() &Column {
	return b.string('remember_token').length(100).nullable()
}

// morphs adds {name}_type and {name}_id columns with an index on both.
pub fn (mut b Blueprint) morphs(name string) {
	b.string('${name}_type')
	mut key := b.big_integer('${name}_id')
	key.is_unsigned = true
	b.index('${name}_type', '${name}_id')
}

pub fn (mut b Blueprint) nullable_morphs(name string) {
	b.string('${name}_type').nullable()
	mut key := b.big_integer('${name}_id')
	key.is_unsigned = true
	key.can_be_null = true
	b.index('${name}_type', '${name}_id')
}

// temporary creates a table that only this database session sees.
pub fn (mut b Blueprint) temporary() {
	b.is_temporary = true
}

fn (mut b Blueprint) add_index(kind string, columns []string) &Index {
	mut i := &Index{
		kind:    kind
		columns: columns.clone()
	}
	b.indexes << i
	return i
}

// primary makes one or more columns the primary key.
pub fn (mut b Blueprint) primary(columns ...string) &Index {
	return b.add_index('primary', columns)
}

// unique adds a unique index, which refuses a second row with the same values.
pub fn (mut b Blueprint) unique(columns ...string) &Index {
	return b.add_index('unique', columns)
}

// index adds an index on one or more columns.
pub fn (mut b Blueprint) index(columns ...string) &Index {
	return b.add_index('index', columns)
}

// foreign adds a foreign key on columns the blueprint already defines:
// table.foreign('order_number').references('orders', 'number').
pub fn (mut b Blueprint) foreign(columns ...string) &ForeignKey {
	mut f := &ForeignKey{
		columns: columns.clone()
	}
	b.foreigns << f
	return f
}

// rename_column renames a column of a table that exists.
pub fn (mut b Blueprint) rename_column(from string, to string) {
	b.renamed << [from, to]
}

// drop_column deletes columns and their values.
pub fn (mut b Blueprint) drop_column(names ...string) {
	b.dropped << names
}

// drop_index drops an index by its name, such as users_team_id_index.
pub fn (mut b Blueprint) drop_index(name string) {
	b.dropped_indexes << name
}

// drop_unique drops a unique index by its name, such as users_email_unique.
pub fn (mut b Blueprint) drop_unique(name string) {
	b.dropped_indexes << name
}

// drop_foreign drops a foreign key by its name, such as posts_user_id_foreign.
pub fn (mut b Blueprint) drop_foreign(name string) {
	b.dropped_foreigns << name
}

// drop_timestamps drops created_at and updated_at.
pub fn (mut b Blueprint) drop_timestamps() {
	b.dropped << ['created_at', 'updated_at']
}

// nullable allows NULL. Columns are `not null` unless you say otherwise.
pub fn (mut c Column) nullable() &Column {
	c.can_be_null = true
	return c
}

// default sets the value an insert gets when it leaves the column out: a
// string, a number, a bool, or SQL from db.raw, such as db.raw('(current_date)').
pub fn (mut c Column) default(value db.Value) &Column {
	c.has_default = true
	c.default_value = value
	return c
}

// use_current defaults a date or time column to the current time.
pub fn (mut c Column) use_current() &Column {
	c.current = true
	return c
}

// unsigned makes a number unsigned on MySQL and MariaDB.
pub fn (mut c Column) unsigned() &Column {
	c.is_unsigned = true
	return c
}

// auto_increment makes an integer auto-incrementing, and so the primary key.
pub fn (mut c Column) auto_increment() &Column {
	c.auto = true
	return c
}

// length sets the length of a string, char or binary column.
pub fn (mut c Column) length(n int) &Column {
	c.size = n
	return c
}

// comment adds a comment on PostgreSQL, MySQL and MariaDB.
pub fn (mut c Column) comment(text string) &Column {
	c.note = text
	return c
}

// primary makes the column the primary key.
pub fn (mut c Column) primary() &Column {
	c.blueprint.add_index('primary', [c.name])
	return c
}

// unique adds a unique index on the column.
pub fn (mut c Column) unique() &Column {
	c.blueprint.add_index('unique', [c.name])
	return c
}

// index adds an index on the column.
pub fn (mut c Column) index() &Column {
	c.blueprint.add_index('index', [c.name])
	return c
}

fn (mut c Column) key() &ForeignKey {
	if c.foreign == unsafe { nil } {
		mut f := &ForeignKey{
			columns: [c.name]
		}
		c.blueprint.foreigns << f
		c.foreign = f
	}
	return c.foreign
}

// constrained adds a foreign key that finds its table from the column's
// name: user_id references id on users.
pub fn (mut c Column) constrained() &Column {
	mut f := c.key()
	f.on_table = str.plural(c.name.trim_string_right('_id'))
	f.on_columns = ['id']
	return c
}

// references adds a foreign key to a table you name, and to a column other
// than id when you give one: .references('teams', 'uuid').
pub fn (mut c Column) references(table string, column ...string) &Column {
	mut f := c.key()
	f.on_table = table
	f.on_columns = if column.len > 0 { column.clone() } else { ['id'] }
	return c
}

pub fn (mut c Column) cascade_on_delete() &Column {
	mut f := c.key()
	f.on_delete = 'cascade'
	return c
}

pub fn (mut c Column) restrict_on_delete() &Column {
	mut f := c.key()
	f.on_delete = 'restrict'
	return c
}

pub fn (mut c Column) null_on_delete() &Column {
	mut f := c.key()
	f.on_delete = 'set null'
	return c
}

pub fn (mut c Column) cascade_on_update() &Column {
	mut f := c.key()
	f.on_update = 'cascade'
	return c
}

pub fn (mut c Column) restrict_on_update() &Column {
	mut f := c.key()
	f.on_update = 'restrict'
	return c
}

// references names the table and columns a foreign key refers to.
pub fn (mut f ForeignKey) references(table string, columns ...string) &ForeignKey {
	f.on_table = table
	f.on_columns = if columns.len > 0 { columns.clone() } else { ['id'] }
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

pub fn (mut f ForeignKey) cascade_on_update() &ForeignKey {
	f.on_update = 'cascade'
	return f
}

// name gives the foreign key a name of your own, in place of
// {table}_{columns}_foreign.
pub fn (mut f ForeignKey) name(name string) &ForeignKey {
	f.label = name
	return f
}
