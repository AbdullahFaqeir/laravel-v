module main

import lv.validation
import lv.model

struct Comment {
	id      i64
	post_id i64
}

@[model.Table(name: 'blog_posts')]
struct Post {
	id       i64
	title    string    @[validation.Validate(rules: 'required|max:255')]
	body     string    @[validation.Input(name: 'content'); validation.Validate(rules: 'required')]
	comments []Comment @[model.HasMany; model.ForeignKey(name: 'post_id')]
	author   ?&Comment @[model.BelongsTo]
}

fn test_cross_module_typed_attributes() {
	assert model.table_of[Post]() == 'blog_posts'

	rules := validation.rules_of[Post]()
	assert rules[1].field == 'title'
	assert rules[1].rules == 'required|max:255'
	assert rules[2].input == 'content'
	assert rules[2].rules == 'required'

	rels := model.relations_of[Post]()
	assert rels.len == 2
	assert rels[0].kind == 'has_many' && rels[0].foreign_key == 'post_id'
	assert rels[1].kind == 'belongs_to' && rels[1].foreign_key == ''
}
