/*
 * How long requests take: random reads of 4 KiB, one at a time.
 *	latency DEVICE SECONDS
 */
#include <sys/ioctl.h>
#include <sys/dkio.h>

#include <err.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

#define SIZE	4096
#define MOST	1000000

static int
compare(const void *a, const void *b)
{
	double x = *(const double *)a, y = *(const double *)b;

	return (x > y) - (x < y);
}

static double
now(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec * 1e3 + ts.tv_nsec / 1e6;
}

int
main(int argc, char **argv)
{
	static double took[MOST];
	static char data[SIZE];
	double start, before, sum = 0;
	off_t size;
	int fd, n = 0;

	if (argc != 3)
		errx(2, "usage: latency DEVICE SECONDS");
	if ((fd = open(argv[1], O_RDONLY)) == -1)
		err(1, "%s", argv[1]);
	if (ioctl(fd, DIOCGMEDIASIZE, &size) == -1)
		err(1, "size");
	start = now();
	while (n < MOST && (before = now()) < start + atof(argv[2]) * 1e3) {
		if (pread(fd, data, SIZE,
		    (off_t)arc4random_uniform(size / SIZE) * SIZE) != SIZE)
			err(1, "read");
		sum += took[n++] = now() - before;
	}
	qsort(took, n, sizeof(took[0]), compare);
	printf("%d reads, average %.1f ms, 99%% within %.1f ms, worst %.1f ms\n",
	    n, sum / n, took[n * 99 / 100], took[n - 1]);
	return 0;
}
