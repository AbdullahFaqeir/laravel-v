module laravel

import context
import laravel.console
import laravel.search

// nothing_to_do is what search:import, search:flush, search:index and
// search:delete-index print on an engine that keeps no indexes.
fn nothing_to_do(engine string) string {
	return "The `${engine}` engine keeps no indexes, so there's nothing to do."
}

// search_command_error returns err without the search: in front of its
// message, as the console shows it.
fn search_command_error(err IError) IError {
	if err.msg().starts_with('search: ') {
		return error(err.msg().all_after_first('search: '))
	}
	return err
}

fn row_word(n int) string {
	return if n == 1 { 'row' } else { 'rows' }
}

fn (a &Application) searcher() !&search.Searcher {
	return a.searcher or { error('the application has no search') }
}

// search_command runs search:import, search:flush, search:index and
// search:delete-index.
fn (a &Application) search_command(name string, ctx context.Context, mut c console.Console) ! {
	s := a.searcher()!
	match name {
		'search:import' {
			if c.args.len == 0 {
				return error('missing required argument `MODEL`: the searchable model to import, such as Post or models.Post')
			}
			imported := s.import_rows(ctx, c.args[0], c.has_option('fresh')) or {
				return search_command_error(err)
			}
			// The database engine's table is the index, so an import there
			// only embeds the rows.
			rows := '${imported.rows} `${imported.model}` ${row_word(imported.rows)}'
			if imported.skipped {
				c.info(nothing_to_do(imported.engine))
			} else if imported.engine == 'database' && imported.queued {
				c.success('${rows} queued for embedding.')
			} else if imported.engine == 'database' {
				c.success('${rows} embedded.')
			} else if imported.queued {
				c.success('${rows} queued for import into index `${imported.index}`.')
			} else {
				c.success('${rows} imported into index `${imported.index}`.')
			}
		}
		'search:flush' {
			if c.args.len == 0 {
				return error('missing required argument `MODEL`: the searchable model whose index to flush, such as Post or models.Post')
			}
			flushed := s.flush(ctx, c.args[0]) or { return search_command_error(err) }
			if flushed.skipped {
				c.info(nothing_to_do(flushed.engine))
				return
			}
			c.success('Index `${flushed.index}` flushed.')
		}
		'search:index' {
			mut failed := false
			mut message := ''
			synced := s.sync_indexes(ctx, c.args) or {
				failed = true
				message = search_command_error(err).msg()
				if err is search.SyncIndexesError {
					err.done
				} else {
					[]search.SearchResult{}
				}
			}
			for result in synced {
				if result.skipped {
					c.info(nothing_to_do(result.engine))
					if failed {
						return error(message)
					}
					return
				}
				c.success('Index `${result.index}` synced.')
			}
			if failed {
				return error(message)
			}
			if synced.len == 0 {
				c.info("No model is listed in `laravel.Options.searchable`, so there's no index to create.")
			}
		}
		'search:delete-index' {
			if c.args.len == 0 {
				return error("missing required argument `NAME`: the searchable model whose index to delete, such as Post, or the index's name, such as posts, which SEARCH_PREFIX goes in front of")
			}
			deleted := s.delete_index(ctx, c.args[0]) or { return search_command_error(err) }
			if deleted.skipped {
				c.info(nothing_to_do(deleted.engine))
			} else if deleted.missing {
				c.info("Index `${deleted.index}` doesn't exist, so there's nothing to delete.")
			} else {
				c.success('Index `${deleted.index}` deleted.')
			}
		}
		else {}
	}
}
