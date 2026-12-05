#include <sys/stat.h>

// laravel_vite_mtime writes a file's modification time to the nanosecond,
// returning stat's result.
static inline int laravel_vite_mtime(const char* path, long long* sec, long long* nsec) {
	struct stat s;
	int rc = stat(path, &s);
	if (rc == 0) {
		*sec = (long long)s.st_mtim.tv_sec;
		*nsec = (long long)s.st_mtim.tv_nsec;
	}
	return rc;
}
