module gosuite

import context
import laravel.db
import laravel.numeric as num
import laravel.schema

fn type_cases() []Case {
	return [
		Case{'decimals keep every digit in columns and sums', decimals_keep_every_digit},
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
