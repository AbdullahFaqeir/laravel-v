module models

import time

pub struct User {
pub mut:
	id                i64
	name              string
	email             string
	email_verified_at ?time.Time
	password          string  @[json: '-']
	remember_token    ?string @[json: '-']
	created_at        ?time.Time
	updated_at        ?time.Time
}
