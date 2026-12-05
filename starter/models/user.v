module models

import time
import laravel.mail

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

// mail_address is where the application's email to the user goes: password
// reset links and verification links.
pub fn (u User) mail_address() mail.Address {
	return mail.Address{
		name:  u.name
		email: u.email
	}
}
