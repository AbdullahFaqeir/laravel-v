module notification

import context
import laravel.mail

const mail_channel = 'mail'

// new_mail_channel returns the channel that sends notification email. It
// sends through the notifier's mailer, so the mail fake records it like
// any other email.
fn new_mail_channel() Channel {
	return Channel{
		name:            mail_channel
		message_type:    typeof[&mail.Email]().name
		notifiable_type: typeof[mail.Recipient]().name
		route:           fn (notifiable Notifiable) Found {
			mut address := mail.Address{}
			if notifiable is Routes {
				value := notifiable[mail_channel] or { return Found{
					receives: true
				} }
				if value is mail.Address {
					address = value
				} else {
					panic('notification: the mail route in notification.Routes is a ${value.type_name()}, but the channel takes a mail.Address')
				}
			} else if notifiable is mail.Recipient {
				address = notifiable.mail_address()
			} else {
				return Found{}
			}
			if address == mail.Address{} {
				return Found{
					receives: true
				}
			}
			return Found{
				route:    Route(address)
				has:      true
				receives: true
			}
		}
		same:            fn (a Route, b Route) bool {
			if a is mail.Address {
				if b is mail.Address {
					return a == b
				}
			}
			return false
		}
		accepts:         fn (_ Message) bool {
			return false
		}
		check:           fn (_ Message) ! {}
		describe:        fn (route Route, message Message) string {
			to := route as mail.Address
			email := message as &mail.Email
			return 'mail to ${to}: ${go_quote(email.subject)}'
		}
	}
}

// render builds the email a recipient receives, addressed to it.
fn (app &App) render(ctx context.Context, mailable mail.Mailable, to mail.Address) !&mail.Email {
	mailer := app.mailer or { panic('notification: the notifier has no mailer: set Options.mailer') }
	return mailer.to(to).render(ctx, mailable)
}

// send_mail sends a notification's email through the notifier's mailer.
fn (app &App) send_mail(ctx context.Context, email &mail.Email) ! {
	mailer := app.mailer or { panic('notification: the notifier has no mailer: set Options.mailer') }
	mailer.send_email(ctx, email)!
}
