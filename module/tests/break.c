/*
 * Make a disk of an attached array fail, without touching the disk:
 *	break NAME DISK-NUMBER [OFFSET]
 * With an offset only reads of that sector fail, until it is written.
 */
#include <sys/ioctl.h>

#include <err.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "../flexraid_io.h"

int
main(int argc, char **argv)
{
	struct flex_break fb;
	int fd;

	if (argc != 3 && argc != 4)
		errx(2, "usage: break NAME DISK-NUMBER [OFFSET]");
	memset(&fb, 0, sizeof(fb));
	strlcpy(fb.fb_name, argv[1], sizeof(fb.fb_name));
	fb.fb_disk = atoi(argv[2]);
	fb.fb_offset = argc == 4 ? strtoll(argv[3], NULL, 0) : -1;
	if ((fd = open("/dev/flexraid", O_RDWR)) == -1)
		err(1, "/dev/flexraid");
	if (ioctl(fd, FLEXIOC_BREAK, &fb) == -1)
		err(1, "%s", argv[1]);
	return 0;
}
