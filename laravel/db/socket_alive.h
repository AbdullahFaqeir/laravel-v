// laravel_socket_alive reports whether an idle database connection's
// socket is still open and quiet: 0 when the server has closed it, or has
// sent something nobody asked for, such as a notice that it is shutting down.
#ifndef LARAVEL_SOCKET_ALIVE_H
#define LARAVEL_SOCKET_ALIVE_H

#ifdef _WIN32
static inline int laravel_socket_alive(long long fd) {
	(void)fd;
	return 1;
}
#else
#include <errno.h>
#include <sys/types.h>
#include <sys/socket.h>

static inline int laravel_socket_alive(long long fd) {
	char byte;
	ssize_t n;
	if (fd < 0) {
		return 0;
	}
	do {
		n = recv((int)fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT);
	} while (n < 0 && errno == EINTR);
	if (n < 0) {
		return errno == EAGAIN || errno == EWOULDBLOCK;
	}
	return 0;
}
#endif

#endif
