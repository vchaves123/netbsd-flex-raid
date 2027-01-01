/* Ask a device to discard blocks.  Succeeds when it politely refuses. */
#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

int
main(int argc, char **argv)
{
	int fd;

	if (argc != 2 || (fd = open(argv[1], O_RDWR)) == -1)
		err(1, "open");
	if (fdiscard(fd, 0, 65536) == 0)
		errx(1, "discard worked");
	warn("expected");
	return 0;
}
