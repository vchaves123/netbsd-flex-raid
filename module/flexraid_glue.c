/*
 * Thin C layer between the NetBSD kernel and the RAID core in Ada. It owns
 * the device, the disks and the thread that runs the core. Only one array,
 * and only reading.
 *
 * The core is not reentrant. It is called while an array is being attached,
 * and after that only by the thread.
 */
#include <sys/param.h>
#include <sys/systm.h>
#include <sys/buf.h>
#include <sys/bufq.h>
#include <sys/conf.h>
#include <sys/device.h>
#include <sys/disk.h>
#include <sys/disklabel.h>
#include <sys/dkio.h>
#include <sys/fcntl.h>
#include <sys/kmem.h>
#include <sys/kthread.h>
#include <sys/module.h>
#include <sys/mutex.h>
#include <sys/condvar.h>
#include <sys/namei.h>
#include <sys/proc.h>
#include <sys/stat.h>
#include <sys/vnode.h>

#include <miscfs/specfs/specdev.h>

#include "flexraid_io.h"

MODULE(MODULE_CLASS_DRIVER, flexraid, NULL);

#define BLOCK	65536		/* Block_Bytes in raid.ads */
#define META	524288		/* Meta_Bytes in raid.ads */
CTASSERT(BLOCK <= MAXPHYS);

/* Implemented in flexraid_core.adb. */
void	flex_core_start(void);
void	flex_core_finish(void);
int	flex_core_assemble(int);
int	flex_core_missing(void);
int64_t	flex_core_size(void);
void	flex_core_name(char *, int);
int	flex_core_read(int64_t, void *);

/* Called from Ada. */
void	*flex_allocate(int64_t);
void	flex_free(void *, int64_t);
int	flex_read_meta(int, int, void *);
void	flex_bind(int, int);
int	flex_read_block(int, int64_t, void *);
void	__gnat_last_chance_handler(const char *, int) __dead;

struct flex_disk {
	struct vnode	*vp;
	int64_t		size;
};

static struct {
	kmutex_t	lock;		/* protects everything below */
	kcondvar_t	cv;
	bool		changing;	/* being attached or detached */
	bool		attached;
	bool		stop;
	bool		block_open;
	bool		raw_open;
	struct bufq_state *queue;

	/* Constant while attached. */
	struct lwp	*thread;
	int64_t		size;
	char		name[40];
	struct flex_disk disk[FLEX_DISKS];	/* by disk number */
	uint8_t		*bounce;		/* one block, for the thread */
} sc;

/* Disks offered while attaching, before their numbers are known. */
static struct flex_disk offered[FLEX_DISKS];

/* A failed Ada run-time check ends up here. */
void
__gnat_last_chance_handler(const char *file, int line)
{

	panic("flexraid: Ada check failed at %s:%d", file, line);
}

void *
flex_allocate(int64_t size)
{

	return kmem_zalloc(size, KM_SLEEP);
}

void
flex_free(void *memory, int64_t size)
{

	kmem_free(memory, size);
}

/*
 * Disks
 */

static int
disk_io(struct flex_disk *d, int64_t offset, void *data, int flags)
{
	struct buf *bp;
	int error;

	if (d->vp == NULL)
		return ENXIO;
	if (offset < 0 || offset % DEV_BSIZE != 0 || offset > d->size - BLOCK)
		return EINVAL;
	bp = getiobuf(d->vp, true);
	bp->b_cflags |= BC_BUSY;
	bp->b_flags = flags;
	bp->b_data = data;
	bp->b_bcount = bp->b_bufsize = bp->b_resid = BLOCK;
	bp->b_dev = d->vp->v_rdev;
	bp->b_blkno = bp->b_rawblkno = offset / DEV_BSIZE;
	BIO_SETPRIO(bp, BPRIO_TIMELIMITED);
	VOP_STRATEGY(d->vp, bp);
	error = biowait(bp);
	if (error == 0 && bp->b_resid != 0)
		error = EIO;
	putiobuf(bp);
	return error;
}

int
flex_read_block(int number, int64_t offset, void *data)
{

	KASSERT(number >= 0 && number < FLEX_DISKS);
	return disk_io(&sc.disk[number], offset, data, B_READ);
}

int
flex_read_meta(int candidate, int copy, void *data)
{
	struct flex_disk *d = &offered[candidate];
	int64_t offset;
	int i, error = 0;

	if (d->size < 2 * META)
		return EINVAL;
	offset = copy == 0 ? 0 : d->size / BLOCK * BLOCK - META;
	for (i = 0; i < META / BLOCK && error == 0; i++)
		error = disk_io(d, offset + i * BLOCK,
		    (char *)data + i * BLOCK, B_READ);
	return error;
}

/* The core found which disk of the array this is. */
void
flex_bind(int candidate, int number)
{

	KASSERT(sc.disk[number].vp == NULL);
	sc.disk[number] = offered[candidate];
	offered[candidate].vp = NULL;
}

static int
disk_open(struct flex_disk *d, const char *path)
{
	struct pathbuf *pb;
	uint64_t sectors;
	unsigned int size;
	int error;

	pb = pathbuf_create(path);
	error = vn_bdev_openpath(pb, &d->vp, curlwp);
	pathbuf_destroy(pb);
	if (error != 0) {
		d->vp = NULL;
		return error;
	}
	error = getdisksize(d->vp, &sectors, &size);
	if (error == 0 && size != DEV_BSIZE)
		error = ENOTSUP;
	d->size = error == 0 ? (int64_t)sectors * DEV_BSIZE : 0;
	return error;
}

static void
disks_close(struct flex_disk *d)
{
	int i;

	for (i = 0; i < FLEX_DISKS; i++) {
		if (d[i].vp != NULL)
			(void)vn_close(d[i].vp, FREAD | FWRITE,
			    curlwp->l_cred);
		d[i].vp = NULL;
	}
}

/*
 * The thread that serves requests
 */

static void
serve(struct buf *bp)
{
	int64_t offset = (int64_t)bp->b_blkno * DEV_BSIZE;
	size_t done = 0, count, inside;
	int error = 0;

	while (done < bp->b_bcount && error == 0) {
		inside = offset % BLOCK;
		count = MIN(bp->b_bcount - done, BLOCK - inside);
		error = flex_core_read(offset / BLOCK, sc.bounce);
		if (error == 0)
			memcpy((char *)bp->b_data + done, sc.bounce + inside,
			    count);
		done += count;
		offset += count;
	}
	bp->b_error = error;
	bp->b_resid = error == 0 ? 0 : bp->b_bcount;
	biodone(bp);
}

static void
flex_thread(void *arg)
{
	struct buf *bp;

	mutex_enter(&sc.lock);
	for (;;) {
		bp = bufq_get(sc.queue);
		if (bp != NULL) {
			mutex_exit(&sc.lock);
			serve(bp);
			mutex_enter(&sc.lock);
		} else if (sc.stop)
			break;
		else
			cv_wait(&sc.cv, &sc.lock);
	}
	mutex_exit(&sc.lock);
	kthread_exit(0);
}

/*
 * Attach and detach
 */

/* One change at a time, and none while the device is open. */
static int
begin_change(bool attached)
{
	int error = 0;

	mutex_enter(&sc.lock);
	if (sc.changing || sc.block_open || sc.raw_open)
		error = EBUSY;
	else if (sc.attached != attached)
		error = attached ? ENXIO : EBUSY;
	else {
		sc.changing = true;
		sc.attached = false;
	}
	mutex_exit(&sc.lock);
	return error;
}

static void
end_change(bool attached)
{

	mutex_enter(&sc.lock);
	sc.changing = false;
	sc.attached = attached;
	mutex_exit(&sc.lock);
}

static int
flex_attach(struct flex_attach *fa)
{
	unsigned i;
	int error;

	if (fa->fa_count == 0 || fa->fa_count > FLEX_DISKS)
		return EINVAL;
	if ((error = begin_change(false)) != 0)
		return error;
	flex_core_start();

	for (i = 0; i < fa->fa_count; i++) {
		fa->fa_disk[i][sizeof(fa->fa_disk[i]) - 1] = '\0';
		if (disk_open(&offered[i], fa->fa_disk[i]) != 0) {
			fa->fa_result = FLEX_CANNOT_OPEN;
			fa->fa_which = i;
			goto fail;
		}
	}
	fa->fa_result = flex_core_assemble(fa->fa_count);
	disks_close(offered);		/* those that were not used */
	if (fa->fa_result != FLEX_OK)
		goto fail;
	fa->fa_missing = flex_core_missing();
	fa->fa_bytes = sc.size = flex_core_size();
	memset(sc.name, 0, sizeof(sc.name));
	flex_core_name(sc.name, sizeof(sc.name) - 1);
	memcpy(fa->fa_name, sc.name, sizeof(fa->fa_name));

	sc.stop = false;
	error = kthread_create(PRI_NONE, KTHREAD_MUSTJOIN, NULL, flex_thread,
	    NULL, &sc.thread, "flexraid");
	if (error != 0) {
		disks_close(sc.disk);
		flex_core_finish();
		end_change(false);
		return error;
	}
	end_change(true);
	printf("flexraid: array %s attached, read only, %" PRId64 " MiB\n",
	    sc.name, sc.size >> 20);
	return 0;

fail:
	/* Refused. The caller finds out why in fa_result. */
	disks_close(offered);
	disks_close(sc.disk);
	flex_core_finish();
	end_change(false);
	return 0;
}

static int
flex_detach(struct flex_detach *fd)
{
	int error;

	if ((error = begin_change(true)) != 0)
		return error;
	fd->fd_name[sizeof(fd->fd_name) - 1] = '\0';
	if (strcmp(fd->fd_name, sc.name) != 0) {
		end_change(true);
		return ESRCH;
	}
	mutex_enter(&sc.lock);
	sc.stop = true;
	cv_broadcast(&sc.cv);
	mutex_exit(&sc.lock);
	kthread_join(sc.thread);
	disks_close(sc.disk);
	flex_core_finish();
	printf("flexraid: array %s detached\n", sc.name);
	end_change(false);
	return 0;
}

/*
 * Device
 */

static int
flex_open(dev_t dev, int flags, int fmt, struct lwp *l)
{
	int error = 0;

	if (minor(dev) == FLEX_CONTROL)
		return fmt == S_IFCHR ? 0 : ENXIO;
	if (minor(dev) != FLEX_VOLUME)
		return ENXIO;
	mutex_enter(&sc.lock);
	if (!sc.attached)
		error = ENXIO;
	else if (flags & FWRITE)
		error = EROFS;
	else if (fmt == S_IFBLK)
		sc.block_open = true;
	else
		sc.raw_open = true;
	mutex_exit(&sc.lock);
	return error;
}

static int
flex_close(dev_t dev, int flags, int fmt, struct lwp *l)
{

	if (minor(dev) != FLEX_VOLUME)
		return 0;
	mutex_enter(&sc.lock);
	if (fmt == S_IFBLK)
		sc.block_open = false;
	else
		sc.raw_open = false;
	mutex_exit(&sc.lock);
	return 0;
}

static void
flex_strategy(struct buf *bp)
{

	bp->b_resid = bp->b_bcount;
	if (minor(bp->b_dev) != FLEX_VOLUME)
		bp->b_error = ENXIO;
	else if (!(bp->b_flags & B_READ))
		bp->b_error = EROFS;
	else if (bp->b_blkno < 0 || bp->b_bcount % DEV_BSIZE != 0)
		bp->b_error = EINVAL;
	else if (bounds_check_with_mediasize(bp, DEV_BSIZE,
	    sc.size / DEV_BSIZE) > 0) {
		/* The device is open, so the array stays attached. */
		bp->b_rawblkno = bp->b_blkno;
		mutex_enter(&sc.lock);
		bufq_put(sc.queue, bp);
		cv_signal(&sc.cv);
		mutex_exit(&sc.lock);
		return;
	}
	biodone(bp);
}

static int
flex_read(dev_t dev, struct uio *uio, int flags)
{

	if (minor(dev) != FLEX_VOLUME)
		return ENXIO;
	return physio(flex_strategy, NULL, dev, B_READ, minphys, uio);
}

static void
fill_label(struct disklabel *lp)
{

	memset(lp, 0, sizeof(*lp));
	lp->d_magic = lp->d_magic2 = DISKMAGIC;
	strlcpy(lp->d_typename, "flexraid", sizeof(lp->d_typename));
	strlcpy(lp->d_packname, "fictitious", sizeof(lp->d_packname));
	lp->d_secsize = DEV_BSIZE;
	lp->d_nsectors = 128;
	lp->d_ntracks = 1;
	lp->d_secpercyl = 128;
	/* A label cannot describe a larger volume. */
	lp->d_secperunit = MIN(sc.size / DEV_BSIZE, UINT32_MAX);
	lp->d_ncylinders = lp->d_secperunit / lp->d_secpercyl;
	lp->d_rpm = 7200;
	lp->d_interleave = 1;
	lp->d_npartitions = 1;
	lp->d_partitions[0].p_size = lp->d_secperunit;
	lp->d_partitions[0].p_fstype = FS_BSDFFS;
	lp->d_partitions[0].p_fsize = 2048;
	lp->d_partitions[0].p_frag = 8;
	lp->d_checksum = dkcksum(lp);
}

static int
flex_ioctl(dev_t dev, u_long cmd, void *data, int flags, struct lwp *l)
{

	if (minor(dev) == FLEX_CONTROL) {
		if (!(flags & FWRITE))
			return EBADF;
		switch (cmd) {
		case FLEXIOC_ATTACH:
			return flex_attach(data);
		case FLEXIOC_DETACH:
			return flex_detach(data);
		default:
			return ENOTTY;
		}
	}
	switch (cmd) {
	case DIOCGDINFO:
		fill_label(data);
		return 0;
	case DIOCGPARTINFO: {
		struct partinfo *pi = data;

		memset(pi, 0, sizeof(*pi));
		pi->pi_size = sc.size / DEV_BSIZE;
		pi->pi_secsize = DEV_BSIZE;
		pi->pi_bsize = MAXPHYS;
		pi->pi_fstype = FS_BSDFFS;
		pi->pi_fsize = 2048;
		pi->pi_frag = 8;
		return 0;
	}
	case DIOCGSECTORSIZE:
		*(u_int *)data = DEV_BSIZE;
		return 0;
	case DIOCGMEDIASIZE:
		*(off_t *)data = sc.size;
		return 0;
	case DIOCGCACHE:
		*(int *)data = 0;
		return 0;
	case DIOCCACHESYNC:
		return 0;		/* nothing is ever written */
	default:
		return ENOTTY;
	}
}

static const struct bdevsw flex_bdevsw = {
	.d_open = flex_open,
	.d_close = flex_close,
	.d_strategy = flex_strategy,
	.d_ioctl = flex_ioctl,
	.d_dump = nodump,
	.d_psize = nosize,
	.d_discard = nodiscard,
	.d_flag = D_DISK
};

static const struct cdevsw flex_cdevsw = {
	.d_open = flex_open,
	.d_close = flex_close,
	.d_read = flex_read,
	.d_write = nowrite,
	.d_ioctl = flex_ioctl,
	.d_stop = nostop,
	.d_tty = notty,
	.d_poll = nopoll,
	.d_mmap = nommap,
	.d_kqfilter = nokqfilter,
	.d_discard = nodiscard,
	.d_flag = D_DISK
};

/*
 * Module
 */

static int
flex_init(void)
{
	devmajor_t block = FLEX_MAJOR, raw = FLEX_MAJOR;
	int error;

	mutex_init(&sc.lock, MUTEX_DEFAULT, IPL_NONE);
	cv_init(&sc.cv, "flexraid");
	bufq_alloc(&sc.queue, "fcfs", 0);
	sc.bounce = kmem_alloc(BLOCK, KM_SLEEP);
	error = devsw_attach(FLEX_DEVICE, &flex_bdevsw, &block, &flex_cdevsw,
	    &raw);
	if (error != 0) {
		kmem_free(sc.bounce, BLOCK);
		bufq_free(sc.queue);
		cv_destroy(&sc.cv);
		mutex_destroy(&sc.lock);
	}
	return error;
}

static int
flex_fini(void)
{
	int error;

	/* Stays in this state, so that nothing can be attached any more. */
	if ((error = begin_change(false)) != 0)
		return error;
	devsw_detach(&flex_bdevsw, &flex_cdevsw);
	kmem_free(sc.bounce, BLOCK);
	bufq_free(sc.queue);
	cv_destroy(&sc.cv);
	mutex_destroy(&sc.lock);
	return 0;
}

static int
flexraid_modcmd(modcmd_t cmd, void *arg)
{

	switch (cmd) {
	case MODULE_CMD_INIT:
		return flex_init();
	case MODULE_CMD_FINI:
		return flex_fini();
	case MODULE_CMD_AUTOUNLOAD:
		return EBUSY;
	default:
		return ENOTTY;
	}
}
