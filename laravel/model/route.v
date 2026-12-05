module model

import context
import strconv
import laravel.db
import laravel.meta

// RouteRequest is what from_route reads from a request: its context and
// its route's parameters. A web.Request is one.
pub interface RouteRequest {
	context.Context
	path_value(name string) string
	route_field(param string) string
}

// RouteKeyNamer is a model that a route finds by a column other than its
// id:
//
//	fn (p Post) route_key_name() string {
//		return 'slug'
//	}
pub interface RouteKeyNamer {
	route_key_name() string
}

// from_route finds the model that a route parameter names, by the column
// the route names after a colon ({post:slug}), or the model's route key:
// its id, or the column its route_key_name method names.
//
//	post := model.from_route[Post](r, 'post')!
//
// The parameter is read as the column's field type, and text that can't
// be one, or a key that finds no row, is a NotFoundError: a 404.
pub fn from_route[T](r RouteRequest, param string) !T {
	return query[T]().from_route(r, param)
}

// from_route_by finds the model whose column holds a route parameter.
pub fn from_route_by[T](r RouteRequest, param string, column string) !T {
	return query[T]().from_route_by(r, param, column)
}

// from_route finds the model that a route parameter names among the ones
// the query keeps, so a nested route doesn't find another parent's child:
//
//	post := model.related[Post, User](user, 'posts').from_route(r, 'post')!
pub fn (b Builder[T]) from_route(r RouteRequest, param string) !T {
	column := r.route_field(param)
	if column != '' {
		return b.from_route_by(r, param, column)
	}
	s := schema_of[T]()!
	return b.find_by(r, s.route_key, r.path_value(param))
}

// from_route_by finds the model whose column holds a route parameter,
// among the ones the query keeps.
pub fn (b Builder[T]) from_route_by(r RouteRequest, param string, column string) !T {
	return b.find_by(r, column, r.path_value(param))
}

// find_by returns the model whose column holds text, read as the column's
// field type.
fn (b Builder[T]) find_by(ctx context.Context, column string, text string) !T {
	check_column[T](column)!
	value := parse_column[T](column, text) or {
		return db.NotFoundError{
			table: table_of[T]()
			key:   text
		}
	}
	return b.where(column, '=', value).first(ctx)
}

// route_key returns what a link to a model holds for a route parameter:
// the column the route names, or with column '', the model's route key.
pub fn route_key[T](m T, column string) !db.Value {
	s := schema_of[T]()!
	name := if column != '' { column } else { s.route_key }
	if name !in s.columns {
		return error('model: ${s.shown()} has no ${name} column')
	}
	return db.values_of(m)[name] or { db.null }
}

// route_key_of reads the column a model's route_key_name names, or its
// key column.
fn route_key_of[T](columns []string) !string {
	$if T is RouteKeyNamer {
		holder := []T{len: 1}
		column := holder[0].route_key_name()
		if column !in columns {
			return error('model: ${name_of[T]()}\'s route_key_name names "${column}", which isn\'t one of its columns')
		}
		return column
	}
	return key_column
}

// parse_column reads text as the type of the field that holds a column,
// or returns none for text that can't be one.
fn parse_column[T](column string, text string) ?db.Value {
	holder := []T{len: 1}
	return parse_in(holder[0], column, text)
}

fn parse_in[T](m T, column string, text string) ?db.Value {
	$for field in T.fields {
		$if field.is_embed {
			if value := parse_in(m.$(field.name), column, text) {
				return value
			}
		} $else {
			name := meta.value(field.attrs, 'Column', 'name') or {
				meta.value(field.attrs, 'DefaultColumn', 'name') or { field.name }
			}
			if name == column {
				return parse_as(m.$(field.name), text)
			}
		}
	}
	return none
}

fn parse_as[F](_ F, text string) ?db.Value {
	$if F is $option {
		return parse_option(F{}, text)
	} $else {
		return parse_text[F](text)
	}
}

fn parse_option[B](_ ?B, text string) ?db.Value {
	return parse_text[B](text)
}

// parse_text reads text as a value of type F: a number, a bool, or text.
fn parse_text[F](text string) ?db.Value {
	$if F is string {
		return db.Value(text)
	} $else $if F is i64 {
		return whole_key(text, 64)
	} $else $if F is int || F is i32 {
		return whole_key(text, 32)
	} $else $if F is i16 {
		return whole_key(text, 16)
	} $else $if F is i8 {
		return whole_key(text, 8)
	} $else $if F is u64 || F is u32 || F is u16 || F is u8 {
		if text == '' || text.starts_with('+') {
			return none
		}
		n := strconv.parse_uint(text, 10, 64) or { return none }
		return db.Value(n)
	} $else $if F is f64 || F is f32 {
		n := strconv.atof64(text) or { return none }
		return db.Value(n)
	} $else $if F is bool {
		return match text {
			'1', 'true' { db.Value(true) }
			'0', 'false' { db.Value(false) }
			else { none }
		}
	}
	return db.Value(text)
}
