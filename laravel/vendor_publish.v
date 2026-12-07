module laravel

import os
import laravel.console
import laravel.view

// publish_views copies a namespace's views, or the ones named, into
// resources/views/vendor/<namespace>, leaving the files that are there
// already, as the Go port's vendor:publish.
fn (a &Application) publish_views(mut c console.Console) ! {
	if c.args.len == 0 {
		return error('missing required argument `NAMESPACE`: the views\' namespace, such as laravel, copied into resources/views/vendor')
	}
	namespace := c.args[0]
	only := c.args[1..].clone()
	source := a.view_namespaces[namespace] or {
		mut names := a.view_namespaces.keys()
		names.sort()
		return error('there are no views in the `${namespace}` namespace; use one of ${names.map('`${it}`').join(', ')}')
	}
	files := view_files(source)!
	mut paths := files.keys()
	paths.sort()
	mut names := []string{}
	mut found := map[string]bool{}
	for path in paths {
		ext := os.file_ext(path)
		if ext != '.html' && ext != '.txt' {
			continue
		}
		name := path[..path.len - ext.len].replace('/', '.')
		if only.len == 0 || name in only {
			names << path
			found[name] = true
		}
	}
	for name in only {
		if name !in found {
			return error('the `${namespace}` namespace has no view named `${name}`')
		}
	}
	dir := os.join_path('resources', 'views', 'vendor', namespace)
	for path in names {
		target := os.join_path(dir, path)
		display := target.replace(os.path_separator, '/')
		full := os.join_path(a.app.config.app.base_path, target)
		os.mkdir_all(os.dir(full))!
		if os.exists(full) {
			c.warn('View `${display}` already exists, so it was left as it is.')
			continue
		}
		os.write_file(full, files[path] or { '' })!
		c.success('View copied to `${display}`.')
	}
}

// view_files returns the files of a source of views, by their paths.
fn view_files(source view.Source) !map[string]string {
	match source {
		view.Embedded {
			return source.files.clone()
		}
		string {
			mut files := map[string]string{}
			if !os.is_dir(source) {
				return files
			}
			for path in os.walk_ext(source, '') {
				if os.is_dir(path) {
					continue
				}
				relative := path[source.len..].trim_left(os.path_separator).replace(os.path_separator,
					'/')
				files[relative] = os.read_file(path)!
			}
			return files
		}
	}
}
