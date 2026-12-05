module jsontext

import math
import laravel.jinja

struct Brand {
	name string
	logo string @[omitempty]
}

struct Offer {
	price    string @[json: 'price']
	currency string @[json: 'priceCurrency'; omitempty]
	hidden   string @[skip]
	note     ?string
	brand    ?Brand  @[omitempty]
}

enum Stock {
	in_stock
	sold_out
}

fn test_structs_keep_their_order_and_maps_sort() {
	assert encode(Offer{
		price: '49.99'
		hidden: 'x'
	})! == '{"price":"49.99","note":null}'
	assert encode(Offer{
		price:    '1'
		currency: 'USD'
		note:     'n'
		brand:    Brand{
			name: 'Acme'
		}
	})! == '{"price":"1","priceCurrency":"USD","note":"n","brand":{"name":"Acme"}}'
	assert encode({
		'b':  1
		'a':  2
		'é':  3
		'\ufb01': 4
		'😀': 5
	})! == '{"a":2,"b":1,"é":3,"😀":5,"ﬁ":4}'
	assert encode([Stock.in_stock, .sold_out])! == '["in_stock","sold_out"]'
}

fn test_numbers_write_as_go_writes_them() {
	assert encode(1.0)! == '1'
	assert encode(1.5)! == '1.5'
	assert encode(-0.0)! == '-0'
	assert encode(1e300)! == '1e+300'
	assert encode(1e21)! == '1e+21'
	assert encode(1e20)! == '100000000000000000000'
	assert encode(0.000001)! == '0.000001'
	assert encode(0.0000001)! == '1e-7'
	assert encode(1.5e-10)! == '1.5e-10'
	assert encode(u64(18446744073709551615))! == '18446744073709551615'
	assert encode(i64(-9007199254740993))! == '-9007199254740993'
	if _ := jinja.marshal(jinja.from_f64(math.nan())) {
		assert false, 'NaN encoded'
	}
}

fn test_strings_escape_as_go_escapes_them() {
	assert encode('a"b\\c\n\t\x01')! == '"a\\"b\\\\c\\n\\t\\u0001"'
	assert encode('</script>&')! == '"</script>&"'
	assert encode_html('</script>&')! == '"\\u003c/script\\u003e\\u0026"'
	assert encode('\u2028')! == '"\u2028"'
	bad := [u8(0x61), 0xff, 0x62].bytestr()
	assert encode(bad)! == '"a\ufffdb"'
}
