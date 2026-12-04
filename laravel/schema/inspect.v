module schema

import context
import laravel.db

// TableInfo describes a table of the database.
pub struct TableInfo {
pub:
	name string
	// schema is the PostgreSQL schema or the MySQL database that holds
	// the table, and main on SQLite.
	schema string
}

// ViewInfo describes a view.
pub struct ViewInfo {
pub:
	name       string
	schema     string
	definition string
}

// ColumnInfo describes a column as the database reports it.
pub struct ColumnInfo {
pub:
	name string
	// type_name is the column's type in the database's own words, such
	// as varchar(255) or character varying(255).
	type_name string
	nullable  bool
	// default is the default's SQL, or none when the column has none.
	default        ?string
	auto_increment bool
	comment        string
}

// IndexInfo describes an index.
pub struct IndexInfo {
pub:
	name    string
	columns []string
	unique  bool
	primary bool
}

// ForeignKeyInfo describes a foreign key.
pub struct ForeignKeyInfo {
pub:
	name            string
	columns         []string
	foreign_schema  string
	foreign_table   string
	foreign_columns []string
	// on_update and on_delete are in lower case: cascade, restrict, set
	// null, set default or no action.
	on_update string
	on_delete string
}

// TypeInfo describes a type a PostgreSQL database defines.
pub struct TypeInfo {
pub:
	name   string
	schema string
	// kind is base, composite, domain, enum, range or multirange.
	kind string
}

// tables lists the database's tables, by name.
pub fn tables(given context.Context) ![]TableInfo {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	return match db.dialect_of(ctx)! {
		.postgres {
			db.select[TableInfo](ctx, "select c.relname as name, n.nspname as schema from pg_class c join pg_namespace n on n.oid = c.relnamespace
			where c.relkind in ('r', 'p') and n.nspname = any(current_schemas(false)) order by n.nspname, c.relname")!
		}
		.mysql, .mariadb {
			db.select[TableInfo](ctx, "select table_name as `name`, table_schema as `schema` from information_schema.tables where table_schema = database() and table_type in ('BASE TABLE', 'SYSTEM VERSIONED') order by table_name")!
		}
		.sqlite {
			db.select[TableInfo](ctx, "select name, schema from pragma_table_list where schema = 'main' and type in ('table', 'virtual')
			and name not like 'sqlite\\_%' escape '\\' order by name")!
		}
	}
}

// table_names lists the names of the database's tables.
pub fn table_names(given context.Context) ![]string {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	return tables(ctx)!.map(it.name)
}

// views lists the database's views.
pub fn views(given context.Context) ![]ViewInfo {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	return match db.dialect_of(ctx)! {
		.postgres {
			db.select[ViewInfo](ctx, 'select viewname as name, schemaname as schema, definition from pg_views
			where schemaname = any(current_schemas(false)) order by schemaname, viewname')!
		}
		.mysql, .mariadb {
			db.select[ViewInfo](ctx, 'select table_name as `name`, table_schema as `schema`, view_definition as `definition` from information_schema.views where table_schema = database() order by table_name')!
		}
		.sqlite {
			db.select[ViewInfo](ctx, "select name, 'main' as schema, sql as definition from sqlite_master where type = 'view' order by name")!
		}
	}
}

// types lists the types a PostgreSQL database defines.
pub fn types(given context.Context) ![]TypeInfo {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	if db.dialect_of(ctx)! != .postgres {
		return error('schema: only PostgreSQL has user-defined types')
	}
	return db.select[TypeInfo](ctx, "select t.typname as name, n.nspname as schema,
		case t.typtype when 'b' then 'base' when 'c' then 'composite' when 'd' then 'domain' when 'e' then 'enum' when 'r' then 'range' else 'multirange' end as kind
		from pg_type t join pg_namespace n on n.oid = t.typnamespace left join pg_class c on c.oid = t.typrelid
		where (t.typrelid = 0 or c.relkind = 'c') and t.typtype <> 'p'
		and not (t.typinput = 'array_in'::regproc and t.typoutput = 'array_out'::regproc)
		and not exists (select 1 from pg_depend d where d.objid = t.oid and d.deptype = 'e')
		and n.nspname = any(current_schemas(false)) order by n.nspname, t.typname")
}

// columns lists a table's columns, in their order.
pub fn columns(given context.Context, table string) ![]ColumnInfo {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	d := db.dialect_of(ctx)!
	return match d {
		.postgres {
			db.select[ColumnInfo](ctx, "select a.attname as name, format_type(a.atttypid, a.atttypmod) as type_name,
			not a.attnotnull as nullable, case when a.attgenerated = '' then pg_get_expr(d.adbin, d.adrelid) end as default,
			(a.attidentity <> '' or coalesce(pg_get_expr(d.adbin, d.adrelid) like 'nextval(%', false)) as auto_increment,
			coalesce(col_description(a.attrelid, a.attnum), '') as comment
			from pg_attribute a left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
			where a.attrelid = to_regclass(?) and a.attnum > 0 and not a.attisdropped order by a.attnum",
				db.quote(d, table))!
		}
		.mysql, .mariadb {
			db.select[ColumnInfo](ctx, "select column_name as `name`, column_type as `type_name`, (is_nullable = 'YES') as `nullable`, column_default as `default`, (extra like '%auto_increment%') as `auto_increment`, column_comment as `comment` from information_schema.columns where table_schema = database() and table_name = ? order by ordinal_position",
				table)!
		}
		.sqlite {
			db.select[ColumnInfo](ctx, "select name, type as type_name, (\"notnull\" = 0) as nullable, dflt_value as \"default\",
			(pk = 1 and lower(type) = 'integer' and (select sql from sqlite_master where type = 'table' and name = ? collate nocase) like '%autoincrement%') as auto_increment,
			'' as comment from pragma_table_xinfo(?) where hidden <> 1 order by cid",
				table, table)!
		}
	}
}

// column_names lists the names of a table's columns, in their order.
pub fn column_names(given context.Context, table string) ![]string {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	return columns(ctx, table)!.map(it.name)
}

struct IndexRow {
	name    string
	columns string
	unique  bool
	primary bool
}

fn split_list(list string) []string {
	return if list == '' { []string{} } else { list.split(',') }
}

// indexes lists a table's indexes, the primary key's among them.
pub fn indexes(given context.Context, table string) ![]IndexInfo {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	d := db.dialect_of(ctx)!
	found := match d {
		.postgres {
			db.select[IndexRow](ctx, "select ic.relname as name, coalesce((select string_agg(a.attname, ',' order by k.position)
			from unnest(i.indkey::int2[]) with ordinality as k(attnum, position)
			join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum), '') as columns,
			i.indisunique as unique, i.indisprimary as primary
			from pg_index i join pg_class ic on ic.oid = i.indexrelid where i.indrelid = to_regclass(?) order by ic.relname",
				db.quote(d, table))!
		}
		.mysql, .mariadb {
			db.select[IndexRow](ctx, "select index_name as `name`, group_concat(column_name order by seq_in_index separator ',') as `columns`, (min(non_unique) = 0) as `unique`, (index_name = 'PRIMARY') as `primary` from information_schema.statistics where table_schema = database() and table_name = ? group by index_name order by index_name",
				table)!
		}
		.sqlite {
			db.select[IndexRow](ctx, "select l.name as name, coalesce((select group_concat(name, ',') from
			(select name from pragma_index_info(l.name) order by seqno)), '') as columns, l.\"unique\" as \"unique\", (l.origin = 'pk') as \"primary\"
			from pragma_index_list(?) l order by l.name",
				table)!
		}
	}
	mut out := []IndexInfo{cap: found.len}
	for row in found {
		out << IndexInfo{
			name:    row.name
			columns: split_list(row.columns)
			unique:  row.unique
			primary: row.primary
		}
	}
	// SQLite keeps no index for an integer primary key, which is the
	// row's own id.
	if d == .sqlite && !out.any(it.primary) {
		key := db.select[string](ctx, 'select name from pragma_table_xinfo(?) where pk > 0 order by pk',
			table)!
		if key.len > 0 {
			out << IndexInfo{
				name:    'primary'
				columns: key
				unique:  true
				primary: true
			}
		}
	}
	return out
}

// has_index reports whether a table has an index of a name, or one on
// exactly the columns given, in their order.
pub fn has_index(given context.Context, table string, name_or_columns ...string) !bool {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	return index_exists(ctx, table, name_or_columns, false)
}

// has_unique is has_index for unique indexes.
pub fn has_unique(given context.Context, table string, name_or_columns ...string) !bool {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	return index_exists(ctx, table, name_or_columns, true)
}

fn index_exists(ctx context.Context, table string, name_or_columns []string, unique bool) !bool {
	for index in indexes(ctx, table)! {
		named := name_or_columns.len == 1 && index.name.to_lower() == name_or_columns[0].to_lower()
		if (named || index.columns == name_or_columns) && (index.unique || !unique) {
			return true
		}
	}
	return false
}

struct ForeignKeyRow {
	name            string
	columns         string
	foreign_schema  string
	foreign_table   string
	foreign_columns string
	on_update       string
	on_delete       string
}

fn postgres_action(column string) string {
	return "case ${column} when 'r' then 'restrict' when 'c' then 'cascade' when 'n' then 'set null' when 'd' then 'set default' else 'no action' end"
}

// foreign_keys lists a table's foreign keys. SQLite keeps no names for
// them.
pub fn foreign_keys(given context.Context, table string) ![]ForeignKeyInfo {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	d := db.dialect_of(ctx)!
	found := match d {
		.postgres {
			db.select[ForeignKeyRow](ctx, "select c.conname as name, string_agg(la.attname, ',' order by k.ord) as columns,
			fn.nspname as foreign_schema, fc.relname as foreign_table, string_agg(fa.attname, ',' order by k.ord) as foreign_columns,
			${postgres_action('c.confupdtype')} as on_update, ${postgres_action('c.confdeltype')} as on_delete
			from pg_constraint c join pg_class fc on fc.oid = c.confrelid join pg_namespace fn on fn.oid = fc.relnamespace
			join lateral unnest(c.conkey) with ordinality as k(num, ord) on true
			join pg_attribute la on la.attrelid = c.conrelid and la.attnum = k.num
			join pg_attribute fa on fa.attrelid = c.confrelid and fa.attnum = c.confkey[k.ord]
			where c.contype = 'f' and c.conrelid = to_regclass(?)
			group by c.conname, fn.nspname, fc.relname, c.confupdtype, c.confdeltype order by c.conname",
				db.quote(d, table))!
		}
		.mysql, .mariadb {
			db.select[ForeignKeyRow](ctx, "select kc.constraint_name as `name`, group_concat(kc.column_name order by kc.ordinal_position separator ',') as `columns`, kc.referenced_table_schema as `foreign_schema`, kc.referenced_table_name as `foreign_table`, group_concat(kc.referenced_column_name order by kc.ordinal_position separator ',') as `foreign_columns`, lower(rc.update_rule) as `on_update`, lower(rc.delete_rule) as `on_delete` from information_schema.key_column_usage kc join information_schema.referential_constraints rc on rc.constraint_schema = kc.constraint_schema and rc.constraint_name = kc.constraint_name where kc.table_schema = database() and kc.table_name = ? and kc.referenced_table_name is not null group by kc.constraint_name, kc.referenced_table_schema, kc.referenced_table_name, rc.update_rule, rc.delete_rule order by kc.constraint_name",
				table)!
		}
		.sqlite {
			db.select[ForeignKeyRow](ctx, "select '' as name, group_concat(\"from\", ',') as columns, 'main' as foreign_schema,
			\"table\" as foreign_table, group_concat(\"to\", ',') as foreign_columns, lower(on_update) as on_update, lower(on_delete) as on_delete
			from (select * from pragma_foreign_key_list(?) order by id desc, seq)
			group by id, \"table\", on_update, on_delete order by id desc",
				table)!
		}
	}
	mut out := []ForeignKeyInfo{cap: found.len}
	for row in found {
		out << ForeignKeyInfo{
			name:            row.name
			columns:         split_list(row.columns)
			foreign_schema:  row.foreign_schema
			foreign_table:   row.foreign_table
			foreign_columns: split_list(row.foreign_columns)
			on_update:       row.on_update
			on_delete:       row.on_delete
		}
	}
	return out
}
