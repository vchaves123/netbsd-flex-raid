/*
 * Writes files and waits until each one is safe on the disk, or checks them
 * after a power loss.
 *
 *	durable write DIRECTORY NOTE	until killed
 *	durable check DIRECTORY NOTE
 *
 * NOTE gets the number of the last file that is safe. Old files are removed,
 * so that their blocks are used again.
 *
 * Environment: OLD=n, also keep n files written before all others; LAST=n,
 * stop after n files; PLAIN_FSYNC=1, use fsync(2) as most programs do. In
 * NetBSD 11.1 that does not save a new small file on an FFS with a log,
 * because ffs_full_fsync() skips the log.
 */
#include <sys/stat.h>

#include <err.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define KEEP		40
#define OLD_FILES	1000000	/* numbers above are for old files */

static uint8_t want[256 * 1024], got[256 * 1024 + 1];

static int
number(const char *name)
{
	const char *value = getenv(name);

	return value == NULL ? 0 : atoi(value);
}

static size_t
contents(unsigned n)
{
	uint32_t x = n * 2654435761u + 1;
	size_t i, size = n > OLD_FILES ? 100000 :
	    1 + (x >> 8) % (n % 4 == 0 ? 200000 : 12000);

	for (i = 0; i < size; i++) {
		x ^= x << 13; x ^= x >> 17; x ^= x << 5;
		want[i] = x;
	}
	return size;
}

static int
check(const char *dir, unsigned n)
{
	char path[1024];
	size_t size = contents(n);
	int fd, bad = 0;

	snprintf(path, sizeof(path), "%s/f%u", dir, n);
	if ((fd = open(path, O_RDONLY)) == -1) {
		warn("%s", path);
		return 1;
	}
	if (read(fd, got, sizeof(got)) != (ssize_t)size ||
	    memcmp(got, want, size) != 0) {
		warnx("%s: wrong contents", path);
		bad = 1;
	}
	close(fd);
	return bad;
}

static void
save(const char *dir, unsigned n)
{
	char path[1024];
	size_t size = contents(n);
	int fd;

	snprintf(path, sizeof(path), "%s/f%u", dir, n);
	if ((fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0644)) == -1
	    || write(fd, want, size) != (ssize_t)size
	    || (number("PLAIN_FSYNC") ? fsync(fd) :
	    fsync_range(fd, FFILESYNC | FDISKSYNC, 0, size)) == -1
	    || close(fd) == -1)
		err(1, "%s", path);
}

int
main(int argc, char **argv)
{
	char path[1024], text[16] = "";
	unsigned n, last;
	int note, bad = 0, old = number("OLD");

	if (argc != 4)
		errx(2, "usage");
	if (strcmp(argv[1], "check") == 0) {
		if ((note = open(argv[3], O_RDONLY)) == -1 ||
		    read(note, text, 10) != 10)
			err(2, "%s", argv[3]);
		last = atoi(text);
		/* File last - KEEP + 1 may have been being removed. */
		for (n = last > KEEP - 2 ? last - KEEP + 2 : 1; n <= last;
		    n++)
			bad += check(argv[2], n);
		for (n = 1; n <= (unsigned)old; n++)
			bad += check(argv[2], OLD_FILES + n);
		printf("%u files safe, %d bad\n", last + old, bad);
		return bad != 0;
	}
	for (n = 1; n <= (unsigned)old; n++)
		save(argv[2], OLD_FILES + n);
	sync();
	if ((note = open(argv[3], O_WRONLY | O_CREAT, 0644)) == -1 ||
	    pwrite(note, "0000000000", 10, 0) != 10)
		err(2, "%s", argv[3]);
	for (n = 1; number("LAST") == 0 || n <= (unsigned)number("LAST");
	    n++) {
		if (n > KEEP) {
			snprintf(path, sizeof(path), "%s/f%u", argv[2],
			    n - KEEP);
			if (unlink(path) == -1)
				err(1, "%s", path);
		}
		save(argv[2], n);
		snprintf(text, sizeof(text), "%010u", n);
		if (pwrite(note, text, 10, 0) != 10)
			err(1, "note");
	}
	return 0;
}
