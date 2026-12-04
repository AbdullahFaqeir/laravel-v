module db

import encoding.binary
import json2
import math

// where_vector_similar_to keeps rows whose vector column is at least as
// similar to an embedding as min_similarity, from 0 to 1 by cosine
// similarity, and sorts them nearest first:
//
//	q.where_vector_similar_to('embedding', embedding, 0.4).limit(10)
//
// Vectors run on PostgreSQL with pgvector and on MariaDB 11.7 or later.
pub fn (q Query) where_vector_similar_to(column string, embedding []f32, min_similarity f64) Query {
	distance := vector_distance(column, embedding)
	similar := q.custom('and', fn [distance, min_similarity] (dialect Dialect) !Expr {
		expr := distance(dialect)!
		mut args := expr.args.clone()
		args << Value(1 - min_similarity)
		return Expr{
			sql:  expr.sql + ' <= ?'
			args: args
		}
	})
	return similar.ordered(Order{
		build: distance
	})
}

// order_by_vector_distance sorts rows by the cosine distance of a vector
// column from an embedding, nearest first.
pub fn (q Query) order_by_vector_distance(column string, embedding []f32) Query {
	return q.ordered(Order{
		build: vector_distance(column, embedding)
	})
}

fn vector_distance(column string, embedding []f32) Build {
	components := Vector{
		components: embedding.clone()
	}
	return fn [column, components] (dialect Dialect) !Expr {
		value := vector_value(dialect, components)!
		if dialect == .postgres {
			return Expr{
				sql:  '(${quote(dialect, column)} <=> ${value.sql})'
				args: value.args
			}
		}
		return Expr{
			sql:  'vec_distance_cosine(${quote(dialect, column)}, ${value.sql})'
			args: value.args
		}
	}
}

// vector_value writes a vector as the database reads one.
fn vector_value(dialect Dialect, v Vector) !Expr {
	return match dialect {
		.postgres {
			Expr{
				sql:  '?::vector'
				args: [Value(v.text())]
			}
		}
		.mariadb {
			Expr{
				sql:  'vec_fromtext(?)'
				args: [Value(v.text())]
			}
		}
		else {
			vector_error(dialect)
		}
	}
}

fn vector_error(dialect Dialect) IError {
	return error('db: vectors run on PostgreSQL with pgvector and on MariaDB 11.7 or later, not ${dialect}')
}

// to_vector reads a vector column's value: the text PostgreSQL returns,
// or the bytes MariaDB does.
pub fn to_vector(column string, v Value) ![]f32 {
	match v {
		string {
			return json2.decode[[]f32](v) or {
				return error('db: "${v}" isn\'t a vector: ${err.msg()}')
			}
		}
		[]u8 {
			if v.len % 4 != 0 {
				return error("db: a vector of ${v.len} bytes isn't a whole number of floats")
			}
			mut components := []f32{cap: v.len / 4}
			for i := 0; i < v.len; i += 4 {
				components << math.f32_from_bits(binary.little_endian_u32_at(v, i))
			}
			return components
		}
		else {}
	}
	return mismatch(column, v, '[]f32')
}
