module db

// The Go port's test of the URLs that read hosts become.
fn test_read_hosts_without_a_port_keep_the_urls_port() {
	url := 'postgres://app@primary:6432/app'
	assert reader_url('replica-1', url)! == 'postgres://app@replica-1:6432/app'
	assert reader_url('replica-2:7432', url)! == 'postgres://app@replica-2:7432/app'
	assert reader_url('[::1]', url)! == 'postgres://app@[::1]:6432/app'
	assert reader_url('postgres://reader@replica-3/app', url)! == 'postgres://reader@replica-3/app'
	// A password with an @, and options, stay as they are.
	assert reader_url('replica', 'mysql://app:p@ss@primary/app?tls=true')! == 'mysql://app:p@ss@replica/app?tls=true'
	assert reader_url('replica', 'mysql://primary:3306')! == 'mysql://replica:3306'
	reader_url('replica-1', 'sqlite::memory:') or {
		assert err.msg().contains("needs a database server's URL")
		return
	}
	assert false
}

fn test_redact_hides_a_urls_password() {
	assert redact('mysql://app:hunter2@primary/app') == 'mysql://app:xxxxx@primary/app'
	assert redact('mysql://app@primary/app') == 'mysql://app@primary/app'
	assert redact('sqlite:storage/app.sqlite') == 'sqlite:storage/app.sqlite'
}

fn test_only_plain_selects_may_run_on_a_replica() {
	assert is_select('select * from users')
	assert is_select('  (select 1) union (select 2)')
	assert is_select('SELECT name FROM users')
	assert !is_select('insert into users (name) values (?) returning id')
	assert !is_select('with u as (select 1) select * from u')
	assert !is_select('select * from users for update')
	assert !is_select('select * from users FOR SHARE')
	assert !is_select('select * from users for no key update')
	assert !is_select('select * from users for key share skip locked')
	assert !is_select('select * from users lock in share mode')
	assert !is_select('begin')
	assert !is_select('')
	// A column that only looks like a lock is no lock.
	assert is_select('select format, update_count from reports')
	assert is_select('select * from platform_updates')
}
