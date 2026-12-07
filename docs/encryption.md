# Encryption

- [Introduction](#introduction)
- [Configuration](#configuration)
    - [Gracefully Rotating Encryption Keys](#gracefully-rotating-encryption-keys)
- [Using the Encrypter](#using-the-encrypter)
- [Encrypted Columns](#encrypted-columns)

<a name="introduction"></a>
## Introduction

`laravel.crypt` encrypts and decrypts values with AES, authenticated with
a MAC (or GCM), in Laravel's payload format, so a value encrypted by a
PHP or Go Laravel application with the same key decrypts here, and the
other way round.

<a name="configuration"></a>
## Configuration

The key is `APP_KEY`, which `key:generate` sets:

```sh
v run . key:generate
v run . key:generate --show    # print one without changing .env
```

`APP_CIPHER` picks the cipher: `AES-256-CBC` (the default),
`AES-128-CBC`, `AES-256-GCM` or `AES-128-GCM`.

<a name="gracefully-rotating-encryption-keys"></a>
### Gracefully Rotating Encryption Keys

Changing the key would log every user out and make encrypted data
unreadable. List the old keys in `APP_PREVIOUS_KEYS`: they still decrypt,
but never encrypt.

```ini
APP_KEY="base64:J63qRTDLub5NuZvP+kb8YIorGS6qFYHKVo6u7179stY="
APP_PREVIOUS_KEYS="base64:2nLsGFGzyoae2ax3EF2Lyq/hH6QghBGLIq5uL+Gp8/w="
```

<a name="using-the-encrypter"></a>
## Using the Encrypter

```v
secret := crypt.encrypt_string(r, 'my secret')!
plain := crypt.decrypt_string(r, secret)!

token := crypt.encrypt(r, ApiToken{
	value:  'abc'
	scopes: ['read']
})!
decoded := crypt.decrypt[ApiToken](r, token)!
```

A payload that was changed, or encrypted with another key, fails to
decrypt. `crypt.from(r)` returns the application's encrypter, and
`crypt.new(key, cipher)` makes one of your own.

<a name="encrypted-columns"></a>
## Encrypted Columns

A model field of type `crypt.Encrypted[T]` is stored encrypted with the
application's key, and reads back as the plain value:

```v
pub struct User {
pub mut:
	id     i64
	secret crypt.Encrypted[string]
}

mut user := models.User{
	secret: crypt.new_encrypted('two-factor seed')
}
model.create(r, mut user)!
println(user.secret.value)
```

A column written again moves to the current key. An encrypted value
prints as `Encrypted([redacted])` and writes no JSON, so it stays on the
server.
