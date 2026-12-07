module laravel

import laravel.auth
import laravel.config
import laravel.log
import laravel.mail
import laravel.mail.resend
import laravel.mail.ses
import laravel.storage

// app_mailers returns the application's mailers: Laravel's log and resend
// mailers, then packages', then the application's own, each replacing a
// mailer of the same name, and the failover mailer. It returns the
// problems it finds, for startup.
fn app_mailers(cfg &config.Config, logger &log.Logger, root string, disks storage.Disk, packages map[string]mail.Transport, own map[string]mail.Transport) (&mail.Mailers, []string) {
	mut transports := map[string]mail.Transport{}
	transports['log'] = mail.LogTransport{
		logger: logger.in_package('laravel/mail')
	}
	transports['resend'] = &resend.Transport{
		key: cfg.mail.resend.key
	}
	transports['ses'] = mail.Transport(ses.new(cfg.mail.ses))
	for name, transport in packages {
		transports[name] = transport
	}
	for name, transport in own {
		transports[name] = transport
	}
	return mail.new(
		config:     cfg
		transports: transports
		logger:     logger.in_package('laravel/mail')
		base_path:  root
		disks:      disk_opener(cfg, disks)
	)
}

// disk_opener opens the application's disks for attachments made with
// mail.attach_disk.
fn disk_opener(cfg &config.Config, disks storage.Disk) mail.DiskOpener {
	names := cfg.filesystems.disks.keys()
	return fn [names, disks] (name string) !mail.Files {
		if name !in names {
			return error("there's no disk named ${name} in config.filesystems.disks")
		}
		return mail.Files(disks.disk(name))
	}
}

// laravel_views are Laravel's own views, which the application's views
// reach in the laravel namespace, such as laravel::mail.message.
fn laravel_views() map[string]string {
	mut files := map[string]string{}
	for name, text in mail.views {
		files[name] = text
	}
	for name, text in auth.views {
		files[name] = text
	}
	return files
}
