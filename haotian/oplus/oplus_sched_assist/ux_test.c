// SPDX-License-Identifier: GPL-2.0-only
// clang -Wall -Werror ux_test.c -o ux_test; run as an app UID with --device on target.
#include <assert.h>
#include <errno.h>
#include <limits.h>
#include <string.h>
#include "ux_task_app.h"
#ifdef __linux__
#include <fcntl.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#define GET _IOR(0x27, 0, int[2])
#define PUT _IOW(0x27, 1, int[3])
static void device(void)
{
	int fd = open("/proc/oplus_scheduler/sched_assist/ux_task_app", O_RDWR);
	int a[] = {getpid(), getpid(), 1}, status;
	char buf[40];
	int n = snprintf(buf, sizeof(buf), "p %d %d 129", a[0], a[1]);
	pid_t child;

	assert(fd >= 0 && ioctl(fd, GET, a) == 0);
	assert(write(fd, buf, n) == n && ioctl(fd, GET, a) == 1);
	assert(write(fd, "p 1", 3) == -1 && errno == EINVAL);
	child = fork();
	assert(child >= 0);
	if (!child) {
		a[0] = a[1] = getpid();
		assert(ioctl(fd, GET, a) < 0 && errno == EPERM);
		assert(ioctl(fd, PUT, a) < 0 && errno == EPERM);
		_exit(0);
	}
	assert(waitpid(child, &status, 0) == child && status == 0);
	assert(ioctl(fd, PUT, a) == 0 && ioctl(fd, GET, a) == 0);
	close(fd);
}
#endif
int main(int argc, char **argv)
{
	int a[3];

	assert(!ux_parse("p 3402 3443 129", a));
	assert(a[0] == 3402 && a[1] == 3443 && a[2] == 129);
	assert(!ux_parse("p 1 2 0\n", a));
	assert(ux_parse("p 1 2", a) && ux_parse("p 1 2 0 4", a));
	assert(ux_parse("p 1 2 2147483648", a) && ux_parse("p -1 1 0", a));
	assert(ux_update(0, 136) == UX_LISTPICK);
	assert(ux_update(UX_LISTPICK, 256) == 0);
	assert(ux_update(0, 129) == 1 && ux_update(1, 130) == 3);
	assert(ux_update(3, 1) == 2 && ux_update(3, 0) == 0);
	assert(ux_update(3, 260) == 4 && ux_update(1, 384) == -EINVAL);
	assert(ux_update(1, 0x1000200) == 0x1000001);
	assert(ux_update(UX_SWIFT, 0) == UX_SWIFT && ux_update(0, -1) == -EINVAL);
#ifdef __linux__
	if (argc == 2 && !strcmp(argv[1], "--device"))
		device();
#endif
	return 0;
}
