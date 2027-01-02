/* Requests to the kernel module, and the device nodes it needs. */
#include <sys/types.h>
#include <sys/ioctl.h>
#include <sys/stat.h>

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <util.h>

#include "../../module/flexraid_io.h"

int	module_attach(const char *, int, char *, int);
int	module_detach(const char *, char *, int);
int	module_status(const char *, struct flex_status *);
int	module_fail(const char *, int);
int	module_replace(const char *, int, const char *, uint64_t);
int	module_rate(const char *, uint64_t, uint64_t);
int	module_change(const char *, struct flex_change *);
int	module_join(struct flex_change *, const char *, uint64_t);

/* Keep a node left by an earlier run. Never touch anything else. */
static bool
make_node(const char *path, mode_t type, dev_t dev)
{
	struct stat st;

	if (lstat(path, &st) == 0) {
		if ((st.st_mode & S_IFMT) == type && st.st_rdev == dev)
			return true;
		errno = EEXIST;
		return false;
	}
	return mknod(path, type | 0600, dev) == 0;
}

static int
open_control(char *message, int size)
{
	int fd = -1;

	if (!make_node("/dev/flexraid", S_IFCHR,
	    makedev(FLEX_MAJOR, FLEX_CONTROL)) ||
	    (fd = open("/dev/flexraid", O_RDWR)) == -1)
		snprintf(message, size, "cannot reach the kernel module: %s%s",
		    strerror(errno), errno == ENXIO ? " (is it loaded?)" : "");
	return fd;
}

/* One request about an attached array. Returns an errno value. */
static int
request(unsigned long cmd, void *data)
{
	int fd, error;

	if ((fd = open("/dev/flexraid", O_RDWR)) == -1)
		return errno;
	error = ioctl(fd, cmd, data) == -1 ? errno : 0;
	close(fd);
	return error;
}

/* Returns 0 when the module has an array with this name. */
int
module_status(const char *name, struct flex_status *fs)
{
	int error = request(FLEXIOC_STATUS, fs);

	if (error == 0 && strcmp(fs->fs_name, name) != 0)
		error = ESRCH;
	return error;
}

int
module_fail(const char *name, int disk)
{
	struct flex_fail ff;

	memset(&ff, 0, sizeof(ff));
	strlcpy(ff.ff_name, name, sizeof(ff.ff_name));
	ff.ff_disk = disk;
	return request(FLEXIOC_FAIL, &ff);
}

/* The block device of a whole disk such as /dev/sd1. */
static int
block_path(const char *path, char *block, size_t size)
{
	char raw[PATH_MAX];
	int fd;

	if ((fd = opendisk(path, O_RDONLY, raw, sizeof(raw), 0)) == -1)
		return errno;
	close(fd);
	if (strncmp(raw, "/dev/r", 6) != 0 || strlen(raw) > size)
		return EINVAL;
	strlcpy(block, "/dev/", size);
	strlcat(block, raw + 6, size);
	return 0;
}

int
module_join(struct flex_change *fc, const char *path, uint64_t uid)
{
	int error;

	error = block_path(path, fc->fc_disk[fc->fc_joining],
	    sizeof(fc->fc_disk[0]));
	if (error == 0)
		fc->fc_uid[fc->fc_joining++] = uid;
	return error;
}

int
module_change(const char *name, struct flex_change *fc)
{

	strlcpy(fc->fc_name, name, sizeof(fc->fc_name));
	return request(FLEXIOC_CHANGE, fc);
}

int
module_replace(const char *name, int old, const char *path, uint64_t uid)
{
	struct flex_replace fr;
	int error;

	memset(&fr, 0, sizeof(fr));
	strlcpy(fr.fr_name, name, sizeof(fr.fr_name));
	error = block_path(path, fr.fr_disk, sizeof(fr.fr_disk));
	if (error != 0)
		return error;
	fr.fr_old = old;
	fr.fr_uid = uid;
	return request(FLEXIOC_REPLACE, &fr);
}

int
module_rate(const char *name, uint64_t least, uint64_t most)
{
	struct flex_rate ft;

	memset(&ft, 0, sizeof(ft));
	strlcpy(ft.ft_name, name, sizeof(ft.ft_name));
	ft.ft_least = least;
	ft.ft_most = most;
	return request(FLEXIOC_RATE, &ft);
}

/*
 * The nodes of a disk: a name that programs such as gpt and dkctl know, for
 * each partition, and one that says which array it is.
 */
static bool
make_nodes(const char *block, const char *raw)
{
	char path[32];
	int i, whole = getrawpartition();

	for (i = 0; i < getmaxpartitions(); i++) {
		snprintf(path, sizeof(path), "/dev/%s%c", FLEX_UNIT, 'a' + i);
		if (!make_node(path, S_IFBLK, makedev(FLEX_MAJOR, i)))
			return false;
		snprintf(path, sizeof(path), "/dev/r%s%c", FLEX_UNIT, 'a' + i);
		if (!make_node(path, S_IFCHR, makedev(FLEX_MAJOR, i)))
			return false;
	}
	return make_node(block, S_IFBLK, makedev(FLEX_MAJOR, whole)) &&
	    make_node(raw, S_IFCHR, makedev(FLEX_MAJOR, whole));
}

static void
volume_paths(const char *name, char *block, char *raw, size_t size)
{

	snprintf(block, size, "/dev/flex-%s", name);
	snprintf(raw, size, "/dev/rflex-%s", name);
}

/* Disks: names such as sd1, each ended by a NUL. Returns 0 when it worked. */
int
module_attach(const char *disks, int length, char *message, int size)
{
	static const char *const why[] = {
		[FLEX_NOT_FOUND] = "the disks hold no array",
		[FLEX_TWO_ARRAYS] = "the disks belong to different arrays",
		[FLEX_SPLIT] = "some disks were used without the others, and "
		    "the others without them; wipe the side to give up",
		[FLEX_COPY] = "a disk is a copy of another one",
		[FLEX_LOST_DATA] = "too many disks are missing",
		[FLEX_UNSAFE] = "a disk is missing and there are unfinished "
		    "writes; start with all the disks",
	};
	struct flex_attach fa;
	char block[128], raw[128];
	const char *p;
	int fd, error;

	memset(&fa, 0, sizeof(fa));
	for (p = disks; p < disks + length; p += strlen(p) + 1) {
		char path[PATH_MAX];

		if (fa.fa_count == FLEX_DISKS) {
			snprintf(message, size, "too many disks");
			return 1;
		}
		/*
		 * Only to learn the path, as /dev/rsd1d. The module needs the
		 * block device, /dev/sd1d, which cannot be opened twice.
		 */
		if ((fd = opendisk(p, O_RDONLY, path, sizeof(path), 0)) == -1) {
			snprintf(message, size, "%s: %s", p, strerror(errno));
			return 1;
		}
		close(fd);
		if (strncmp(path, "/dev/r", 6) != 0 ||
		    strlen(path) > sizeof(fa.fa_disk[0])) {
			snprintf(message, size, "%s: not a whole disk", p);
			return 1;
		}
		strlcpy(fa.fa_disk[fa.fa_count], "/dev/",
		    sizeof(fa.fa_disk[0]));
		strlcat(fa.fa_disk[fa.fa_count++], path + 6,
		    sizeof(fa.fa_disk[0]));
	}
	if ((fd = open_control(message, size)) == -1)
		return 1;
	error = ioctl(fd, FLEXIOC_ATTACH, &fa) == -1 ? errno : 0;
	close(fd);
	if (error != 0) {
		snprintf(message, size, "%s", error == EBUSY ?
		    "the module already has an array" : strerror(error));
		return 1;
	}
	if (fa.fa_result == FLEX_CANNOT_OPEN) {
		snprintf(message, size, "the module cannot open %s",
		    fa.fa_disk[fa.fa_which]);
		return 1;
	}
	if (fa.fa_result != FLEX_OK) {
		snprintf(message, size, "%s", why[fa.fa_result]);
		return 1;
	}
	volume_paths(fa.fa_name, block, raw, sizeof(block));
	if (!make_nodes(block, raw)) {
		snprintf(message, size, "attached, but cannot create %s: %s",
		    block, strerror(errno));
		return 1;
	}
	if (fa.fa_missing > 0)
		snprintf(message, size, "%s is ready, without %u "
		    "of its disks.", block, fa.fa_missing);
	else
		snprintf(message, size, "%s is ready.", block);
	return 0;
}

int
module_detach(const char *name, char *message, int size)
{
	struct flex_detach fd_;
	char block[128], raw[128];
	int fd, error;

	if ((fd = open_control(message, size)) == -1)
		return 1;
	memset(&fd_, 0, sizeof(fd_));
	strlcpy(fd_.fd_name, name, sizeof(fd_.fd_name));
	error = ioctl(fd, FLEXIOC_DETACH, &fd_) == -1 ? errno : 0;
	close(fd);
	if (error != 0) {
		snprintf(message, size, "%s",
		    error == EBUSY ? "the device is in use; unmount it first" :
		    error == ENXIO || error == ESRCH ?
		    "the array is not attached" : strerror(error));
		return 1;
	}
	volume_paths(name, block, raw, sizeof(block));
	(void)unlink(block);
	(void)unlink(raw);
	snprintf(message, size, "%s detached.", name);
	return 0;
}
