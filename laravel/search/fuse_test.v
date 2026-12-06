module search

import laravel.db

fn test_fuse_ranks_keys_by_weighted_reciprocal_rank() {
	text := [db.Value(i64(1)), i64(2), i64(3)]
	semantic := [db.Value(i64(3)), i64(4)]
	assert fuse(text, semantic, 1, 1).map(key_text(it)) == ['3', '1', '4', '2']
}
