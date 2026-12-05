module gosuite

import context
import laravel.db
import laravel.schema

fn vector_cases() []Case {
	return [
		Case{'vector searches find the nearest rows by direction', vector_searches_find_the_nearest_rows},
	]
}

struct VectorDocument {
	title     string
	embedding []f32
	draft     []f32
}

// mariadb_has_vectors reports whether a MariaDB server is 11.7 or later,
// the first with vectors.
fn mariadb_has_vectors(ctx context.Context) !bool {
	version := db.select_one[string](ctx, 'select version()')!
	parts := version.all_before('-').split('.')
	major := parts[0].int()
	minor := if parts.len > 1 { parts[1].int() } else { 0 }
	return major > 11 || (major == 11 && minor >= 7)
}

fn vector_searches_find_the_nearest_rows(ctx context.Context) ! {
	d := db.dialect_of(ctx)!
	if d in [.sqlite, .mysql] {
		if _ := schema.ensure_vector_extension(ctx) {
			return error('FAILED: ensure_vector_extension worked on ${d}')
		} else {
			check(err.msg().contains('not ${d}'), 'ensure_vector_extension failed with ${err.msg()}, want an error naming ${d}')!
		}
		if _ := schema.create(ctx, 'dbtest_documents', fn (mut table schema.Blueprint) {
			table.vector('embedding', 3)
		})
		{
			return error('FAILED: a vector column was created on ${d}')
		} else {
			check(err.msg().contains('not ${d}'), 'a vector column failed with ${err.msg()}, want an error naming ${d}')!
		}
		if _ := db.table('dbtest_users').where_vector_similar_to('embedding', [f32(1), 0, 0],
			0.5).count(ctx)
		{
			return error('FAILED: a vector search ran on ${d}')
		} else {
			check(err.msg().contains('not ${d}'), 'a vector search failed with ${err.msg()}, want an error naming ${d}')!
		}
		return
	}
	if d == .mariadb && !mariadb_has_vectors(ctx)! {
		eprintln('skipped vectors: this MariaDB is older than 11.7')
		return
	}

	schema.ensure_vector_extension(ctx)!
	create(ctx, 'dbtest_documents', fn (mut table schema.Blueprint) {
		table.id()
		table.string('title')
		table.vector('embedding', 3).index()
		table.vector('draft', 3).nullable()
	})!
	documents := db.table('dbtest_documents')
	documents.insert_many(ctx, [
		db.row({
			'title':     'north'
			'embedding': db.vector([f32(1), 0, 0])
			'draft':     db.null
		}),
		db.row({
			'title':     'northeast'
			'embedding': db.vector([f32(0.75), 0.25, 0])
			'draft':     db.null
		}),
		db.row({
			'title':     'east'
			'embedding': db.vector([f32(0), 1, 0])
			'draft':     db.null
		}),
		db.row({
			'title':     'south'
			'embedding': db.vector([f32(-1), 0, 0])
			'draft':     db.null
		}),
	])!

	// A longer embedding in the same direction is just as similar, so these
	// compare cosines, not distances in space. northeast's similarity to
	// north is 0.949.
	similar := titles(ctx, documents.where_vector_similar_to('embedding', [f32(2), 0, 0],
		0.94))!
	check(similar == ['north', 'northeast'], 'similar at 0.94 = ${similar}, want [north northeast]')!
	closest := titles(ctx, documents.where_vector_similar_to('embedding', [f32(2), 0, 0],
		0.95))!
	check(closest == ['north'], 'similar at 0.95 = ${closest}, want [north]')!
	nearest := titles(ctx, documents.order_by_vector_distance('embedding', [f32(0), 3, 0]).limit(2))!
	check(nearest == ['east', 'northeast'], 'nearest to east = ${nearest}, want [east northeast]')!

	documents.where('title', '=', 'east').update(ctx, {
		'draft': db.vector([f32(0), 0, 0.25])
	})!
	read := documents.order_by('id').get[VectorDocument](ctx)!
	check(read[1].embedding == [f32(0.75), 0.25, 0] && read[1].draft.len == 0, 'northeast read back as ${read[1].embedding} and draft ${read[1].draft}, want [0.75, 0.25, 0] and none')!
	check(read[2].draft == [f32(0), 0, 0.25], "east's updated draft read back as ${read[2].draft}, want [0, 0, 0.25]")!
	again := titles(ctx, documents.where('title', '<>', 'northeast').order_by_vector_distance('embedding',
		read[1].embedding).limit(1))!
	check(again == ['north'], 'nearest to a vector read back = ${again}, want [north]')!

	index := 'dbtest_documents_embedding_vectorindex'
	check(schema.has_index(ctx, 'dbtest_documents', index)!, 'has_index(${index}) = false, want true')!
	schema.alter(ctx, 'dbtest_documents', fn [index] (mut table schema.Blueprint) {
		table.drop_vector_index(index)
	})!
	check(!schema.has_index(ctx, 'dbtest_documents', index)!, 'has_index(${index}) after drop_vector_index = true, want false')!
	schema.drop_if_exists(ctx, 'dbtest_documents')!
}
