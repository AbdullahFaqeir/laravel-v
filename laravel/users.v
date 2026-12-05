module laravel

import laravel.auth

// UserProvider pairs a user type with its auth.Users for Options.users.
// Make one with users.
pub struct UserProvider {
	user string
	box  voidptr
}

// users registers the Users that find and update accounts of type U, as
// the Go port's laravel.Users:
//
//	users: [laravel.users[models.User](models.ActiveUsers{})]
pub fn users[U](u auth.Users[U]) UserProvider {
	return UserProvider{
		user: typeof[U]().name
		box:  voidptr(&auth.UsersBox[U]{
			users: u
		})
	}
}

// users_by_type indexes the providers by user type, with a problem for two
// of one type. Go's names the two providers' types; V can't name the type
// inside a generic interface (its type_name() is empty), so V's names
// their places in the list.
fn users_by_type(providers []UserProvider) (map[string]voidptr, []string) {
	mut by_type := map[string]voidptr{}
	mut places := map[string]int{}
	mut problems := []string{}
	for i, p in providers {
		if other := places[p.user] {
			problems << 'laravel: Options.users has two for ${p.user}, users[${other}] and users[${i}]: keep one'
			continue
		}
		places[p.user] = i
		by_type[p.user] = p.box
	}
	return by_type, problems
}
