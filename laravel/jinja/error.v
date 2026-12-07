// Module jinja is a port of MiniJinja 2.24, the Jinja engine the Rust
// port's views use, with the features the Rust port turns on.
module jinja

// ErrorKind is the kind of a template error, as MiniJinja's.
pub enum ErrorKind {
	non_primitive
	non_key
	invalid_operation
	syntax_error
	template_not_found
	too_many_arguments
	missing_argument
	unknown_filter
	unknown_test
	unknown_function
	unknown_method
	bad_escape
	undefined_error
	bad_serialization
	cannot_deserialize
	bad_include
	eval_block
	cannot_unpack
	write_failure
	unknown_block
	out_of_fuel
	invalid_delimiter
}

// description is the kind's text in an error message.
pub fn (k ErrorKind) description() string {
	return match k {
		.non_primitive { 'not a primitive' }
		.non_key { 'not a key type' }
		.invalid_operation { 'invalid operation' }
		.syntax_error { 'syntax error' }
		.template_not_found { 'template not found' }
		.too_many_arguments { 'too many arguments' }
		.missing_argument { 'missing argument' }
		.unknown_filter { 'unknown filter' }
		.unknown_function { 'unknown function' }
		.unknown_test { 'unknown test' }
		.unknown_method { 'unknown method' }
		.bad_escape { 'bad string escape' }
		.undefined_error { 'undefined value' }
		.bad_serialization { 'could not serialize to value' }
		.bad_include { 'could not render include' }
		.eval_block { 'could not render block' }
		.cannot_unpack { 'cannot unpack' }
		.write_failure { 'failed to write output' }
		.cannot_deserialize { 'cannot deserialize' }
		.unknown_block { 'unknown block' }
		.out_of_fuel { 'engine ran out of fuel' }
		.invalid_delimiter { 'invalid custom delimiters' }
	}
}

// debug_name is the kind as Rust's Debug writes it: InvalidOperation.
pub fn (k ErrorKind) debug_name() string {
	return match k {
		.non_primitive { 'NonPrimitive' }
		.non_key { 'NonKey' }
		.invalid_operation { 'InvalidOperation' }
		.syntax_error { 'SyntaxError' }
		.template_not_found { 'TemplateNotFound' }
		.too_many_arguments { 'TooManyArguments' }
		.missing_argument { 'MissingArgument' }
		.unknown_filter { 'UnknownFilter' }
		.unknown_test { 'UnknownTest' }
		.unknown_function { 'UnknownFunction' }
		.unknown_method { 'UnknownMethod' }
		.bad_escape { 'BadEscape' }
		.undefined_error { 'UndefinedError' }
		.bad_serialization { 'BadSerialization' }
		.cannot_deserialize { 'CannotDeserialize' }
		.bad_include { 'BadInclude' }
		.eval_block { 'EvalBlock' }
		.cannot_unpack { 'CannotUnpack' }
		.write_failure { 'WriteFailure' }
		.unknown_block { 'UnknownBlock' }
		.out_of_fuel { 'OutOfFuel' }
		.invalid_delimiter { 'InvalidDelimiter' }
	}
}

// TemplateError is an error of the engine: its kind, an optional detail,
// and where in which template it happened.
pub struct TemplateError {
	Error
pub mut:
	kind       ErrorKind
	detail     ?string
	name       ?string
	lineno     int
	span       ?Span
	source     ?IError
	debug_info ?&DebugInfo
}

// new_error returns an error of a kind with a detail.
pub fn new_error(kind ErrorKind, detail string) TemplateError {
	return TemplateError{
		kind:   kind
		detail: detail
	}
}

// error_of returns an error of a kind with no detail.
pub fn error_of(kind ErrorKind) TemplateError {
	return TemplateError{
		kind: kind
	}
}

fn new_not_found(name string) TemplateError {
	return new_error(.template_not_found, 'template ${debug_str(name)} does not exist')
}

// msg is the error as MiniJinja displays it: the kind, its detail, and the
// template and line.
pub fn (e TemplateError) msg() string {
	mut out := if detail := e.detail {
		'${e.kind.description()}: ${detail}'
	} else {
		e.kind.description()
	}
	if name := e.name {
		out += ' (in ${name}:${e.lineno})'
	}
	return out
}

// line returns the error's line, or none.
pub fn (e TemplateError) line() ?int {
	if e.lineno > 0 {
		return e.lineno
	}
	return none
}

fn (mut e TemplateError) set_filename_and_line(filename string, lineno int) {
	e.name = filename
	e.lineno = lineno
}

fn (mut e TemplateError) set_filename_and_span(filename string, span Span) {
	e.name = filename
	e.span = span
	e.lineno = span.start_line
}

// with_source returns the error with the error that caused it.
pub fn (e TemplateError) with_source(source IError) TemplateError {
	return TemplateError{
		...e
		source: source
	}
}

// debug is the error as Rust's alternate Debug writes it, the way
// MiniJinja's tests print it.
pub fn (e TemplateError) debug() string {
	mut lines := ['Error {', '    kind: ${e.kind.debug_name()},']
	if detail := e.detail {
		lines << '    detail: ${debug_str(detail)},'
	}
	if name := e.name {
		lines << '    name: ${debug_str(name)},'
	}
	if line := e.line() {
		lines << '    line: ${line},'
	}
	if source := e.source {
		lines << '    source: ${source_debug(source)},'
	}
	lines << '}'
	return lines.join('\n')
}

fn source_debug(source IError) string {
	if source is TemplateError {
		return source.debug().replace('\n', '\n    ')
	}
	return source.msg()
}

// as_template_error returns err as a TemplateError, wrapping any other
// error as an invalid operation.
pub fn as_template_error(err IError) TemplateError {
	if err is TemplateError {
		return err
	}
	return new_error(.invalid_operation, err.msg())
}

// is_kind reports whether err is a template error of the kind.
pub fn is_kind(err IError, kind ErrorKind) bool {
	if err is TemplateError {
		return err.kind == kind
	}
	return false
}
