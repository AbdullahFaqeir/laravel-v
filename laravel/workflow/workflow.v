// Module workflow runs durable, multi-step processes that span hours or
// days and survive sleeps, webhooks, deploys and worker restarts.
//
// Define a workflow as a struct whose fields hold its input, with a
// handle method that receives a Run. Perform durable work through the
// run's operations, such as workflow.step, Run.do, Run.sleep and
// workflow.wait_for:
//
//	fn (o OnboardUser) handle(mut run workflow.Run) ! {
//		run.do('send welcome email', o.send_welcome_email)!
//		run.sleep(3 * 24 * time.hour)!
//		projects := workflow.step[int](mut run, 'count projects', o.count_projects)!
//		if projects > 0 {
//			return
//		}
//		run.do('send tips', o.send_tips)!
//	}
//
// Register workflow types in laravel.Options.workflows with
// workflow.define[OnboardUser](), and start runs with start or
// start_once. Each advance runs as a queued job: the worker calls handle
// from the top, returns previously recorded results from the journal
// without re-running completed operations, and executes the first
// unrecorded operation. When a run must wait for a sleep, a Token, or a
// step retry, that operation suspends the run: it returns a Suspended
// error, which handle passes on with `!`, and the advance ends so a later
// job resumes from the same point. The Go port ends the goroutine
// instead, which V can't.
module workflow

import context
import sync
import time
import x.json2
import laravel.log

// RunID uniquely identifies a workflow run as a UUIDv7 string, so IDs sort
// in creation order and can be stored in UUID or text database columns.
pub type RunID = string

// Status represents the lifecycle state of a workflow run or a journal
// entry.
pub enum Status {
	// pending indicates a run waiting for its first advance or a journal
	// entry that has not finished yet.
	pending
	// running indicates a run currently held and advanced by a worker.
	running
	// waiting indicates a run suspended on a sleep, a token wait, or a step
	// retry backoff.
	waiting
	// completed indicates a run whose handle returned without an error or
	// an entry that finished.
	completed
	// failed indicates a run that returned an error or violated a replay
	// rule, or a step that exhausted its tries.
	failed
	// cancelled indicates a run stopped by cancel or workflow:cancel.
	cancelled
}

// parse_status parses a status name such as pending or failed into a
// Status. It returns an error if name is not a recognized status.
pub fn parse_status(name string) !Status {
	return match name {
		'pending' { Status.pending }
		'running' { Status.running }
		'waiting' { Status.waiting }
		'completed' { Status.completed }
		'failed' { Status.failed }
		'cancelled' { Status.cancelled }
		else { error('workflow: "${name}" isn\'t a status: use pending, running, waiting, completed, failed, or cancelled') }
	}
}

// ended reports whether s is a terminal status (completed, failed, or
// cancelled) that will not advance again.
pub fn (s Status) ended() bool {
	return s in [.completed, .failed, .cancelled]
}

// Token identifies an external signal that a run waits for and specifies
// the type T of the value delivered by resume. Define a helper function so
// the workflow and the resuming caller share the same token format and
// type:
//
//	fn decision(expense_id i64) workflow.Token[Decision] {
//		return workflow.token[Decision]('expenses.${expense_id}.decision')
//	}
//
// A token is an identifier, not a secret. The Go port's Token[T] is a
// string type; V has no generic type alias, so this is a struct that holds
// the string.
pub struct Token[T] {
pub:
	name string
}

// token returns the Token called name whose values are of type T.
pub fn token[T](name string) Token[T] {
	return Token[T]{
		name: name
	}
}

// str returns the token's name.
pub fn (t Token[T]) str() string {
	return t.name
}

// Options configures a workflow's default behavior. Implement a
// workflow_options() workflow.Options method on a workflow struct to set
// them:
//
//	fn (c Checkout) workflow_options() workflow.Options {
//		return workflow.Options{queue: 'workflows'}
//	}
pub struct Options {
pub:
	// queue names the default queue for the workflow's advance jobs unless
	// overridden by on_queue. An empty string uses the connection's
	// default queue.
	queue string
}

// WorkflowNamer is a workflow that names itself, in place of its type's
// name with its module.
pub interface WorkflowNamer {
	workflow_name() string
}

// WorkflowOptioner is a workflow with options of its own.
pub interface WorkflowOptioner {
	workflow_options() Options
}

// RunHandler is a workflow: its handle runs the workflow.
pub interface RunHandler {
	handle(mut run Run) !
}

// OutputHandler is a workflow whose handle returns its output, which
// workflow:show and find show.
pub interface OutputHandler[T] {
	handle(mut run Run) !T
}

// WorkflowFailer is a workflow with a failed method, which runs once the
// run fails for good, before RunFailed is dispatched.
pub interface WorkflowFailer {
	failed(ctx context.Context, err IError) !
}

// Definition is a workflow type the application knows, which define and
// define_with_output make.
pub struct Definition {
pub:
	// name is the workflow's registered name: its type with its module,
	// such as workflows.OnboardUser, or what workflow_name returns.
	name string
	// type_name is V's name of the type.
	type_name string
mut:
	options Options
	problem string
	// handle decodes the run's input and runs it, and returns its output
	// as JSON.
	handle fn (input string, mut run Run) !string = unsafe { nil }
	// failed decodes the run's input and runs its failed method, or is nil.
	failed fn (ctx context.Context, input string, cause IError) ! = unsafe { nil }
}

// define returns the definition of the workflow type W, which has a
// method handle(mut run workflow.Run) !, and may have failed,
// workflow_name and workflow_options. List it in
// laravel.Options.workflows.
pub fn define[W]() Definition {
	mut d := definition_of[W]()
	$if W is RunHandler {
		d.handle = fn [W](input string, mut run Run) !string {
			w := decode_input[W](input, run.workflow)!
			w.handle(mut run)!
			return 'null'
		}
	} $else {
		d.problem = "${typeof[W]().name} isn't a workflow: give it a method handle(mut run workflow.Run) !, or list it with workflow.define_with_output for a handle that returns a value"
	}
	return d
}

// define_with_output returns the definition of the workflow type W whose
// handle returns a value of type T, its output.
pub fn define_with_output[W, T]() Definition {
	mut d := definition_of[W]()
	$if W is OutputHandler[T] {
		d.handle = fn [W, T](input string, mut run Run) !string {
			w := decode_input[W](input, run.workflow)!
			output := w.handle(mut run)!
			return json2.encode(output)
		}
	} $else {
		d.problem = 'the method ${typeof[W]().name}.handle has the wrong signature: it takes (mut run workflow.Run) and returns !${typeof[T]().name}'
	}
	return d
}

// name_of returns the registered name of the workflow type W: its type's
// name, or what its workflow_name method returns.
pub fn name_of[W]() string {
	return definition_of[W]().name
}

fn definition_of[W]() Definition {
	holder := []W{len: 1}
	mut name := typeof[W]().name
	$if W is WorkflowNamer {
		name = holder[0].workflow_name()
	}
	mut options := Options{}
	$if W is WorkflowOptioner {
		options = holder[0].workflow_options()
	}
	mut d := Definition{
		name:      name
		type_name: typeof[W]().name
		options:   options
	}
	if name == '' {
		d.problem = 'the workflow ${typeof[W]().name} has an empty workflow_name'
	}
	$if W is WorkflowFailer {
		d.failed = fn [W](ctx context.Context, input string, cause IError) ! {
			w := decode_input[W](input, typeof[W]().name)!
			w.failed(ctx, cause)!
		}
	}
	return d
}

// decode_input returns the workflow value that input holds.
fn decode_input[W](input string, name string) !W {
	return json2.decode[W](input) or {
		return error('the input of the workflow ${name} doesn\'t decode as ${typeof[W]().name}: ${decode_message(err)}')
	}
}

// decode_message returns what a JSON decoding error says, on one line,
// without the excerpt of the JSON that x.json2 colors.
fn decode_message(err IError) string {
	return err.msg().split('\n').map(it.trim_space()).filter(it != '' && !it.contains('\x1b') && !it.contains('\\e[')).join(' ')
}

// Config configures the Workflows registry built by new.
pub struct Config {
pub:
	// workflows lists the definition of each workflow type the application
	// starts.
	workflows []Definition
	// store persists workflow runs and journals. None uses a MemoryStore.
	store ?Store
	// logger receives warning logs when a step fails and is scheduled for
	// retry.
	logger ?&log.Logger
}

// Workflows holds an application's registered workflow definitions and
// their backing Store. Retrieve the application's instance with from.
@[heap]
pub struct Workflows {
mut:
	store   Store
	by_name map[string]Definition
	// by_type maps each type's name to its definition's name.
	by_type map[string]string
	logger  ?&log.Logger
	mu      &sync.RwMutex = sync.new_rwmutex()
	starts  ?Recorder
}

// new constructs a Workflows registry from cfg. It returns an error if a
// workflow lacks a valid handle, has an empty name, or collides with
// another workflow's name, each problem on a line of its own.
pub fn new(cfg Config) !&Workflows {
	mut w := &Workflows{
		store:  cfg.store or { Store(new_memory_store()) }
		logger: cfg.logger
	}
	mut problems := []string{}
	for d in cfg.workflows {
		if d.problem != '' {
			problems << 'workflow: ${d.problem}'
			continue
		}
		if other := w.by_name[d.name] {
			if other.type_name != d.type_name {
				problems << 'workflow: ${other.type_name} and ${d.type_name} are both named ${d.name}: give one a workflow_name method'
				continue
			}
		}
		w.by_name[d.name] = d
		w.by_type[d.type_name] = d.name
	}
	if problems.len > 0 {
		return error(problems.join('\n'))
	}
	return w
}

const workflows_key = 'laravel.workflow.workflows'

// with_workflows returns a copy of ctx carrying an application's
// workflows. An application's contexts carry them already.
pub fn with_workflows(ctx context.Context, w &Workflows) context.Context {
	return context.with_value(ctx, workflows_key, context.Any(w))
}

// workflows_of returns the workflows ctx carries, if any.
pub fn workflows_of(ctx context.Context) ?&Workflows {
	if v := ctx.value(workflows_key) {
		if v is &Workflows {
			return v
		}
	}
	return none
}

// from returns the Workflows registry of the application ctx carries. Use
// it for operations not covered by the module's functions, such as
// querying the backing Store directly:
//
//	runs := workflow.from(ctx).store().list(ctx, workflow.Filter{status: .failed})!
//
// from panics if ctx carries no application.
pub fn from(ctx context.Context) &Workflows {
	return from_function(ctx, 'workflow.from')
}

// from_function returns the application's workflows, naming function in
// the panic.
fn from_function(ctx context.Context, function string) &Workflows {
	return workflows_of(ctx) or {
		panic(function +
			' needs an application with workflows, but the application has none: build it with laravel.new')
	}
}

// store returns the backing Store that persists workflow runs.
pub fn (w &Workflows) store() Store {
	return w.store
}

// definition_named returns the definition called name.
fn (w &Workflows) definition_named(name string) ?Definition {
	return w.by_name[name] or { return none }
}

// definition_of_type returns the definition of the workflow type called
// type_name.
fn (w &Workflows) definition_of_type(type_name string) !Definition {
	name := w.by_type[type_name] or {
		return error("workflow: ${type_name} isn't a workflow the application knows: add workflow.define[${type_name.all_after_last('.')}]() to laravel.Options.workflows")
	}
	return w.by_name[name] or { error('workflow: ${type_name} has no definition') }
}
