/*
 * Thin C layer between the simulator and pud(4): it turns kernel requests
 * into reads, writes and flushes, and answers everything else by itself.
 * It also carries commands from other processes to the server.
 */
#include <sys/types.h>
#include <sys/disklabel.h>
#include <sys/dkio.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>

#include <dev/pud/pud_msgif.h>

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

/* Kinds of event. Must match Event in server.adb. */
enum {
	EV_NONE, EV_READ, EV_WRITE, EV_FLUSH, EV_COMMAND, EV_STOP, EV_FAILED
};

#define SECTOR	512

/*
 * The kernel asks for the size of a disk with a request of its own, which
 * the system headers hide from programs. Copied from <sys/disklabel.h> and
 * <sys/dkio.h>.
 */
struct partinfo {
	uint64_t pi_offset;
	uint64_t pi_size;
	uint32_t pi_secsize;
	uint32_t pi_bsize;
	uint8_t	 pi_fstype;
	uint8_t  pi_frag;
	uint16_t pi_cpg;
	uint32_t pi_fsize;
};
#define DIOCGPARTINFO	_IOW('d', 104, struct partinfo)

static union {
	struct pud_req			req;
	struct pud_req_readwrite	rw;
	struct pud_req_ioctl		ioctl;
	uint8_t				bytes[256 * 1024];
} u;

static int pud_fd = -1, listen_fd = -1, conn_fd = -1;
static int output_fd = -1, saved_out = -1, saved_err = -1;
static uint64_t volume_size;
static bool block_open, raw_open, made_block, made_raw;
static pid_t prober;
static char block_path[256], raw_path[256], socket_path[104];
static volatile sig_atomic_t stop_requested;

int	glue_start(const char *, const char *, int);
void	glue_set_size(uint64_t);
int	glue_wait(int, int64_t *, uint32_t *, void **);
void	glue_reply(int);
int	glue_is_open(void);
int	glue_read_command(char *, int);
void	glue_begin_output(void);
void	glue_end_output(int);
void	glue_finish(void);
int	glue_connect(const char *);
int	glue_forward(int, const char *, int);

static void
on_signal(int sig)
{

	stop_requested = 1;
}

/* Keep a node left by an earlier run. Never touch anything else. */
static bool
make_node(const char *path, mode_t type, dev_t dev)
{
	struct stat st;

	if (lstat(path, &st) == 0) {
		if ((st.st_mode & S_IFMT) != type || st.st_rdev != dev) {
			errno = EEXIST;
			return false;
		}
		return true;
	}
	return mknod(path, type | 0600, dev) == 0;
}

static int
fill_address(struct sockaddr_un *sun, const char *path)
{

	memset(sun, 0, sizeof(*sun));
	sun->sun_family = AF_LOCAL;
	if (strlcpy(sun->sun_path, path, sizeof(sun->sun_path)) >=
	    sizeof(sun->sun_path)) {
		errno = ENAMETOOLONG;
		return -1;
	}
	return 0;
}

/*
 * Register the device and start listening. The caller checked that nobody
 * answers on an old socket. Returns 0 or an errno value.
 */
int
glue_start(const char *name, const char *sock, int major)
{
	struct pud_conf_reg r;
	struct sockaddr_un sun;
	struct sigaction sa;
	mode_t mask;
	int error;

	snprintf(block_path, sizeof(block_path), "/dev/flex-%s", name);
	snprintf(raw_path, sizeof(raw_path), "/dev/rflex-%s", name);
	if (fill_address(&sun, sock) == -1)
		return errno;

	/*
	 * Not blocking: poll also reports requests that were answered but
	 * whose callers did not run yet, and then there is nothing to read.
	 */
	if ((pud_fd = open("/dev/pud", O_RDWR)) == -1 ||
	    fcntl(pud_fd, F_SETFL, O_RDWR | O_NONBLOCK) == -1)
		return errno;
	memset(&r, 0, sizeof(r));
	r.pm_pdr.pdr_pth.pth_framelen = sizeof(r);
	r.pm_pdr.pdr_reqclass = PUD_REQ_CONF;
	r.pm_pdr.pdr_reqtype = PUD_CONF_REG;
	r.pm_version = PUD_DEVELVERSION | PUD_VERSION;
	r.pm_regdev = makedev(major, 0);
	r.pm_flags = PUD_CONFFLAG_BDEV;
	strlcpy(r.pm_devname, "flexraid", sizeof(r.pm_devname));
	if (write(pud_fd, &r, sizeof(r)) == -1)
		return errno;
	if (!(made_block = make_node(block_path, S_IFBLK, makedev(major, 0)))
	    || !(made_raw = make_node(raw_path, S_IFCHR, makedev(major, 0))))
		return errno;

	(void)unlink(sock);
	if ((listen_fd = socket(AF_LOCAL, SOCK_STREAM, 0)) == -1)
		return errno;
	mask = umask(077);
	error = bind(listen_fd, (struct sockaddr *)&sun, sizeof(sun)) == -1 ||
	    listen(listen_fd, 5) == -1 ? errno : 0;
	umask(mask);
	if (error != 0)
		return error;
	strlcpy(socket_path, sock, sizeof(socket_path));

	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = on_signal;
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGHUP, &sa, NULL);
	signal(SIGPIPE, SIG_IGN);

	/*
	 * putter(4) hides registration errors. Open the device from another
	 * process, while this one answers, to see whether it is there.
	 */
	if ((prober = fork()) == -1)
		return errno;
	if (prober == 0) {
		close(pud_fd);
		close(listen_fd);
		_exit(open(raw_path, O_RDONLY) == -1 ? 1 : 0);
	}
	return 0;
}

void
glue_set_size(uint64_t bytes)
{

	volume_size = bytes;
}

static void
send_reply(int error)
{

	u.req.pdr_rv = error;
	(void)write(pud_fd, &u, u.req.pdr_pth.pth_framelen);
}

static void
fill_label(struct disklabel *lp)
{
	uint16_t sum = 0, *word;

	memset(lp, 0, sizeof(*lp));
	lp->d_magic = lp->d_magic2 = DISKMAGIC;
	strlcpy(lp->d_typename, "flexraid", sizeof(lp->d_typename));
	strlcpy(lp->d_packname, "fictitious", sizeof(lp->d_packname));
	lp->d_secsize = SECTOR;
	lp->d_nsectors = 128;
	lp->d_ntracks = 1;
	lp->d_secpercyl = 128;
	lp->d_secperunit = volume_size / SECTOR;
	lp->d_ncylinders = lp->d_secperunit / lp->d_secpercyl;
	lp->d_rpm = 7200;
	lp->d_interleave = 1;
	lp->d_npartitions = 1;
	lp->d_partitions[0].p_size = lp->d_secperunit;
	lp->d_partitions[0].p_fstype = FS_BSDFFS;
	lp->d_partitions[0].p_fsize = 2048;
	lp->d_partitions[0].p_frag = 8;
	for (word = (uint16_t *)lp;
	    word < (uint16_t *)&lp->d_partitions[lp->d_npartitions]; word++)
		sum ^= *word;
	lp->d_checksum = sum;
}

/* Returns an errno value, or -1 when the caller must flush first. */
static int
do_ioctl(void)
{
	void *data = u.ioctl.pm_data;

	switch (u.ioctl.pm_iocmd) {
	case DIOCGDINFO:
		fill_label(data);
		return 0;
	case DIOCGPARTINFO: {
		/* Only the corrected pud(4) returns this to the kernel. */
		struct partinfo *pi = data;

		memset(pi, 0, sizeof(*pi));
		pi->pi_size = volume_size / SECTOR;
		pi->pi_secsize = SECTOR;
		pi->pi_bsize = 65536;
		pi->pi_fstype = FS_BSDFFS;
		pi->pi_fsize = 2048;
		pi->pi_frag = 8;
		return 0;
	}
	case DIOCGSECTORSIZE:
		*(u_int *)data = SECTOR;
		return 0;
	case DIOCGMEDIASIZE:
		*(off_t *)data = volume_size;
		return 0;
	case DIOCGCACHE:
		*(int *)data = DKCACHE_WRITE;
		return 0;
	case DIOCCACHESYNC:
		return -1;
	default:
		return ENOTTY;
	}
}

static int
handle_request(int64_t *offset, uint32_t *length, void **data)
{
	bool block, isread = false, iswrite = false;
	int error;

	if (read(pud_fd, &u, sizeof(u)) <= 0)
		return errno == EINTR || errno == EAGAIN ? EV_NONE : EV_FAILED;
	block = u.req.pdr_reqclass == PUD_REQ_BDEV;
	if (block) {
		switch (u.req.pdr_reqtype) {
		case PUD_BDEV_OPEN:
		case PUD_BDEV_CLOSE:
			block_open = u.req.pdr_reqtype == PUD_BDEV_OPEN;
			send_reply(0);
			return EV_NONE;
		case PUD_BDEV_STRATREAD:
			isread = true;
			break;
		case PUD_BDEV_STRATWRITE:
			iswrite = true;
			break;
		}
	} else {
		switch (u.req.pdr_reqtype) {
		case PUD_CDEV_OPEN:
		case PUD_CDEV_CLOSE:
			raw_open = u.req.pdr_reqtype == PUD_CDEV_OPEN;
			send_reply(0);
			return EV_NONE;
		case PUD_CDEV_READ:
			isread = true;
			break;
		case PUD_CDEV_WRITE:
			iswrite = true;
			break;
		}
	}
	if (isread || iswrite) {
		size_t len = u.rw.pm_resid;

		if (u.rw.pm_offset < 0 || u.rw.pm_offset % SECTOR != 0 ||
		    len % SECTOR != 0) {
			send_reply(EINVAL);
			return EV_NONE;
		}
		if ((uint64_t)u.rw.pm_offset >= volume_size)
			len = 0;
		else if (len > volume_size - u.rw.pm_offset)
			len = volume_size - u.rw.pm_offset;
		if (len == 0) {
			send_reply(iswrite ? ENOSPC : 0);
			return EV_NONE;
		}
		u.rw.pm_resid -= len;
		*offset = u.rw.pm_offset;
		*length = len;
		*data = u.rw.pm_data;
		return isread ? EV_READ : EV_WRITE;
	}
	if (u.req.pdr_reqtype == (block ? (int)PUD_BDEV_IOCTL :
	    (int)PUD_CDEV_IOCTL)) {
		if ((error = do_ioctl()) == -1)
			return EV_FLUSH;
		send_reply(error);
		return EV_NONE;
	}
	send_reply(EOPNOTSUPP);
	return EV_NONE;
}

/*
 * Wait for something to do. EV_NONE: nothing within the time limit, or a
 * request that was answered here.
 */
int
glue_wait(int timeout, int64_t *offset, uint32_t *length, void **data)
{
	struct pollfd pfd[2];
	int status;

	if (prober > 0 && waitpid(prober, &status, WNOHANG) == prober) {
		prober = 0;
		if (!WIFEXITED(status) || WEXITSTATUS(status) != 0)
			return EV_FAILED;
		printf("Serving on %s and %s.\n", block_path, raw_path);
		fflush(stdout);
	}
	if (stop_requested) {
		stop_requested = 0;
		return EV_STOP;
	}
	pfd[0].fd = pud_fd;
	pfd[1].fd = listen_fd;
	pfd[0].events = pfd[1].events = POLLIN;
	if (prober > 0 && timeout > 100)
		timeout = 100;
	if (poll(pfd, 2, timeout) <= 0)
		return EV_NONE;
	if (pfd[0].revents & POLLIN)
		return handle_request(offset, length, data);
	if (pfd[1].revents & POLLIN) {
		conn_fd = accept(listen_fd, NULL, NULL);
		return conn_fd == -1 ? EV_NONE : EV_COMMAND;
	}
	return EV_NONE;
}

void
glue_reply(int failed)
{

	send_reply(failed ? EIO : 0);
}

int
glue_is_open(void)
{

	return block_open || raw_open;
}

/* Arguments of the command, each ended by a NUL. Returns their length. */
int
glue_read_command(char *buf, int size)
{
	struct timeval limit = { .tv_sec = 5 };
	int total = 0;
	ssize_t n;

	setsockopt(conn_fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
	setsockopt(conn_fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit));
	while (total < size &&
	    (n = read(conn_fd, buf + total, size - total)) > 0)
		total += n;
	return total;
}

/*
 * Collect what the command prints in a file. It is sent at the end, so that
 * a client that goes away cannot disturb the command.
 */
void
glue_begin_output(void)
{
	FILE *f = tmpfile();
	int fd;

	fflush(stdout);
	saved_out = dup(STDOUT_FILENO);
	saved_err = dup(STDERR_FILENO);
	output_fd = f != NULL ? dup(fileno(f)) : -1;
	if (f != NULL)
		fclose(f);
	fd = output_fd != -1 ? output_fd : open("/dev/null", O_WRONLY);
	dup2(fd, STDOUT_FILENO);
	dup2(fd, STDERR_FILENO);
	if (fd != output_fd)
		close(fd);
}

/* The last byte sent is the exit status. */
void
glue_end_output(int status)
{
	char last = (char)status, buf[4096];
	ssize_t n;

	dup2(saved_out, STDOUT_FILENO);
	dup2(saved_err, STDERR_FILENO);
	close(saved_out);
	close(saved_err);
	if (output_fd != -1) {
		(void)lseek(output_fd, 0, SEEK_SET);
		while ((n = read(output_fd, buf, sizeof(buf))) > 0 &&
		    write(conn_fd, buf, n) == n)
			continue;
		close(output_fd);
		output_fd = -1;
	}
	(void)write(conn_fd, &last, 1);
	close(conn_fd);
	conn_fd = -1;
}

void
glue_finish(void)
{

	if (socket_path[0] != '\0')
		(void)unlink(socket_path);
	if (made_block)
		(void)unlink(block_path);
	if (made_raw)
		(void)unlink(raw_path);
	if (pud_fd != -1)
		close(pud_fd);
}

/* Client side: -1 when nobody serves the array. */
int
glue_connect(const char *sock)
{
	struct sockaddr_un sun;
	int fd;

	if (fill_address(&sun, sock) == -1 ||
	    (fd = socket(AF_LOCAL, SOCK_STREAM, 0)) == -1)
		return -1;
	if (connect(fd, (struct sockaddr *)&sun, sizeof(sun)) == -1) {
		close(fd);
		return -1;
	}
	return fd;
}

/* Run a command in the server. Returns its exit status. */
int
glue_forward(int fd, const char *args, int length)
{
	char buf[4096];
	int held = -1;		/* last byte received, maybe the status */
	ssize_t n;

	if (write(fd, args, length) != length || shutdown(fd, SHUT_WR) == -1)
		return 1;
	while ((n = read(fd, buf, sizeof(buf))) > 0) {
		if (held != -1)
			putchar(held);
		fwrite(buf, 1, n - 1, stdout);
		held = (unsigned char)buf[n - 1];
	}
	fflush(stdout);
	close(fd);
	return held == -1 ? 1 : held;
}
