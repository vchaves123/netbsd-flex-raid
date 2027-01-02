/*
 * Random reads and writes on a raw device, compared with a copy in memory:
 *	stress DEVICE SEED REQUESTS
 * Leaves the device full of its own data.
 */
#include <sys/ioctl.h>
#include <sys/dkio.h>

#include <err.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SECTOR	512
#define LONGEST	400		/* sectors: more than one request */

static uint64_t state;

static uint64_t
next(void)
{

	state ^= state << 13;
	state ^= state >> 7;
	state ^= state << 17;
	return state;
}

int
main(int argc, char **argv)
{
	off_t size, where = 0;
	size_t length, i;
	uint8_t *copy, *buf;
	int fd, force = 0;
	long n;

	if (argc != 4)
		errx(2, "usage: stress DEVICE SEED REQUESTS");
	state = strtoull(argv[2], NULL, 10) * 2654435761u + 1;
	if ((fd = open(argv[1], O_RDWR)) == -1)
		err(1, "%s", argv[1]);
	if (ioctl(fd, DIOCGMEDIASIZE, &size) == -1)
		err(1, "size");
	if ((copy = malloc(size)) == NULL || (buf = malloc(1 << 20)) == NULL)
		err(1, "malloc");
	for (off_t done = 0; done < size; done += 1 << 20)
		if (pread(fd, copy + done, 1 << 20, done) != 1 << 20)
			err(1, "first read");

	for (n = atol(argv[3]); n > 0; n--) {
		length = (next() % 4 ? next() % 32 + 1 : next() % LONGEST + 1)
		    * SECTOR;
		if (next() % 8 == 0)
			length = 65536 * (next() % 3 + 1);
		/* Half of the requests follow the previous one. */
		if (next() % 2)
			where = next() % (size / SECTOR) * SECTOR;
		if (next() % 8 == 0)
			where = where / 65536 * 65536;
		if (where + (off_t)length > size)
			where = size - length;
		if (next() % 3) {
			for (i = 0; i < length; i += 8) {
				uint64_t v = next();
				memcpy(buf + i, &v, 8);
			}
			if (pwrite(fd, buf, length, where) != (ssize_t)length)
				err(1, "write at %jd", (intmax_t)where);
			memcpy(copy + where, buf, length);
		} else {
			if (pread(fd, buf, length, where) != (ssize_t)length)
				err(1, "read at %jd", (intmax_t)where);
			if (memcmp(copy + where, buf, length) != 0)
				errx(1, "wrong data at %jd", (intmax_t)where);
		}
		if (next() % 500 == 0 && ioctl(fd, DIOCCACHESYNC, &force) == -1)
			err(1, "flush");
		where += length;
		if (where >= size)
			where = 0;
	}
	for (off_t done = 0; done < size; done += 1 << 20)
		if (pread(fd, buf, 1 << 20, done) != 1 << 20 ||
		    memcmp(copy + done, buf, 1 << 20) != 0)
			errx(1, "wrong data in the end, at %jd",
			    (intmax_t)done);
	return 0;
}
