// C helpers for Laravel's MySQL driver. They keep the parts of the client
// library that differ between MySQL's and MariaDB's headers in one place.
#ifndef LARAVEL_MYSQL_SHIM_H
#define LARAVEL_MYSQL_SHIM_H

#include <stdlib.h>
#include <string.h>

#if defined(MARIADB_BASE_VERSION) || defined(MARIADB_VERSION_ID) || \
	defined(MARIADB_PACKAGE_VERSION_ID) || defined(LIBMARIADB)
#define LARAVEL_MARIADB_CLIENT 1
typedef my_bool laravel_my_bool;
#elif defined(MYSQL_VERSION_ID) && MYSQL_VERSION_ID >= 80000
typedef bool laravel_my_bool;
#else
typedef my_bool laravel_my_bool;
#endif

// laravel_mysql_tls asks for TLS: 1 requires it and verifies the server's
// certificate, 2 requires it without verifying, 3 uses it when the server
// offers it, and 0 turns it off.
static inline int laravel_mysql_tls(MYSQL *conn, int mode) {
#ifdef LARAVEL_MARIADB_CLIENT
	my_bool on = 1, off = 0;
	if (mode == 1) {
		return mysql_optionsv(conn, MYSQL_OPT_SSL_ENFORCE, &on) |
			mysql_optionsv(conn, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &on);
	}
	if (mode == 2) {
		return mysql_optionsv(conn, MYSQL_OPT_SSL_ENFORCE, &on) |
			mysql_optionsv(conn, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &off);
	}
	if (mode == 0) {
		return mysql_optionsv(conn, MYSQL_OPT_SSL_ENFORCE, &off) |
			mysql_optionsv(conn, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &off);
	}
	return 0;
#else
	unsigned int ssl_mode = mode == 1 ? SSL_MODE_VERIFY_IDENTITY
		: mode == 2 ? SSL_MODE_REQUIRED
		: mode == 3 ? SSL_MODE_PREFERRED
		: SSL_MODE_DISABLED;
	return mysql_options(conn, MYSQL_OPT_SSL_MODE, &ssl_mode);
#endif
}

// laravel_mysql_socket returns the connection's socket.
static inline long long laravel_mysql_socket(MYSQL *conn) {
#ifdef LARAVEL_MARIADB_CLIENT
	return (long long)mysql_get_socket(conn);
#else
	return (long long)conn->net.fd;
#endif
}

static inline int laravel_mysql_timeout(MYSQL *conn, unsigned int seconds) {
	return mysql_options(conn, MYSQL_OPT_CONNECT_TIMEOUT, &seconds);
}

static inline int laravel_mysql_charset(MYSQL *conn, const char *name) {
	return mysql_options(conn, MYSQL_SET_CHARSET_NAME, name);
}

// A statement's values, bound by position.
typedef struct {
	MYSQL_BIND *binds;
	unsigned long *lengths;
	long long *integers;
	double *floats;
} laravel_params;

static inline laravel_params *laravel_params_new(unsigned int count) {
	unsigned int n = count ? count : 1;
	laravel_params *p = (laravel_params *)calloc(1, sizeof(laravel_params));
	if (!p) return NULL;
	p->binds = (MYSQL_BIND *)calloc(n, sizeof(MYSQL_BIND));
	p->lengths = (unsigned long *)calloc(n, sizeof(unsigned long));
	p->integers = (long long *)calloc(n, sizeof(long long));
	p->floats = (double *)calloc(n, sizeof(double));
	return p;
}

static inline void laravel_params_free(laravel_params *p) {
	if (!p) return;
	free(p->binds);
	free(p->lengths);
	free(p->integers);
	free(p->floats);
	free(p);
}

static inline void *laravel_params_binds(laravel_params *p) {
	return p->binds;
}

static inline void laravel_param_null(laravel_params *p, unsigned int i) {
	p->binds[i].buffer_type = MYSQL_TYPE_NULL;
}

static inline void laravel_param_integer(laravel_params *p, unsigned int i, long long value, int is_unsigned) {
	p->integers[i] = value;
	p->binds[i].buffer_type = MYSQL_TYPE_LONGLONG;
	p->binds[i].buffer = &p->integers[i];
	p->binds[i].is_unsigned = is_unsigned ? 1 : 0;
}

static inline void laravel_param_float(laravel_params *p, unsigned int i, double value) {
	p->floats[i] = value;
	p->binds[i].buffer_type = MYSQL_TYPE_DOUBLE;
	p->binds[i].buffer = &p->floats[i];
}

// The bytes must stay alive until the statement has run.
static inline void laravel_param_bytes(laravel_params *p, unsigned int i, const char *bytes, unsigned long length, int binary) {
	p->lengths[i] = length;
	p->binds[i].buffer_type = binary ? MYSQL_TYPE_BLOB : MYSQL_TYPE_STRING;
	p->binds[i].buffer = (void *)bytes;
	p->binds[i].buffer_length = length;
	p->binds[i].length = &p->lengths[i];
}

// A prepared statement's result, with every column read as text. The
// statement's result must be stored first, which is when the client works
// out how long each column's longest value is.
typedef struct {
	unsigned int count;
	MYSQL_BIND *binds;
	unsigned long *lengths;
	laravel_my_bool *nulls;
	laravel_my_bool *errors;
	char **buffers;
} laravel_columns;

static inline void laravel_columns_free(laravel_columns *c) {
	unsigned int i;
	if (!c) return;
	if (c->buffers) {
		for (i = 0; i < c->count; i++) free(c->buffers[i]);
	}
	free(c->buffers);
	free(c->binds);
	free(c->lengths);
	free(c->nulls);
	free(c->errors);
	free(c);
}

static inline laravel_columns *laravel_columns_bind(MYSQL_STMT *stmt, MYSQL_RES *meta) {
	unsigned int i, count = mysql_num_fields(meta);
	unsigned int n = count ? count : 1;
	MYSQL_FIELD *fields = mysql_fetch_fields(meta);
	laravel_columns *c = (laravel_columns *)calloc(1, sizeof(laravel_columns));
	if (!c) return NULL;
	c->count = count;
	c->binds = (MYSQL_BIND *)calloc(n, sizeof(MYSQL_BIND));
	c->lengths = (unsigned long *)calloc(n, sizeof(unsigned long));
	c->nulls = (laravel_my_bool *)calloc(n, sizeof(laravel_my_bool));
	c->errors = (laravel_my_bool *)calloc(n, sizeof(laravel_my_bool));
	c->buffers = (char **)calloc(n, sizeof(char *));
	if (!c->binds || !c->lengths || !c->nulls || !c->errors || !c->buffers) {
		laravel_columns_free(c);
		return NULL;
	}
	for (i = 0; i < count; i++) {
		// A stored result knows its longest value. Rows read as they come
		// start from the column's declared length, at most 4 KiB, and
		// laravel_column_refetch grows a buffer a longer value overflows.
		unsigned long size = fields[i].max_length;
		if (size == 0) size = fields[i].length < 4096 ? fields[i].length : 4096;
		size += 1;
		c->buffers[i] = (char *)malloc(size);
		if (!c->buffers[i]) {
			laravel_columns_free(c);
			return NULL;
		}
		c->binds[i].buffer_type = MYSQL_TYPE_STRING;
		c->binds[i].buffer = c->buffers[i];
		c->binds[i].buffer_length = size;
		c->binds[i].length = &c->lengths[i];
		c->binds[i].is_null = &c->nulls[i];
		c->binds[i].error = &c->errors[i];
	}
	if (mysql_stmt_bind_result(stmt, c->binds) != 0) {
		laravel_columns_free(c);
		return NULL;
	}
	return c;
}

// laravel_column_refetch reads again a column that its buffer cut short,
// into a buffer that holds all of it. It returns 0 when it did.
static inline int laravel_column_refetch(MYSQL_STMT *stmt, laravel_columns *c, unsigned int i) {
	unsigned long size = c->lengths[i] + 1;
	char *grown = (char *)realloc(c->buffers[i], size);
	if (!grown) return 1;
	c->buffers[i] = grown;
	c->binds[i].buffer = grown;
	c->binds[i].buffer_length = size;
	c->errors[i] = 0;
	if (mysql_stmt_fetch_column(stmt, &c->binds[i], i, 0) != 0) return 1;
	return mysql_stmt_bind_result(stmt, c->binds) != 0;
}

// laravel_socket_shutdown ends a connection's socket from another thread,
// which fails the statement that waits on it.
#include <sys/socket.h>
static inline void laravel_socket_shutdown(long long fd) {
	if (fd >= 0) shutdown((int)fd, SHUT_RDWR);
}

static inline int laravel_stmt_update_max_length(MYSQL_STMT *stmt) {
	laravel_my_bool on = 1;
	return mysql_stmt_attr_set(stmt, STMT_ATTR_UPDATE_MAX_LENGTH, &on);
}

static inline int laravel_column_is_null(laravel_columns *c, unsigned int i) {
	return c->nulls[i] ? 1 : 0;
}

static inline int laravel_column_truncated(laravel_columns *c, unsigned int i) {
	return c->errors[i] ? 1 : 0;
}

static inline unsigned long laravel_column_length(laravel_columns *c, unsigned int i) {
	return c->lengths[i];
}

static inline const char *laravel_column_bytes(laravel_columns *c, unsigned int i) {
	return c->buffers[i];
}

static inline MYSQL_FIELD *laravel_field_at(MYSQL_RES *meta, unsigned int i) {
	return &mysql_fetch_fields(meta)[i];
}

static inline unsigned long laravel_row_length(MYSQL_RES *result, unsigned int i) {
	unsigned long *lengths = mysql_fetch_lengths(result);
	return lengths ? lengths[i] : 0;
}

static inline const char *laravel_row_bytes(MYSQL_ROW row, unsigned int i) {
	return row[i];
}

#endif
