// C helpers for Laravel's PostgreSQL driver.
#ifndef LARAVEL_POSTGRES_SHIM_H
#define LARAVEL_POSTGRES_SHIM_H

// The client library prints the server's notices, such as "relation
// already exists, skipping", to standard error unless something else
// takes them. A notice isn't a failure, so the driver drops them.
static void laravel_pg_drop_notice(void *arg, const char *message) {
	(void)arg;
	(void)message;
}

static inline void laravel_pg_quiet(PGconn *conn) {
	PQsetNoticeProcessor(conn, laravel_pg_drop_notice, NULL);
}

#endif
