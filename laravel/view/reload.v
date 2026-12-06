module view

import crypto.rand
import os

// reload_path is where pages that Vite's development server serves listen
// for the application to restart, in debug mode, as the Rust port's
// view::reload: the stream sends the process's boot ID, so a page that
// sees another ID knows the code changed.
pub const reload_path = '/_laravel/reload'

const boot = new_boot_id()

fn new_boot_id() string {
	bytes := rand.bytes(8) or {
		pid := u64(os.getpid())
		mut out := []u8{len: 8}
		for i in 0 .. 8 {
			out[7 - i] = u8(pid >> (8 * i))
		}
		out
	}
	return bytes.hex()
}

// boot_id is the process's ID on the reload stream.
pub fn boot_id() string {
	return boot
}

// boot_event is the reload stream's event that carries the boot ID.
pub fn boot_event() string {
	return 'event: boot\ndata: ${boot}\n\n'
}

// reload_script is the page's side of reloading, sent with Vite's tags
// while its development server runs in debug mode. When the stream
// answers with another process's ID, the script dispatches a cancelable
// laravel:restarted event on the document, then reloads the page unless
// a listener prevented it.
pub fn reload_script(nonce string) string {
	nonce_attr := if nonce == '' { '' } else { ' nonce="${escape_attribute(nonce)}"' }
	return '<script type="module"${nonce_attr}>
if (!window.__laravelReload) {
    window.__laravelReload = true;
    let boot = "${boot}";
    const connect = () => {
        const source = new EventSource("${reload_path}");
        source.addEventListener("boot", (event) => {
            if (event.data === boot) return;
            boot = event.data;
            if (document.dispatchEvent(new Event("laravel:restarted", { cancelable: true }))) location.reload();
        });
        source.onerror = () => {
            source.close();
            setTimeout(connect, 500);
        };
    };
    connect();
}
</script>'
}

fn escape_attribute(value string) string {
	return value.replace_each(['&', '&amp;', '"', '&quot;', '<', '&lt;', '>', '&gt;'])
}
