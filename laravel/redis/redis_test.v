module redis

import time

fn test_urls_are_read_as_go_redis_reads_them() {
	mut o := parse_url('redis://127.0.0.1:6379')!
	assert o.network == 'tcp' && o.addr == '127.0.0.1:6379' && o.db == 0 && !o.tls
	o = parse_url('rediss://user:secret@cache.example.com/3?client_name=app&dial_timeout=2')!
	assert o.addr == 'cache.example.com:6379' && o.username == 'user' && o.password == 'secret'
		&& o.db == 3 && o.tls && o.client_name == 'app' && o.dial_timeout == 2 * time.second
	o = parse_url('redis://:secret@localhost?db=5&read_timeout=500ms')!
	assert o.password == 'secret' && o.username == '' && o.db == 5
		&& o.read_timeout == 500 * time.millisecond
	o = parse_url('redis://secret@localhost')!
	assert o.password == 'secret' && o.username == ''
	o = parse_url('unix:///run/redis.sock?db=2')!
	assert o.network == 'unix' && o.addr == '/run/redis.sock' && o.db == 2
	o = parse_url('redis://')!
	assert o.addr == 'localhost:6379'
	for raw, want in {
		'bogus://nowhere':          'redis: invalid URL scheme: bogus'
		'redis://localhost/x':      'redis: invalid database number: "x"'
		'redis://localhost?when=1': 'redis: unexpected option: when'
	} {
		parse_url(raw) or {
			assert err.msg() == want
			continue
		}
		assert false, raw
	}
}

fn test_a_connections_database_is_its_urls_unless_the_url_names_none() {
	assert !url_names_db('redis://127.0.0.1:6379')
	assert !url_names_db('redis://127.0.0.1:6379/')
	assert url_names_db('redis://127.0.0.1:6379/4')
	assert url_names_db('redis://127.0.0.1:6379?db=4')
	assert !url_names_db('unix:///run/redis.sock')
	assert url_names_db('unix:///run/redis.sock?db=1')
}

// The slots Redis's CLUSTER KEYSLOT gives.
fn test_keys_hash_to_the_slots_redis_gives_them() {
	for key, slot in {
		'foo':                  12182
		'bar':                  5061
		'123456789':            12739
		'{user1000}.following': 3443
		'{}x':                  10595
		'a{}b{c}':              7353
		'{a':                   10276
		'x}{y}':                12222
		'':                     0
	} {
		assert key_slot(key) == slot, key
	}
	assert key_slot('{user1000}.following') == key_slot('{user1000}.followers')
}

fn test_commands_are_written_as_resp() {
	assert encode(['SET', 'k', 'a b']).bytestr() == '*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$3\r\na b\r\n'
	assert seconds(1500 * time.millisecond) == '1.500'
	assert seconds(2 * time.second) == '2'
}

fn test_replies_read_as_their_types() {
	assert Value('42').int()! == 42
	assert Value(i64(7)).text()! == '7'
	if _ := Value(Null{}).text() {
		assert false
	} else {
		assert err is NilReply
	}
	assert Value([Value('a'), Value(i64(1))]).strings()! == ['a', '1']
}
