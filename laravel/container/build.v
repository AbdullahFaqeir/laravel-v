module container

import laravel.meta

// build makes a T from its fields: each field marked
// `@[laravel.container.Inject]` is resolved from the container, and every other
// field starts from its default. A field of type &S receives the service
// S, and a field of an interface type receives the service registered
// under that interface.
pub fn (mut r Resolver) build[T]() !&T {
	mut target := &T{}
	r.fill[T](mut target)!
	return target
}

// fill resolves the fields of a struct that are marked
// `@[laravel.container.Inject]`.
pub fn (mut r Resolver) fill[T](mut target T) ! {
	$for field in T.fields {
		if meta.has(field.attrs, 'Inject') {
			owner := typeof[T]().name
			if field.is_option {
				return error('the field `${owner}.${field.name}` can\'t be injected: an injected field is a `&Service` or an interface, not an option')
			}
			$if field.typ is $interface {
				name := typeof(target.$(field.name)).name
				id := r.container.id_named(name, field.typ)
				box := r.container.resolve_for(Product{id, name}, r.scope, r.ctx) or {
					return error('filling `${owner}.${field.name}` failed: ${err.msg()}')
				}
				unsafe {
					vmemcpy(&target.$(field.name), box, int(sizeof(target.$(field.name))))
				}
			} $else {
				if field.indirections != 1 {
					return error('the field `${owner}.${field.name}` can\'t be injected: an injected field is a `&Service` or an interface')
				}
				name := typeof(target.$(field.name)).name.trim_left('&')
				id := r.container.pointer_to(field.typ) or {
					return error('filling `${owner}.${field.name}` failed: ${unregistered(name,
						'').msg()}')
				}
				ptr := r.container.resolve_for(Product{id, name}, r.scope, r.ctx) or {
					return error('filling `${owner}.${field.name}` failed: ${err.msg()}')
				}
				unsafe {
					*(&voidptr(&target.$(field.name))) = ptr
				}
			}
		}
	}
}

// pointer_to returns the service that a field of a pointer type holds.
fn (mut c Container) pointer_to(pointer int) ?int {
	c.mu.rlock()
	id := c.pointers[pointer] or {
		c.mu.runlock()
		return none
	}
	c.mu.runlock()
	return id
}
