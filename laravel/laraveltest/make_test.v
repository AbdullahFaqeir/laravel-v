// make:command, make:job and vendor:publish, as the Go port's
// command_test.go checks them, writing V in place of Go.
module laraveltest

import os
import laravel

fn generator_client(name string) (&Client, string) {
	dir := os.join_path(os.temp_dir(), 'laraveltest_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return new(laravel.Options{
		root: dir
		env:  {
			'APP_ENV': 'local'
		}
	}), dir
}

fn test_make_command_writes_the_command_and_lists_it() {
	client, dir := generator_client('make_command')
	defer {
		os.rmdir_all(dir) or {}
	}

	client.command('make:command posts:prune').assert_successful().assert_error_output("Command created at `commands/prune_posts.v`.\nRegister your commands with `commands: commands.all()` in `bootstrap/app.v`.\n")
	client.command('make:command SendNewsletter').assert_successful().assert_error_output('Command created at `commands/send_newsletter.v`.\n')
	client.command('make:command PrunePosts').assert_failed().assert_error_output_contains('a command already exists in `commands/prune_posts.v`')

	read := fn [dir] (name string) string {
		return os.read_file(os.join_path(dir, 'commands', name)) or { panic(err) }
	}
	list := read('commands.v')
	assert list.contains('\treturn [\n\t\tconsole.Command(PrunePosts{}),\n\t\tconsole.Command(SendNewsletter{}),\n\t]\n}\n'), list
	for file, want in {
		'prune_posts.v':     "pub fn (_ PrunePosts) name() string {\n\treturn 'posts:prune'\n}"
		'send_newsletter.v': "pub fn (_ SendNewsletter) name() string {\n\treturn 'send-newsletter'\n}"
	} {
		source := read(file)
		assert source.starts_with('module commands\n') && source.contains(want), '${file} is:\n${source}'
	}
}

fn test_make_command_rejects_invalid_names() {
	for name in ['', '   ', '-prune', 'posts:prune now', 'posts:', ':prune', '123:prune'] {
		client, dir := generator_client('make_invalid')
		res := client.command_args(['make:command', '--', name])
		os.rmdir_all(dir) or {}
		res.assert_failed()
		assert !os.exists(os.join_path(dir, 'commands')), 'make:command created files for "${name}"'
	}
}

fn test_make_job_writes_the_job_and_lists_it() {
	client, dir := generator_client('make_job')
	defer {
		os.rmdir_all(dir) or {}
	}

	client.command('make:job ProcessPodcast').assert_successful().assert_error_output("Job created at `jobs/process_podcast.v`.\nRegister your jobs with `jobs: jobs.all()` in `bootstrap/app.v`.\n")
	client.command('make:job charge_invoice').assert_successful().assert_error_output('Job created at `jobs/charge_invoice.v`.\n')
	client.command('make:job ProcessPodcast').assert_failed().assert_error_output_contains('a job already exists in `jobs/process_podcast.v`')

	read := fn [dir] (name string) string {
		return os.read_file(os.join_path(dir, 'jobs', name)) or { panic(err) }
	}
	assert read('jobs.v').contains('\treturn [\n\t\tqueue.job[ProcessPodcast](),\n\t\tqueue.job[ChargeInvoice](),\n\t]\n}\n'), read('jobs.v')

	// A job that a domain module dispatches lives in that module, which
	// jobs.v imports to list it.
	for line, created in {
		'orders.Fulfill':        'orders/fulfill.v'
		'orders.Refund':         'orders/refund.v'
		'billing/invoices.Send': 'billing/invoices/send.v'
	} {
		client.command('make:job ${line}').assert_successful().assert_error_output('Job created at `${created}`.\n')
	}
	list := read('jobs.v')
	for want in ['import orders\n', 'import billing.invoices\n', '\t\tqueue.job[orders.Fulfill](),\n',
		'\t\tqueue.job[orders.Refund](),\n', '\t\tqueue.job[invoices.Send](),\n'] {
		assert list.contains(want), 'jobs.v is:\n${list}\nwant it to contain ${want}'
	}
	assert list.count('import orders\n') == 1
	for path, mod in {
		'orders/fulfill.v':        'module orders\n'
		'billing/invoices/send.v': 'module invoices\n'
	} {
		source := os.read_file(os.join_path(dir, path)) or { panic(err) }
		assert source.starts_with(mod), '${path} is:\n${source}'
	}
	client.command('make:job Orders.Fulfill').assert_failed()
	source := read('charge_invoice.v')
	assert source.contains('module jobs\n')
	assert source.contains('pub fn (j ChargeInvoice) handle(ctx context.Context) ! {')
}

fn test_make_job_in_a_module_starts_the_jobs_list() {
	client, dir := generator_client('make_job_module')
	defer {
		os.rmdir_all(dir) or {}
	}

	client.command('make:job orders.Fulfill').assert_successful()
	list := os.read_file(os.join_path(dir, 'jobs', 'jobs.v')) or { panic(err) }
	assert list.contains('import orders\n') && list.contains('\t\tqueue.job[orders.Fulfill](),\n'), list
}

fn test_vendor_publish_copies_views_to_change() {
	client, dir := generator_client('vendor_publish')
	defer {
		os.rmdir_all(dir) or {}
	}

	client.command('vendor:publish laravel mail.layout').assert_successful().assert_error_output('View copied to `resources/views/vendor/laravel/mail/layout.html`.\n')
	path := os.join_path(dir, 'resources', 'views', 'vendor', 'laravel', 'mail', 'layout.html')
	copied := os.read_file(path) or { panic(err) }
	assert copied.len > 0

	// A copy the application changed stays as it is.
	os.write_file(path, 'mine') or { panic(err) }
	res := client.command('vendor:publish laravel').assert_successful()
	res.assert_error_output_contains('View `resources/views/vendor/laravel/mail/layout.html` already exists').assert_error_output_contains('View copied to `resources/views/vendor/laravel/mail/message.html`.')
	assert os.read_file(path) or { '' } == 'mine'

	client.command('vendor:publish laravel mail.layot').assert_failed().assert_error_output_contains('the `laravel` namespace has no view named `mail.layot`')
	client.command('vendor:publish lravel').assert_failed().assert_error_output_contains('use one of `laravel`')
}
