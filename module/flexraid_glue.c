/*
 * Thin C layer between the NetBSD kernel and the RAID core in Ada. It owns
 * the device, the disks and the thread that runs the core. Only one array.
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
#define IDLE_SECONDS	5
CTASSERT(BLOCK <= MAXPHYS);

/* Implemented in flexraid_core.adb. */
void	flex_core_start(void);
void	flex_core_finish(void);
int	flex_core_assemble(int);
int	flex_core_missing(void);
int64_t	flex_core_size(void);
void	flex_core_name(char *, int);
int	flex_core_recover(void);
int	flex_core_read(int64_t, void *, int);
int	flex_core_write(int64_t, void *, int);
int	flex_core_flush(void);
int	flex_core_clean(void);

/* Called from Ada. */
void	*flex_allocate(int64_t);
void	flex_free(void *, int64_t);
int	flex_read_meta(int, int, void *);
void	flex_bind(int, int);
int	flex_read_block(int, int64_t, void *);
int	flex_write_block(int, int64_t, void *);
int	flex_write_meta(int, int, void *, int);
int	flex_flush_disks(void);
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
	bool		written;	/* since the last cleaning */
	bool		broken;		/* a write failed */
	bool		clean_now;	/* asked together with a flush */
	unsigned	flush_asked;	/* flushes, counted */
	unsigned	flush_done;
	int		flush_error;	/* of the last one */
	bool		block_open;
	bool		raw_open;
	struct bufq_state *queue;

	/* Constant while attached. */
	struct lwp	*thread;
	int64_t		size;
	char		name[40];
	struct flex_disk disk[FLEX_DISKS];	/* by disk number */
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
disk_io(struct flex_disk *d, int64_t offset, void *data, int length, int flags)
{
	struct buf *bp;
	int error;

	if (d->vp == NULL)
		return ENXIO;
	if (offset < 0 || offset % DEV_BSIZE != 0 || 
	    length % DEV_BSIZE != 0 || offset > d->size - length)
		return EINVAL;
	bp = getiobuf(d->vp, true);
	bp->b_cflags |= BC_BUSY;
	bp->b_flags = flags;
	bp->b_data = data;
	bp->b_bcount = bp->b_bufsize = bp->b_resid = length;
	bp->b_dev = d->vp->v_rdev;
	bp->b_blkno = bp->b_rawblkno = offset / DEV_BSIZE;
	BIO_SETPRIO(bp, BPRIO_TIMELIMITED);
	if (!(flags & B_READ)) {
		mutex_enter(d->vp->v_interlock);
		d->vp->v_numoutput++;
		mutex_exit(d->vp->v_interlock);
	}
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
	return disk_io(&sc.disk[number], offset, data, BLOCK, B_READ);
}

int
flex_write_block(int number, int64_t offset, void *data)
{

	KASSERT(number >= 0 && number < FLEX_DISKS);
	return disk_io(&sc.disk[number], offset, data, BLOCK, B_WRITE);
}

static int64_t
meta_offset(struct flex_disk *d, int copy)
{

	return copy == 0 ? 0 : d->size / BLOCK * BLOCK - META;
}

int
flex_write_meta(int number, int copy, void *data, int length)
{
	struct flex_disk *d = &sc.disk[number];
	int done, count, error = 0;

	length = roundup(length, DEV_BSIZE);
	for (done = 0; done < length && error == 0; done += count) {
		count = MIN(length - done, BLOCK);
		error = disk_io(d, meta_offset(d, copy) + done,
		    (char *)data + done, count, B_WRITE);
	}
	return error;
}

/* Empty the write cache of every disk. */
int
flex_flush_disks(void)
{
	int i, e, error = 0;
	int force = 1;

	for (i = 0; i < FLEX_DISKS; i++) {
		if (sc.disk[i].vp == NULL)
			continue;
		e = VOP_IOCTL(sc.disk[i].vp, DIOCCACHESYNC, &force, FWRITE,
		    NOCRED);
		/* ENODEV: the disk has no cache to empty. */
		if (e != 0 && e != ENODEV) {
			printf("flexraid: disk %d: cache flush failed (%d)\n",
			    i, e);
			error = e;
		}
	}
	return error;
}

int
flex_read_meta(int candidate, int copy, void *data)
{
	struct flex_disk *d = &offered[candidate];
	int64_t offset;
	int i, error = 0;

	if (d->size < 2 * META)
		return EINVAL;
	offset = meta_offset(d, copy);
	for (i = 0; i < META / BLOCK && error == 0; i++)
		error = disk_io(d, offset + i * BLOCK,
		    (char *)data + i * BLOCK, BLOCK, B_READ);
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
	int error;

	if (bp->b_flags & B_READ)
		error = flex_core_read(offset, bp->b_data, bp->b_bcount);
	else {
		error = flex_core_write(offset, bp->b_data, bp->b_bcount);
		if (error == 0 && (bp->b_flags & B_MEDIA_FUA))
			error = flex_core_flush();
		mutex_enter(&sc.lock);
		sc.written = true;
		if (error != 0 && !sc.broken) {
			sc.broken = true;
			printf("flexraid: array %s: a write failed; no more "
			    "writes until it is attached again\n", sc.name);
		}
		mutex_exit(&sc.lock);
	}
	bp->b_error = error;
	bp->b_resid = error == 0 ? 0 : bp->b_bcount;
	biodone(bp);
}

static void
flex_thread(void *arg)
{
	struct buf *bp;
	unsigned asked;
	bool clean;
	int error;

	mutex_enter(&sc.lock);
	for (;;) {
		if (sc.flush_asked != sc.flush_done) {
			/* Covers the writes that had ended when it was asked. */
			asked = sc.flush_asked;
			clean = sc.clean_now;
			sc.clean_now = false;
			if (clean)
				sc.written = false;
			mutex_exit(&sc.lock);
			error = clean ? flex_core_clean() : flex_core_flush();
			mutex_enter(&sc.lock);
			sc.flush_error = error;
			sc.flush_done = asked;
			cv_broadcast(&sc.cv);
		} else if ((bp = bufq_get(sc.queue)) != NULL) {
			mutex_exit(&sc.lock);
			serve(bp);
			mutex_enter(&sc.lock);
		} else if (sc.stop)
			break;
		else if (!sc.written || sc.broken)
			cv_wait(&sc.cv, &sc.lock);
		else if (cv_timedwait(&sc.cv, &sc.lock, IDLE_SECONDS * hz) ==
		    EWOULDBLOCK) {
			/* Nothing for a while: a power loss now is harmless. */
			sc.written = false;
			mutex_exit(&sc.lock);
			(void)flex_core_clean();
			mutex_enter(&sc.lock);
		}
	}
	mutex_exit(&sc.lock);
	(void)flex_core_clean();
	kthread_exit(0);
}

/* Ask the thread to make everything durable, and wait. */
static int
flush(bool clean)
{
	unsigned ticket;
	int error;

	mutex_enter(&sc.lock);
	ticket = ++sc.flush_asked;
	if (clean)
		sc.clean_now = true;
	cv_broadcast(&sc.cv);
	while ((int)(sc.flush_done - ticket) < 0)
		cv_wait(&sc.cv, &sc.lock);
	error = sc.flush_error;
	mutex_exit(&sc.lock);
	return error;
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

	if ((error = flex_core_recover()) != 0) {
		disks_close(sc.disk);
		flex_core_finish();
		end_change(false);
		return error;
	}
	sc.stop = sc.written = sc.broken = sc.clean_now = false;
	sc.flush_asked = sc.flush_done = 0;
	error = kthread_create(PRI_NONE, KTHREAD_MUSTJOIN, NULL, flex_thread,
	    NULL, &sc.thread, "flexraid");
	if (error != 0) {
		disks_close(sc.disk);
		flex_core_finish();
		end_change(false);
		return error;
	}
	end_change(true);
	printf("flexraid: array %s attached, %" PRId64 " MiB\n",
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
	bool written;

	if (minor(dev) != FLEX_VOLUME)
		return 0;
	/* Also how a normal shutdown leaves the array clean. */
	mutex_enter(&sc.lock);
	written = sc.written;
	mutex_exit(&sc.lock);
	if (written)
		(void)flush(true);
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

static int
flex_write(dev_t dev, struct uio *uio, int flags)
{

	if (minor(dev) != FLEX_VOLUME)
		return ENXIO;
	return physio(flex_strategy, NULL, dev, B_WRITE, minphys, uio);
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
		*(int *)data = DKCACHE_READ | DKCACHE_WRITE;
		return 0;
	case DIOCCACHESYNC:
		return flush(false);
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
	.d_write = flex_write,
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
	error = devsw_attach(FLEX_DEVICE, &flex_bdevsw, &block, &flex_cdevsw,
	    &raw);
	if (error != 0) {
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
