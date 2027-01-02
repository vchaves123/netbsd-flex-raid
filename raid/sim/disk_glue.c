/* Access to disks, which are ordinary files or whole disks of NetBSD. */
#include <sys/types.h>
#include <sys/disk.h>
#include <sys/dkio.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysctl.h>

#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <util.h>

int	disk_names(char *, int);
int	disk_open(const char *, int);
int	disk_lock(int, const char *);
void	disk_close(int);
int64_t	disk_size(int);
int	disk_flush(int);
int	disk_is_device(int);
int	disk_partitions(int);

/* Block device kept open while a disk is locked, by descriptor, plus one. */
static int holder[1024];

int
disk_is_device(int fd)
{
	struct stat st;

	return fstat(fd, &st) == 0 && S_ISCHR(st.st_mode);
}

/* Names of all disks, separated by spaces. */
int
disk_names(char *buf, int size)
{
	size_t len = size;

	if (sysctlbyname("hw.disknames", buf, &len, NULL, 0) == -1)
		return 0;
	return strnlen(buf, len);
}

/* Open a whole disk by name, such as sd1. */
int
disk_open(const char *name, int writing)
{
	char path[PATH_MAX];
	int fd;

	fd = opendisk(name, writing ? O_RDWR : O_RDONLY, path, sizeof(path),
	    0);
	if (fd != -1 && (fd >= 1024 || !disk_is_device(fd))) {
		close(fd);
		return -1;
	}
	return fd;
}

/*
 * NetBSD lets only one user open a block device. Holding it keeps out other
 * raid programs, mount and everything else, and fails when one of them, or a
 * partition in use, came first.
 */
int
disk_lock(int fd, const char *name)
{
	char path[PATH_MAX];
	int block;

	if (!disk_is_device(fd))
		return flock(fd, LOCK_EX | LOCK_NB);
	if ((block = opendisk(name, O_RDONLY, path, sizeof(path), 1)) == -1)
		return -1;
	holder[fd] = block + 1;
	return 0;
}

void
disk_close(int fd)
{

	if (fd >= 0 && fd < 1024 && holder[fd] != 0) {
		close(holder[fd] - 1);
		holder[fd] = 0;
	}
	close(fd);
}

int64_t
disk_size(int fd)
{
	off_t size;

	if (!disk_is_device(fd))
		return lseek(fd, 0, SEEK_END);
	return ioctl(fd, DIOCGMEDIASIZE, &size) == -1 ? 0 : size;
}

/* Wait until everything written is safe. */
int
disk_flush(int fd)
{
	int force = 1;

	return disk_is_device(fd) ? ioctl(fd, DIOCCACHESYNC, &force) :
	    fsync(fd);
}

int
disk_partitions(int fd)
{
	struct dkwedge_list list;

	memset(&list, 0, sizeof(list));
	return ioctl(fd, DIOCLWEDGES, &list) == -1 ? 0 : (int)list.dkwl_nwedges;
}
