// Module factories holds the factories that tests and seeders make models
// with.
module factories

import laravel.factory
import models

// user makes users with a name, a unique email address that is verified,
// and the password "password".
pub fn user() factory.Factory[models.User] {
	return factory.new(fn (fake &factory.Faker) models.User {
		return models.User{
			name:              fake.name()
			email:             fake.unique().email()
			email_verified_at: fake.now()
			password:          fake.password()
		}
	})
}

// unverified is a state of user whose email address isn't verified:
//
//	factories.user().state(factories.unverified)
pub fn unverified(_ &factory.Faker, mut user models.User) {
	user.email_verified_at = none
}
