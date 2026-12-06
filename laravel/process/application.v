module process

import context
import io
import time

// application returns a runner that runs with the runner of the
// application each run's ctx carries.
fn application() &Runner {
	return &Runner{
		app: true
	}
}

// run runs a program with the application's runner, as Runner.run does:
//
//	res := process.run(r, 'git', ['log', '-1', '--format=%h'])!
pub fn run(ctx context.Context, program string, args []string) !&Result {
	return application().run(ctx, program, args)
}

// shell runs a script with the application's runner, as Runner.shell does.
pub fn shell(ctx context.Context, script string) !&Result {
	return application().shell(ctx, script)
}

// start starts a program with the application's runner, as Runner.start
// does.
pub fn start(ctx context.Context, program string, args []string) !&Running {
	return application().start(ctx, program, args)
}

// start_shell starts a script with the application's runner, as
// Runner.start_shell does.
pub fn start_shell(ctx context.Context, script string) !&Running {
	return application().start_shell(ctx, script)
}

// dir returns a runner of the application's, as Runner.dir does.
pub fn dir(dir string) &Runner {
	return application().dir(dir)
}

// timeout returns a runner of the application's, as Runner.timeout does.
pub fn timeout(timeout time.Duration) &Runner {
	return application().timeout(timeout)
}

// idle_timeout returns a runner of the application's, as
// Runner.idle_timeout does.
pub fn idle_timeout(timeout time.Duration) &Runner {
	return application().idle_timeout(timeout)
}

// env returns a runner of the application's, as Runner.env does.
pub fn env(name string, value string) &Runner {
	return application().env(name, value)
}

// unset_env returns a runner of the application's, as Runner.unset_env
// does.
pub fn unset_env(name string) &Runner {
	return application().unset_env(name)
}

// without_inheriting_env returns a runner of the application's, as
// Runner.without_inheriting_env does.
pub fn without_inheriting_env() &Runner {
	return application().without_inheriting_env()
}

// input returns a runner of the application's, as Runner.input does.
pub fn input(input string) &Runner {
	return application().input(input)
}

// stdout returns a runner of the application's, as Runner.stdout does.
pub fn stdout(w io.Writer) &Runner {
	return application().stdout(w)
}

// stderr returns a runner of the application's, as Runner.stderr does.
pub fn stderr(w io.Writer) &Runner {
	return application().stderr(w)
}

// quietly returns a runner of the application's, as Runner.quietly does.
pub fn quietly() &Runner {
	return application().quietly()
}

// ensure_successful returns a runner of the application's, as
// Runner.ensure_successful does.
pub fn ensure_successful() &Runner {
	return application().ensure_successful()
}
