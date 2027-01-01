/*
 * Test server for pud(4): a disk in memory.
 *
 *	memdisk major size-in-KiB [mode]
 *
 * Modes: normal; kqueue, wait for requests with kqueue; badreply, answer the
 * first read with a response that is too long; stall, never answer reads;
 * short, send a registration that is too short; twice, register twice.
 */
#include <sys/types.h>
#include <sys/event.h>
#include <sys/stat.h>

#include <dev/pud/pud_msgif.h>

#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static union {
	struct pud_req			req;
	struct pud_req_readwrite	rw;
	uint8_t				bytes[256 * 1024];
} u;

static void
reg(int fd, int major, size_t cut)
{
	struct pud_conf_reg r;

	memset(&r, 0, sizeof(r));
	r.pm_pdr.pdr_pth.pth_framelen = sizeof(r) - cut;
	r.pm_pdr.pdr_reqclass = PUD_REQ_CONF;
	r.pm_pdr.pdr_reqtype = PUD_CONF_REG;
	r.pm_version = PUD_DEVELVERSION | PUD_VERSION;
	r.pm_regdev = makedev(major, 0);
	r.pm_flags = PUD_CONFFLAG_BDEV;
	strlcpy(r.pm_devname, "pudtest", sizeof(r.pm_devname));
	if (write(fd, &r, sizeof(r) - cut) == -1)
		err(1, "register");
}

int
main(int argc, char **argv)
{
	const char *mode = argc > 3 ? argv[3] : "normal";
	size_t size, len;
	uint8_t *disk;
	int fd, kq = -1, bad = strcmp(mode, "badreply") == 0;
	struct kevent ev;

	if (argc < 3)
		errx(1, "usage: memdisk major size [mode]");
	size = (size_t)atoi(argv[2]) * 1024;
	if ((disk = calloc(1, size)) == NULL)
		err(1, "calloc");
	if ((fd = open("/dev/pud", O_RDWR)) == -1)
		err(1, "/dev/pud");
	reg(fd, atoi(argv[1]), strcmp(mode, "short") == 0 ? 16 : 0);
	if (strcmp(mode, "twice") == 0)
		reg(fd, atoi(argv[1]) + 1, 0);
	if (strcmp(mode, "kqueue") == 0) {
		if ((kq = kqueue()) == -1)
			err(1, "kqueue");
		EV_SET(&ev, fd, EVFILT_READ, EV_ADD, 0, 0, 0);
		if (kevent(kq, &ev, 1, NULL, 0, NULL) == -1)
			err(1, "kevent");
	}
	printf("ready\n");
	fflush(stdout);

	for (;;) {
		int isread, iswrite;

		if (kq != -1 && kevent(kq, NULL, 0, &ev, 1, NULL) == -1)
			err(1, "kevent wait");
		if (read(fd, &u, sizeof(u)) <= 0)
			err(1, "read");
		isread = (u.req.pdr_reqclass == PUD_REQ_CDEV &&
		    u.req.pdr_reqtype == PUD_CDEV_READ) ||
		    (u.req.pdr_reqclass == PUD_REQ_BDEV &&
		    u.req.pdr_reqtype == PUD_BDEV_STRATREAD);
		iswrite = (u.req.pdr_reqclass == PUD_REQ_CDEV &&
		    u.req.pdr_reqtype == PUD_CDEV_WRITE) ||
		    (u.req.pdr_reqclass == PUD_REQ_BDEV &&
		    u.req.pdr_reqtype == PUD_BDEV_STRATWRITE);
		u.req.pdr_rv = 0;
		if (isread || iswrite) {
			if (isread && strcmp(mode, "stall") == 0)
				continue;
			len = u.rw.pm_resid;
			if (u.rw.pm_offset >= (off_t)size)
				len = 0;
			else if (len > size - u.rw.pm_offset)
				len = size - u.rw.pm_offset;
			if (isread)
				memcpy(u.rw.pm_data, disk + u.rw.pm_offset,
				    len);
			else
				memcpy(disk + u.rw.pm_offset, u.rw.pm_data,
				    len);
			u.rw.pm_resid -= len;
			if (isread && bad) {
				bad = 0;
				u.req.pdr_pth.pth_framelen += 4096;
			}
		} else if ((u.req.pdr_reqclass == PUD_REQ_CDEV &&
		    u.req.pdr_reqtype == PUD_CDEV_IOCTL) ||
		    (u.req.pdr_reqclass == PUD_REQ_BDEV &&
		    u.req.pdr_reqtype == PUD_BDEV_IOCTL))
			u.req.pdr_rv = ENOTTY;
		if (write(fd, &u, u.req.pdr_pth.pth_framelen) == -1)
			err(1, "write");
	}
}
