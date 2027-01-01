/*
 * Writes files and waits until each one is safe on the disk, or checks them
 * after a power loss.
 *
 *	durable write DIRECTORY NOTE	until killed
 *	durable check DIRECTORY NOTE
 *
 * NOTE gets the number of the last file that is safe. Old files are removed,
 * so that their blocks are used again.
 */
#include <sys/stat.h>

#include <err.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define KEEP	40

static uint8_t want[256 * 1024], got[256 * 1024 + 1];

static size_t
contents(unsigned n)
{
	uint32_t x = n * 2654435761u + 1;
	size_t i, size = 1 + (x >> 8) % (n % 4 == 0 ? 200000 : 12000);

	for (i = 0; i < size; i++) {
		x ^= x << 13; x ^= x >> 17; x ^= x << 5;
		want[i] = x;
	}
	return size;
}

int
main(int argc, char **argv)
{
	char path[1024], text[16] = "";
	unsigned n, last;
	int fd, note, bad = 0;
	size_t size;
	off_t length;

	if (argc != 4)
		errx(2, "usage");
	if (strcmp(argv[1], "check") == 0) {
		if ((note = open(argv[3], O_RDONLY)) == -1 ||
		    read(note, text, 10) != 10)
			err(2, "%s", argv[3]);
		last = atoi(text);
		/* File last - KEEP + 1 may have been being removed. */
		for (n = last > KEEP - 2 ? last - KEEP + 2 : 1; n <= last;
		    n++) {
			snprintf(path, sizeof(path), "%s/f%u", argv[2], n);
			size = contents(n);
			if ((fd = open(path, O_RDONLY)) == -1) {
				warn("%s", path);
				bad++;
				continue;
			}
			if (read(fd, got, sizeof(got)) != (ssize_t)size ||
			    memcmp(got, want, size) != 0) {
				warnx("%s: wrong contents", path);
				bad++;
			}
			close(fd);
		}
		printf("%u files safe, %d bad\n", last, bad);
		return bad != 0;
	}
	if ((note = open(argv[3], O_WRONLY | O_CREAT, 0644)) == -1)
		err(2, "%s", argv[3]);
	pwrite(note, "0000000000", 10, 0);
	for (n = 1;; n++) {
		if (n > KEEP) {
			snprintf(path, sizeof(path), "%s/f%u", argv[2],
			    n - KEEP);
			if (unlink(path) == -1)
				err(1, "%s", path);
		}
		snprintf(path, sizeof(path), "%s/f%u", argv[2], n);
		size = contents(n);
		/*
		 * With a log, NetBSD 11.1 does not save a new small file on
		 * a plain fsync, or with length 0: ffs_full_fsync() skips the
		 * log. FULL_FSYNC=1 shows it.
		 */
		length = getenv("FULL_FSYNC") != NULL ? 0 : size;
		if ((fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0644)) == -1
		    || write(fd, want, size) != (ssize_t)size
		    || fsync_range(fd, FFILESYNC | FDISKSYNC, 0, length) == -1
		    || close(fd) == -1)
			err(1, "%s", path);
		snprintf(text, sizeof(text), "%010u", n);
		if (pwrite(note, text, 10, 0) != 10)
			err(1, "note");
	}
}
