module notification

import context
import time

const notifier_key = 'laravel.notification'

// with_notifier returns ctx carrying an application's notifier, which the
// module's functions use.
pub fn with_notifier(ctx context.Context, notifier &Notifier) context.Context {
	return context.with_value(ctx, notifier_key, context.Any(notifier))
}

// notifier_of returns the notifier ctx carries, if any.
pub fn notifier_of(ctx context.Context) ?&Notifier {
	if value := ctx.value(notifier_key) {
		if value is &Notifier {
			return value
		}
	}
	return none
}

// send delivers a notification at once to each recipient, through the
// application's notifier, as Notifier.send does:
//
//	notification.send(r, InvoicePaid{invoice}, [customer])!
//
// It panics when ctx carries no application, such as
// context.background().
pub fn send[T, N](ctx context.Context, notice T, notifiables []N) ! {
	send_list(Notifier{}.bind(ctx, 'notification.send'), ctx, notice, notifiables)!
}

// queue queues a notification for each recipient, through the
// application's notifier, as Notifier.queue does:
//
//	notification.queue(r, InvoicePaid{invoice}, [customer])!
pub fn queue[T, N](ctx context.Context, notice T, notifiables []N) ! {
	queue_list(Notifier{}.bind(ctx, 'notification.queue'), ctx, notice, notifiables)!
}

// send_all delivers a notification at once to each item of a list when
// the notification takes a pointer, such as the models a query returned:
//
//	users := model.query[models.User]().get(r)!
//	notification.send_all(r, WeeklyDigest{}, users)!
pub fn send_all[T, N](ctx context.Context, notice T, notifiables []N) ! {
	send_list(Notifier{}.bind(ctx, 'notification.send_all'), ctx, notice, pointers(notifiables))!
}

// queue_all queues a notification for each item of a list when the
// notification takes a pointer, such as the models a query returned.
pub fn queue_all[T, N](ctx context.Context, notice T, notifiables []N) ! {
	queue_list(Notifier{}.bind(ctx, 'notification.queue_all'), ctx, notice, pointers(notifiables))!
}

// on_connection returns a notifier that queues jobs on the queue
// connection called name. It takes the application from the ctx that
// send or queue is given:
//
//	notification.on_connection('redis').queue(r, InvoicePaid{invoice}, [customer])!
pub fn on_connection(name string) Notifier {
	return Notifier{}.on_connection(name)
}

// on_queue returns a notifier that queues jobs on the queue called name:
//
//	notification.on_queue('notifications').queue(r, InvoicePaid{invoice}, [customer])!
pub fn on_queue(name string) Notifier {
	return Notifier{}.on_queue(name)
}

// delay returns a notifier that holds queued notifications for d:
//
//	notification.delay(10 * time.minute).queue(r, InvoicePaid{invoice}, [customer])!
pub fn delay(d time.Duration) Notifier {
	return Notifier{}.delay(d)
}

// bind returns the notifier with the application ctx carries, when it
// has none yet. function names the function that needed it, for the
// panic when ctx carries none.
fn (n Notifier) bind(ctx context.Context, function string) Notifier {
	if !isnil(n.app) {
		return n
	}
	app := notifier_of(ctx) or {
		panic(function +
			" needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
	}
	return Notifier{
		...n
		app: app.app
	}
}
