# Hashing

- [Introduction](#introduction)
- [Configuration](#configuration)
- [Basic Usage](#basic-usage)
    - [Hashing Passwords](#hashing-passwords)
    - [Verifying That a Password Matches a Hash](#verifying-that-a-password-matches-a-hash)
    - [Determining if a Password Needs to Be Rehashed](#determining-if-a-password-needs-to-be-rehashed)
- [Password Length](#password-length)

<a name="introduction"></a>
## Introduction

`laravel.hash` hashes passwords with bcrypt, as Laravel and the Go port
do, so hashes move between them.

<a name="configuration"></a>
## Configuration

`BCRYPT_ROUNDS` sets the cost (12 by default). Tests use bcrypt's fewest
rounds, so they stay fast.

<a name="basic-usage"></a>
## Basic Usage

<a name="hashing-passwords"></a>
### Hashing Passwords

```v
hashed := hash.make(r, form.password)!
```

<a name="verifying-that-a-password-matches-a-hash"></a>
### Verifying That a Password Matches a Hash

```v
if hash.check(plain, user.password) {
	// The passwords match...
}
```

[`auth.attempt`](authentication.md) checks the password for you when a
user logs in.

<a name="determining-if-a-password-needs-to-be-rehashed"></a>
### Determining if a Password Needs to Be Rehashed

```v
if hash.needs_rehash(r, user.password) {
	hashed := hash.make(r, plain)!
	// Save the new hash...
}
```

Logging in rehashes an outdated hash for you.

<a name="password-length"></a>
## Password Length

bcrypt reads at most 72 bytes. `rule.max` counts characters, and a
character outside ASCII takes several bytes, so add `hash.password` to a
password field's rules:

```v
rule.field(&f.password, rule.required, rule.min(8), hash.password, rule.confirmed)
```
