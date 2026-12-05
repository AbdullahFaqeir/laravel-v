module gosuite

import context
import laravel.db
import laravel.numeric as num
import laravel.schema

fn type_cases() []Case {
	return [
		Case{'decimals keep every digit in columns and sums', decimals_keep_every_digit},
		Case{'types with text methods bind and read as text', text_types},
	]
}

struct OrderRow {
	total num.Decimal
	tip   ?num.Decimal
}

fn decimals_keep_every_digit(ctx context.Context) ! {
	create(ctx, 'dbtest_orders', fn (mut table schema.Blueprint) {
		table.id()
		table.decimal('total', 12, 2)
		table.decimal('tip', 12, 2).nullable()
	})!
	orders := db.table('dbtest_orders')
	orders.insert_many(ctx, [
		db.row({
			'total': num.must_parse('0.10')
			'tip':   db.null
		}),
		db.row({
			'total': num.must_parse('0.20')
			'tip':   num.must_parse('1.05')
		}),
		db.row({
			'total': num.must_parse('9999999999.99')
			'tip':   db.null
		}),
	])!
	order := orders.where('total', '=', num.must_parse('0.2')).first[OrderRow](ctx)!
	tip := order.tip or { return error('read a NULL tip, want 1.05') }
	check(order.total.equal(num.must_parse('0.20')) && tip.equal(num.must_parse('1.05')),
		'read ${order.total} and ${tip}, want 0.20 and 1.05')!
	// SQLite sums floats.
	if db.dialect_of(ctx)! == .sqlite {
		schema.drop_if_exists(ctx, 'dbtest_orders')!
		return
	}
	small := orders.where('total', '<', 1).sum[num.Decimal](ctx, 'total')!
	check(small.equal(num.must_parse('0.3')), 'sum = ${small}, want exactly 0.3')!
	all := orders.sum[num.Decimal](ctx, 'total')!
	check(all.equal(num.must_parse('10000000000.29')), 'sum = ${all}, want 10000000000.29')!
	schema.drop_if_exists(ctx, 'dbtest_orders')!
}

// Uuid and IpAddress stand in for the Go test's uuid.UUID and netip.Addr:
// types that a column stores as their text.
struct Uuid {
mut:
	text string
}

fn (u Uuid) db_text() string {
	return u.text
}

fn (mut u Uuid) from_db_text(text string) ! {
	parts := text.split('-')
	if parts.len != 5 || parts.map(it.len) != [8, 4, 4, 4, 12]
		|| !text.replace('-', '').bytes().all(it.is_hex_digit()) {
		return error('`${text}` isn\'t a UUID')
	}
	u.text = text.to_lower()
}

fn must_uuid(text string) Uuid {
	mut u := Uuid{}
	u.from_db_text(text) or { panic(err) }
	return u
}

struct IpAddress {
mut:
	text string
}

fn (a IpAddress) db_text() string {
	return a.text
}

fn (mut a IpAddress) from_db_text(text string) ! {
	octets := text.split('.')
	v4 := octets.len == 4 && octets.all(it.len > 0 && it.bytes().all(it.is_digit()) && it.int() < 256)
	v6 := text.contains(':') && text.bytes().all(it.is_hex_digit() || it == `:`)
	if !v4 && !v6 {
		return error('`${text}` isn\'t an IP address')
	}
	a.text = text
}

fn must_ip(text string) IpAddress {
	mut a := IpAddress{}
	a.from_db_text(text) or { panic(err) }
	return a
}

struct Login {
	id            Uuid
	ip_address    IpAddress
	forwarded_for ?IpAddress
}

fn text_types(ctx context.Context) ! {
	create(ctx, 'dbtest_logins', fn (mut table schema.Blueprint) {
		table.uuid('id')
		table.ip_address('ip_address')
		table.ip_address('forwarded_for').nullable()
	})!
	id := must_uuid('019a6c1e-7b2d-7c3e-8f4a-5b6c7d8e9f01')
	nil_id := must_uuid('00000000-0000-0000-0000-000000000000')
	ip := must_ip('203.0.113.7')
	db.exec(ctx, 'insert into dbtest_logins (id, ip_address, forwarded_for) values (?, ?, ?)',
		db.value_of(id), db.value_of(ip), db.null)!
	db.table('dbtest_logins').insert(ctx, {
		'id':            db.value_of(nil_id)
		'ip_address':    db.value_of(must_ip('2001:db8::1'))
		'forwarded_for': db.value_of(ip)
	})!
	stored := db.select_one[string](ctx, 'select ip_address from dbtest_logins where id = ?',
		db.value_of(id))!
	check(stored == '203.0.113.7', 'the address was stored as `${stored}`, want its text')!

	logins := db.table('dbtest_logins').order_by('id').get[Login](ctx)!
	check(logins.len == 2, 'read ${logins.len} logins, want 2')!
	forwarded := logins[0].forwarded_for or { IpAddress{} }
	check(logins[0].id == nil_id && logins[0].ip_address.text == '2001:db8::1'
		&& forwarded.text == ip.text, 'the first login is ${logins[0]}')!
	check(logins[1].id == id && logins[1].ip_address == ip && logins[1].forwarded_for == none,
		'the second login is ${logins[1]}')!

	ids := db.select[Uuid](ctx, 'select id from dbtest_logins order by id')!
	check(ids == [nil_id, id], 'the IDs are ${ids}')!
	address := db.select_one[IpAddress](ctx, 'select ip_address from dbtest_logins where id = ?',
		db.value_of(id))!
	check(address == ip, 'a single address read as ${address}, want ${ip}')!
	if bad := db.select_one[Uuid](ctx, 'select ip_address from dbtest_logins where id = ?',
		db.value_of(id))
	{
		return error('an address read into a UUID as ${bad}, want an error')
	}
	schema.drop_if_exists(ctx, 'dbtest_logins')!
}
