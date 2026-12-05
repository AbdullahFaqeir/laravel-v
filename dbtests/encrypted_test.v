module main

import context
import laravel.crypt
import laravel.db
import laravel.db.sqlite
import laravel.schema

// Ported from the Go port's db/encrypted_test.go: encrypted values need
// an encrypter, and an option for NULL.

struct EncryptedVault {
	id    i64
	token crypt.Encrypted[string]
	codes ?crypt.Encrypted[[]string]
}

fn test_encrypted_values_need_an_encrypter_and_an_option_for_null() {
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	)!
	mut bg := context.background()
	ctx := db.with_database(bg, database)
	schema.create(ctx, 'encryptedtest_vaults', fn (mut table schema.Blueprint) {
		table.id()
		table.text('token')
		table.text('codes').nullable()
	})!
	vaults := db.table('encryptedtest_vaults')
	if _ := vaults.insert(ctx, {
		'token': db.value_of(crypt.Encrypted[string]{
			value: 'ghp_secret'
		})
	})
	{
		assert false, 'an insert without an encrypter succeeded'
	} else {
		assert err.msg().contains('with_encrypter'), err.msg()
	}
	assert vaults.count(ctx)! == 0, 'the insert wrote a row'

	encrypter := crypt.new(crypt.generate_key(.aes_256_cbc), .aes_256_cbc)!
	db.exec(ctx, "insert into encryptedtest_vaults (token, codes) values ('ciphertext', null)")!
	if _ := vaults.first[EncryptedVault](ctx) {
		assert false, 'a read without an encrypter succeeded'
	} else {
		assert err.msg().contains('with_encrypter'), err.msg()
	}
	if _ := vaults.pluck[crypt.Encrypted[[]string]](db.with_encrypter(ctx, encrypter), 'codes') {
		assert false, 'reading NULL into a crypt.Encrypted succeeded'
	} else {
		assert err.msg().contains('"codes"') && err.msg().contains('?crypt.Encrypted[[]string]'), err.msg()
	}
}
