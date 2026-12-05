module model

import context
import os
import time
import laravel.crypt
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.schema

// These are the Go port's model/encrypted_test.go tests.

struct DeployHook {
	url    string
	secret string
}

struct Vault {
pub mut:
	id         i64
	token      crypt.Encrypted[string]
	codes      ?crypt.Encrypted[[]string]
	hook       ?crypt.Encrypted[DeployHook]
	updated_at time.Time
}

fn (v Vault) table_name() string {
	return 'modeltest_vaults'
}

// Ciphertext is a vault's row as the database stores it.
struct Ciphertext {
	token string
	codes ?string
	hook  ?string
}

const current_key = crypt.generate_key(.aes_256_cbc)
const previous_key = crypt.generate_key(.aes_256_cbc)

// vault_databases returns a context for SQLite in memory and for each
// server whose URL is set, with no encrypter.
fn vault_databases() []context.Context {
	mut urls := ['sqlite::memory:']
	for variable in ['LARAVEL_TEST_POSTGRES_URL', 'LARAVEL_TEST_MYSQL_URL', 'LARAVEL_TEST_MARIADB_URL'] {
		if os.getenv(variable) != '' {
			urls << os.getenv(variable)
		}
	}
	mut out := []context.Context{}
	for url in urls {
		database := db.open(
			drivers:     [mysql.driver, postgres.driver, sqlite.driver]
			connections: {
				'default': db.Connection{
					url: url
				}
			}
		) or { panic(err) }
		mut bg := context.background()
		out << db.with_database(bg, database)
	}
	return out
}

fn new_encrypter(key string, previous ...string) &crypt.Encrypter {
	return crypt.new(key, .aes_256_cbc, ...previous) or { panic(err) }
}

// encrypting creates the vaults table and returns ctx with an encrypter
// for key, and any previous keys.
fn encrypting(ctx context.Context, key string, previous ...string) context.Context {
	schema.drop_if_exists(ctx, 'modeltest_vaults') or { panic(err) }
	schema.create(ctx, 'modeltest_vaults', fn (mut table schema.Blueprint) {
		table.id()
		table.text('token')
		table.text('codes').nullable()
		table.text('hook').nullable()
		table.timestamp('updated_at').nullable()
	}) or { panic(err) }
	return db.with_encrypter(ctx, new_encrypter(key, ...previous))
}

struct Stored {
	token string
	codes ?string
	hook  ?string
}

// stored reads a vault's row and decrypts it with e.
fn stored(ctx context.Context, e &crypt.Encrypter, id i64) Stored {
	row := db.select_one[Ciphertext](ctx, 'select token, codes, hook from modeltest_vaults where id = ?',
		id) or { panic(err) }
	decrypt := fn [e] (payload string) string {
		return e.decrypt_string(payload) or {
			panic("the column holds ${payload}, which doesn't decrypt: ${err.msg()}")
		}
	}
	mut codes := ?string(none)
	if c := row.codes {
		codes = decrypt(c)
	}
	mut hook := ?string(none)
	if h := row.hook {
		hook = decrypt(h)
	}
	return Stored{
		token: decrypt(row.token)
		codes: codes
		hook:  hook
	}
}

fn codes_of(v Vault) ?[]string {
	codes := v.codes?
	return codes.value
}

fn test_encrypted_columns_store_ciphertext_and_load_the_plain_value() {
	for base in vault_databases() {
		ctx := encrypting(base, current_key)
		current := new_encrypter(current_key)

		mut vault := Vault{
			token: crypt.new_encrypted('ghp_secret')
			codes: crypt.new_encrypted(['7f3a', '91c2'])
		}
		create(ctx, mut vault)!
		assert vault.token.value == 'ghp_secret' && vault.hook == none, 'create read back ${vault.token.value}'

		row := stored(ctx, current, vault.id)
		assert row.token == 'ghp_secret' && row.codes or { '' } == '["7f3a","91c2"]'
			&& row.hook == none, 'the row decrypts to ${row}'

		found := find[Vault](ctx, vault.id)!
		assert found.token.value == 'ghp_secret' && codes_of(found) or { [] } == ['7f3a', '91c2']
			&& found.hook == none, 'find loads ${found.token.value}'

		mut many := [
			Vault{
				token: crypt.new_encrypted('ghp_one')
			},
			Vault{
				token: crypt.new_encrypted('ghp_two')
			},
		]
		create_many(ctx, mut many)!
		two := stored(ctx, current, many[1].id)
		assert two.token == 'ghp_two' && many[1].token.value == 'ghp_two', 'create_many, in a transaction, stored ${two.token} and loaded ${many[1].token.value}'
	}
}

fn test_writes_take_the_plain_value_of_an_encrypted_column() {
	for base in vault_databases() {
		ctx := encrypting(base, current_key)
		current := new_encrypter(current_key)

		mut vault := Vault{
			token: crypt.new_encrypted('ghp_old')
			codes: crypt.new_encrypted(['7f3a'])
		}
		create(ctx, mut vault)!

		// db.Value holds plain scalars only, so a struct is written as
		// the crypt.Encrypted it goes into.
		hook := DeployHook{
			url:    'https://example.com/deploy'
			secret: 's3'
		}
		update(ctx, mut vault, {
			'token': 'ghp_new'
			'codes': db.null
			'hook':  db.value_of(crypt.new_encrypted(hook))
		})!
		held_hook := vault.hook or { crypt.Encrypted[DeployHook]{} }
		assert vault.token.value == 'ghp_new' && vault.codes == none && vault.hook != none
			&& held_hook.value == hook, 'update read back ${vault.token.value}'
		row := stored(ctx, current, vault.id)
		assert row.token == 'ghp_new' && row.codes == none
			&& row.hook or { '' } == '{"url":"https://example.com/deploy","secret":"s3"}', 'after update, the row decrypts to ${row}'

		query[Vault]().where('id', '=', vault.id).update(ctx, {
			'token': 'ghp_query'
		})!
		assert stored(ctx, current, vault.id).token == 'ghp_query'

		vault.token.value = 'ghp_saved'
		save(ctx, mut vault)!
		saved := stored(ctx, current, vault.id)
		assert saved.token == 'ghp_saved' && vault.token.value == 'ghp_saved', 'after save, the token decrypts to ${saved.token} and the model holds ${vault.token.value}'

		created, _ := first_or_create[Vault](ctx, {
			'id': vault.id + 100
		}, {
			'token': 'ghp_created'
		})!
		made := stored(ctx, current, created.id)
		assert made.token == 'ghp_created' && created.token.value == 'ghp_created', 'first_or_create stored ${made.token} and loaded ${created.token.value}'

		if _ := update(ctx, mut vault, {
			'token': 42
		})
		{
			assert false, 'update with an int for the token succeeded'
		} else {
			assert err.msg().contains('token'), 'update with an int for the token = ${err.msg()}, want an error naming the column'
		}
		assert stored(ctx, current, vault.id).token == 'ghp_saved', 'the failed update changed the row'
	}
}

fn test_encrypted_columns_move_to_the_current_key_when_written_again() {
	for base in vault_databases() {
		old := encrypting(base, previous_key)
		mut vault := Vault{
			token: crypt.new_encrypted('ghp_secret')
		}
		create(old, mut vault)!

		rotated := db.with_encrypter(base, new_encrypter(current_key, previous_key))
		mut loaded := find[Vault](rotated, vault.id)!
		assert loaded.token.value == 'ghp_secret' && loaded.token.uses_previous_key(), 'the rotated key loads ${loaded.token.value}, previous key ${loaded.token.uses_previous_key()}'

		update(rotated, mut loaded, {
			'token': db.value_of(loaded.token)
		})!
		assert !loaded.token.uses_previous_key(), 'the token still uses the previous key after the update'
		assert stored(base, new_encrypter(current_key), vault.id).token == 'ghp_secret'
	}
}

fn test_an_encrypted_column_that_no_key_decrypts_fails_the_query() {
	for base in vault_databases() {
		stranger := encrypting(base, crypt.generate_key(.aes_256_cbc))
		mut vault := Vault{
			token: crypt.new_encrypted('ghp_lost')
		}
		create(stranger, mut vault)!

		if _ := find[Vault](db.with_encrypter(base, new_encrypter(current_key)), vault.id) {
			assert false, 'a key that never encrypted the token decrypted it'
		} else {
			assert err.msg().contains(crypt.error_invalid_mac) && err.msg().contains('"token"'), 'find = ${err.msg()}, want the invalid MAC naming the token column'
		}
	}
}
