module redis

import context
import time
import laravel.session

// SessionStore keeps sessions in Redis under a prefix, each living the
// session lifetime from its last write.
pub struct SessionStore {
	prefix   string
	lifetime time.Duration
mut:
	client &Client
}

// new_session_store returns a store of sessions in client.
pub fn new_session_store(client &Client, prefix string, lifetime time.Duration) &SessionStore {
	return &SessionStore{
		client:   client
		prefix:   prefix
		lifetime: lifetime
	}
}

pub fn (mut s SessionStore) read(ctx context.Context, id string) !string {
	return s.client.get(ctx, s.prefix + id) or {
		if err is NilReply {
			return ''
		}
		return err
	}
}

// write stores a session's payload. A session that was read, but that
// another request destroyed since, as signing out does, stays destroyed.
pub fn (mut s SessionStore) write(ctx context.Context, id string, payload string, w session.Write) ! {
	s.client.set_args(ctx, s.prefix + id, payload,
		ttl:  lifetime(s.lifetime)
		mode: if w.existing { 'XX' } else { '' }
	) or {
		if err is NilReply {
			return
		}
		return err
	}
}

pub fn (mut s SessionStore) destroy(ctx context.Context, id string) ! {
	s.client.del(ctx, s.prefix + id)!
}
