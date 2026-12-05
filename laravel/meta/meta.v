// Module meta reads the attributes on a struct's fields, such as
// @[db.Skip] and @[container.Inject].
//
// V 0.5.2 matches an attribute to its declaration by the name of the
// module as it is written, and the framework's modules are nested
// (laravel.db), so an application writes the whole path:
// @[laravel.db.Column(name: 'title')]. The compiler then hands the
// attribute over as text, which these functions read.
module meta

// has reports whether a field has an attribute, whichever module path it
// was written with: Skip, db.Skip and laravel.db.Skip are the same.
pub fn has(attrs []string, name string) bool {
	for piece in attrs {
		head := piece.all_before(':').trim_space()
		if head == name || head.ends_with('.' + name) {
			return true
		}
	}
	return false
}

// value returns an attribute's argument: the name of
// @[db.Column(name: 'title')] is title.
pub fn value(attrs []string, name string, key string) ?string {
	wanted := name + '_' + key
	for piece in attrs {
		if !piece.contains(':') {
			continue
		}
		head := piece.all_before(':').trim_space()
		if head == wanted || head.ends_with('.' + wanted) {
			return piece.all_after_first(':').trim_space().trim('\'"')
		}
	}
	return none
}

// keys returns the names of an attribute's arguments: foreign_key and
// local_key for @[model.HasMany(foreign_key: 'a', local_key: 'b')].
pub fn keys(attrs []string, name string) []string {
	mut out := []string{}
	for piece in attrs {
		if !piece.contains(':') {
			continue
		}
		head := piece.all_before(':').trim_space()
		last := head.all_after_last('.')
		if last.starts_with(name + '_') {
			out << last[name.len + 1..]
		}
	}
	return out
}
