/*
 * Thin C layer between the NetBSD kernel and the RAID core in Ada. It owns
 * the device, the disks and the thread that runs the core. Only one array.
 *
 * The volume is an ordinary disk, flex0: dksubr.c gives it labels, wedges,
 * statistics and the usual ioctls.
 *
 * The core is not reentrant. It is called while an array is being attached,
 * and after that only by the thread. Other code asks the thread: see ask.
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

#include <dev/dkvar.h>

#include <miscfs/specfs/specdev.h>

#include <ufs/ffs/fs.h>

#include "flexraid_io.h"

MODULE(MODULE_CLASS_DRIVER, flexraid, "dk_subr");

#define BLOCK	65536		/* Block_Bytes in raid.ads */
#define META	524288		/* Meta_Bytes in raid.ads */
#define IDLE_SECONDS	5
#define MOST_WRITES	16		/* in a batch */
#define CHUNK		16	/* stripes of background work at once: 1 MiB */
#define REST		50000	/* us without requests: work at full speed */
#define LEAST_RATE	(10 * 1000 * 1000)	/* background bytes/s, per disk */
CTASSERT(BLOCK == MAXPHYS);

/* Request in raid-volume.ads. */
struct flex_request {
	int64_t		offset;
	int32_t		length;
	void		*data;
};

/* Implemented in flexraid_core.adb. */
void	flex_core_start(void);
void	flex_core_finish(void);
int	flex_core_assemble(int);
int	flex_core_missing(void);
int64_t	flex_core_size(void);
void	flex_core_name(char *, int);
int	flex_core_recover(void);
int	flex_core_read(int64_t, void *, int);
int	flex_core_batch_limit(void);
int	flex_core_write_batch(const struct flex_request *, int);
int	flex_core_flush(void);
int	flex_core_clean(void);
int	flex_core_alignment(void);
int	flex_core_work(int);
int	flex_core_fail(int);
int64_t	flex_core_disk_size(void);
int	flex_core_plan_replace(int, int *);
int	flex_core_replace(int, int, uint64_t);
int	flex_core_change(const struct flex_change *);
int	flex_core_tables(void *);

/* Called from Ada. */
void	*flex_allocate(int64_t);
void	flex_free(void *, int64_t);
int	flex_read_meta(int, int, void *);
void	flex_bind(int, int);
int	flex_read_block(int, int64_t, void *);
int	flex_write_block(int, int64_t, void *);
int	flex_write_meta(int, int, void *, int);
void	flex_start_io(int, int64_t, void *, int, int);
int	flex_wait_io(void);
int	flex_flush_disks(void);
void	flex_take_failure(int *, int64_t *, int *);
void	flex_retire(int, int);
void	flex_erase_retired(void);
void	flex_rename(int, int);
void	__gnat_last_chance_handler(const char *, int) __dead;

struct flex_disk {
	struct vnode	*vp;
	dev_t		dev;		/* a disk that vanished loses its own */
	int64_t		size;
	int64_t		moved;		/* bytes read and written */
	bool		cached;		/* written since the last flush */
	/* The first failure that the core did not see yet. */
	bool		failed;
	bool		fail_writing;
	int64_t		fail_offset;
	bool		test_dead;	/* see FLEXIOC_BREAK */
	bool		test_bad;
	int64_t		test_offset;
	char		path[32];
};

enum left { WORK_NONE, WORK_MORE, WORK_WAITS };		/* flex_core_work */

/* Something for the thread to do between two requests. */
struct job {
	enum { JOB_FLUSH, JOB_CLEAN, JOB_TABLES, JOB_FAIL, JOB_REPLACE,
	    JOB_CHANGE } kind;
	int		number;		/* disk */
	struct flex_disk *disk;		/* new one; its vp is taken */
	uint64_t	uid;
	void		*data;
	int		error;		/* answer */
	bool		done;
	STAILQ_ENTRY(job) next;
};

/* Speed of the background work, as tokens that it spends. */
struct bucket {
	int64_t		rate;		/* bytes/s */
	int64_t		credit;
};

static struct {
	kmutex_t	lock;		/* protects everything below */
	kcondvar_t	cv;		/* for the thread */
	kcondvar_t	answered;
	bool		changing;	/* being attached or detached */
	bool		attached;
	bool		stop;
	bool		written;	/* since the last cleaning */
	bool		broken;		/* too many disks failed */
	unsigned	opening;	/* in the middle of flex_open */
	enum left	work;
	struct bucket	least;
	struct bucket	most;		/* rate 0: no limit */
	STAILQ_HEAD(, job) jobs;
	struct bufq_state *queue;
	struct flex_disk disk[FLEX_DISKS];	/* by disk number */

	/* Constant while attached. */
	struct lwp	*thread;
	int64_t		size;
	char		name[40];

	/* Only for the thread. */
	bool		reshaped;	/* tell the system the new size */
	struct flex_disk retired[FLEX_DISKS];	/* metadata to be erased */
	struct timeval	last_request;
	struct timeval	last_credit;
	bool		background;	/* I/O is for background work */
} sc;

static device_t flex_device;

/* Requests to disks that were started and not waited for yet. */
static struct {
	kmutex_t	lock;		/* also for the failures of disks */
	kcondvar_t	cv;
	unsigned	count;
	int		error;
} started;

/*
 * Disks offered while attaching, or to join, before their numbers are known.
 * The thread takes those that join from here.
 */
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

/* Remember the first failure of a disk, or rather a failed write. */
static void
note_failure(struct flex_disk *d, int64_t offset, bool writing, int error)
{

	KASSERT(mutex_owned(&started.lock));
	started.error = error;
	if (!d->failed || (writing && !d->fail_writing)) {
		d->failed = true;
		d->fail_writing = writing;
		d->fail_offset = offset;
	}
}

static void
io_done(struct buf *bp)
{
	struct flex_disk *d = bp->b_private;
	int64_t offset = (int64_t)bp->b_blkno * DEV_BSIZE;
	bool writing = !(bp->b_flags & B_READ);
	int error = bp->b_error;

	if (error == 0 && bp->b_resid != 0)
		error = EIO;
	putiobuf(bp);
	mutex_enter(&started.lock);
	if (error != 0)
		note_failure(d, offset, writing, error);
	if (--started.count == 0)
		cv_broadcast(&started.cv);
	mutex_exit(&started.lock);
}

/* Tests asked that this request fail. */
static bool
test_fails(struct flex_disk *d, int64_t offset, int length, int flags)
{

	if (d->test_bad && offset <= d->test_offset &&
	    d->test_offset < offset + length) {
		if (flags & B_READ)
			return true;
		d->test_bad = false;
	}
	return d->test_dead;
}

/* Start a request. The data must stay where it is until wait_io. */
static void
start_io(struct flex_disk *d, int64_t offset, void *data, int length,
    int flags)
{
	struct buf *bp;
	int done, count;

	if (d->vp == NULL || offset < 0 || offset % DEV_BSIZE != 0 ||
	    length % DEV_BSIZE != 0 || offset > d->size - length ||
	    test_fails(d, offset, length, flags)) {
		mutex_enter(&started.lock);
		note_failure(d, offset, !(flags & B_READ),
		    d->vp == NULL ? ENXIO : EIO);
		mutex_exit(&started.lock);
		return;
	}
	if (!(flags & B_READ))
		d->cached = true;
	d->moved += length;
	for (done = 0; done < length; done += count) {
		count = MIN(length - done, MAXPHYS);
		bp = getiobuf(d->vp, true);
		bp->b_cflags |= BC_BUSY;
		bp->b_flags = flags;
		bp->b_data = (char *)data + done;
		bp->b_bcount = bp->b_bufsize = bp->b_resid = count;
		bp->b_private = d;
		bp->b_dev = d->dev;
		bp->b_blkno = bp->b_rawblkno = (offset + done) / DEV_BSIZE;
		bp->b_iodone = io_done;
		BIO_SETPRIO(bp, sc.background ?
		    BPRIO_TIMENONCRITICAL : BPRIO_TIMELIMITED);
		mutex_enter(&started.lock);
		started.count++;
		mutex_exit(&started.lock);
		if (!(flags & B_READ)) {
			mutex_enter(d->vp->v_interlock);
			d->vp->v_numoutput++;
			mutex_exit(d->vp->v_interlock);
		}
		VOP_STRATEGY(d->vp, bp);
	}
}

static int
wait_io(void)
{
	int error;

	mutex_enter(&started.lock);
	while (started.count > 0)
		cv_wait(&started.cv, &started.lock);
	error = started.error;
	started.error = 0;
	mutex_exit(&started.lock);
	return error;
}

static int
disk_io(struct flex_disk *d, int64_t offset, void *data, int length, int flags)
{

	KASSERT(started.count == 0);
	start_io(d, offset, data, length, flags);
	return wait_io();
}

void
flex_start_io(int number, int64_t offset, void *data, int length, int writing)
{

	KASSERT(number >= 0 && number < FLEX_DISKS);
	start_io(&sc.disk[number], offset, data, length,
	    writing ? B_WRITE : B_READ);
}

int
flex_wait_io(void)
{

	return wait_io();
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

	return disk_io(d, meta_offset(d, copy), data, roundup(length, DEV_BSIZE),
	    B_WRITE);
}

/* Empty the write cache of every disk that was written. */
int
flex_flush_disks(void)
{
	int i, e, error = 0;
	int force = 1;

	for (i = 0; i < FLEX_DISKS; i++) {
		if (sc.disk[i].vp == NULL || !sc.disk[i].cached)
			continue;
		e = sc.disk[i].test_dead ? EIO : VOP_IOCTL(sc.disk[i].vp,
		    DIOCCACHESYNC, &force, FWRITE, NOCRED);
		/* ENODEV: the disk has no cache to empty. */
		if (e != 0 && e != ENODEV) {
			printf("flexraid: %s: cache flush failed (%d)\n",
			    sc.disk[i].path, e);
			error = e;
			mutex_enter(&started.lock);
			note_failure(&sc.disk[i], 0, true, e);
			started.error = 0;
			mutex_exit(&started.lock);
		} else
			sc.disk[i].cached = false;
	}
	return error;
}

int
flex_read_meta(int candidate, int copy, void *data)
{
	struct flex_disk *d = &offered[candidate];

	if (d->size < 2 * META)
		return EINVAL;
	return disk_io(d, meta_offset(d, copy), data, META, B_READ);
}

/* The core found which disk of the array this is. */
void
flex_bind(int candidate, int number)
{

	mutex_enter(&sc.lock);
	KASSERT(sc.disk[number].vp == NULL);
	sc.disk[number] = offered[candidate];
	offered[candidate].vp = NULL;
	mutex_exit(&sc.lock);
}

static void
disk_close(struct flex_disk *d)
{

	if (d->vp != NULL)
		(void)vn_close(d->vp, FREAD | FWRITE, curlwp->l_cred);
	d->vp = NULL;
}

/* One disk that failed, or -1. */
void
flex_take_failure(int *number, int64_t *offset, int *writing)
{
	struct flex_disk *d;
	int i;

	*number = -1;
	*offset = 0;
	*writing = 0;
	mutex_enter(&started.lock);
	for (i = 0; i < FLEX_DISKS; i++) {
		d = &sc.disk[i];
		if (d->failed) {
			*number = i;
			*offset = d->fail_offset;
			*writing = d->fail_writing;
			d->failed = false;
			break;
		}
	}
	mutex_exit(&started.lock);
}

/* The array does not use this disk any more. */
void
flex_retire(int number, int erase)
{
	struct flex_disk *d = &sc.disk[number], old = *d;

	mutex_enter(&sc.lock);
	memset(d, 0, sizeof(*d));
	if (erase)
		sc.retired[number] = old;
	else {
		/* The name stays, for commands about this disk. */
		strlcpy(d->path, old.path, sizeof(d->path));
		sc.work = WORK_MORE;		/* a spare takes over */
	}
	mutex_exit(&sc.lock);
	if (!erase) {
		disk_close(&old);
		printf("flexraid: array %s: disk %d (%s) left the array; it "
		    "can be pulled out\n", sc.name, number, old.path);
	}
}

/* The tables without these disks are safe. */
void
flex_erase_retired(void)
{
	struct flex_disk *d;
	void *zeros = NULL;
	int i;

	for (i = 0; i < FLEX_DISKS; i++) {
		d = &sc.retired[i];
		if (d->vp == NULL)
			continue;
		if (zeros == NULL)
			zeros = kmem_zalloc(META, KM_SLEEP);
		(void)disk_io(d, meta_offset(d, 0), zeros, META, B_WRITE);
		(void)disk_io(d, meta_offset(d, 1), zeros, META, B_WRITE);
		disk_close(d);
		printf("flexraid: array %s: %s is not used any more; it can "
		    "be pulled out\n", sc.name, d->path);
	}
	if (zeros != NULL)
		kmem_free(zeros, META);
}

void
flex_rename(int from, int to)
{

	mutex_enter(&sc.lock);
	KASSERT(sc.disk[to].vp == NULL);
	sc.disk[to] = sc.disk[from];
	memset(&sc.disk[from], 0, sizeof(sc.disk[from]));
	mutex_exit(&sc.lock);
}

static int
disk_open(struct flex_disk *d, const char *path)
{
	struct pathbuf *pb;
	uint64_t sectors;
	unsigned int size;
	int error;

	memset(d, 0, sizeof(*d));
	strlcpy(d->path, path, sizeof(d->path));
	pb = pathbuf_create(path);
	error = vn_bdev_openpath(pb, &d->vp, curlwp);
	pathbuf_destroy(pb);
	if (error != 0) {
		d->vp = NULL;
		return error;
	}
	d->dev = d->vp->v_rdev;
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

	for (i = 0; i < FLEX_DISKS; i++)
		disk_close(&d[i]);
}

/*
 * The thread that serves requests
 */

static void
done(struct buf *bp, int error)
{

	bp->b_error = error;
	bp->b_resid = error == 0 ? 0 : bp->b_bcount;
	dk_done(device_private(flex_device), bp);
}

static void
serve_read(struct buf *bp)
{

	done(bp, flex_core_read((int64_t)bp->b_rawblkno * DEV_BSIZE, bp->b_data,
	    bp->b_bcount));
}

static void
serve_writes(struct buf **list, int count)
{
	struct flex_request request[MOST_WRITES];
	bool flush = false;
	int i, error;

	for (i = 0; i < count; i++) {
		request[i].offset = (int64_t)list[i]->b_rawblkno * DEV_BSIZE;
		request[i].length = list[i]->b_bcount;
		request[i].data = list[i]->b_data;
		if (list[i]->b_flags & B_MEDIA_FUA)
			flush = true;
	}
	error = flex_core_write_batch(request, count);
	if (error == 0 && flush)
		error = flex_core_flush();
	mutex_enter(&sc.lock);
	sc.written = true;
	if (error != 0 && !sc.broken) {
		sc.broken = true;
		printf("flexraid: array %s: too many disks failed; no more "
		    "writes until it is attached again\n", sc.name);
	}
	mutex_exit(&sc.lock);
	for (i = 0; i < count; i++)
		done(list[i], error);
}

static int64_t
elapsed(const struct timeval *now, const struct timeval *since)
{
	struct timeval tv;

	timersub(now, since, &tv);
	return (int64_t)tv.tv_sec * 1000000 + tv.tv_usec;
}

/* A little at a time, so that a rest does not end in a burst. */
static void
fill(struct bucket *b, int64_t us)
{

	b->credit = MIN(b->credit + b->rate * MIN(us, 1000000) / 1000000,
	    CHUNK * BLOCK);
}

/*
 * Requests come first. Background work uses the time without requests, and
 * gets the least speed that was set for it even when there is none.
 */
static bool
may_work(void)
{
	struct timeval now;

	if (sc.work != WORK_MORE || sc.broken)
		return false;
	microuptime(&now);
	fill(&sc.least, elapsed(&now, &sc.last_credit));
	fill(&sc.most, elapsed(&now, &sc.last_credit));
	sc.last_credit = now;
	if (sc.most.rate != 0 && sc.most.credit <= 0)
		return false;
	return sc.least.credit > 0 ||
	    elapsed(&now, &sc.last_request) >= REST;
}

static void
work(void)
{
	int64_t before[FLEX_DISKS], most = 0;
	enum left left;
	int i;

	for (i = 0; i < FLEX_DISKS; i++)
		before[i] = sc.disk[i].moved;
	mutex_enter(&sc.lock);
	sc.work = WORK_NONE;		/* unless a disk leaves meanwhile */
	mutex_exit(&sc.lock);
	sc.background = true;
	left = flex_core_work(CHUNK);
	sc.background = false;
	for (i = 0; i < FLEX_DISKS; i++)
		most = MAX(most, sc.disk[i].moved - before[i]);
	mutex_enter(&sc.lock);
	if (sc.work == WORK_NONE)
		sc.work = left;
	/* The least speed was reached with time that nobody wanted. */
	sc.least.credit = MAX(sc.least.credit - most, -CHUNK * BLOCK);
	sc.most.credit -= most;
	mutex_exit(&sc.lock);
}

/*
 * The volume has another size or shape. The close of the device holds this lock
 * while it waits for the thread, so the thread may not wait for it.
 */
static void
reshape(void)
{
	struct dk_softc *dksc = device_private(flex_device);
	struct disk *dk = &dksc->sc_dkdev;
	int64_t size = flex_core_size();

	if (!mutex_tryenter(&dk->dk_openlock))
		return;			/* again later */
	sc.reshaped = false;
	dk->dk_geom.dg_physsecsize = flex_core_alignment();
	dk->dk_geom.dg_secperunit = size / DEV_BSIZE;
	dk->dk_geom.dg_ncylinders = dk->dk_geom.dg_secperunit / (128 * 16);
	disk_set_info(flex_device, dk, "flexraid");
	mutex_exit(&dk->dk_openlock);
	if (size != sc.size)
		printf("flexraid: array %s: now %" PRId64 " MiB\n", sc.name,
		    size >> 20);
	sc.size = size;
}

static void
serve_job(struct job *j)
{
	int place;

	switch (j->kind) {
	case JOB_FLUSH:
		j->error = flex_core_flush();
		break;
	case JOB_CLEAN:
		mutex_enter(&sc.lock);
		sc.written = false;
		mutex_exit(&sc.lock);
		j->error = flex_core_clean();
		break;
	case JOB_TABLES:
		j->number = flex_core_tables(j->data);
		break;
	case JOB_FAIL:
		j->error = flex_core_fail(j->number);
		break;
	case JOB_CHANGE:
		j->error = flex_core_change(j->data);
		sc.reshaped = true;
		reshape();	/* before the answer, when possible */
		mutex_enter(&sc.lock);
		sc.work = WORK_MORE;
		mutex_exit(&sc.lock);
		break;
	case JOB_REPLACE:
		if (j->disk->size < flex_core_disk_size()) {
			j->error = ENOSPC;
			break;
		}
		j->error = flex_core_plan_replace(j->number, &place);
		if (j->error != 0)
			break;
		mutex_enter(&sc.lock);
		KASSERT(sc.disk[place].vp == NULL);
		sc.disk[place] = *j->disk;
		j->disk->vp = NULL;
		mutex_exit(&sc.lock);
		j->error = flex_core_replace(j->number, place, j->uid);
		if (j->error == EINVAL) {
			/* Refused before anything changed. */
			mutex_enter(&sc.lock);
			*j->disk = sc.disk[place];
			memset(&sc.disk[place], 0, sizeof(sc.disk[place]));
			mutex_exit(&sc.lock);
			break;
		}
		mutex_enter(&sc.lock);
		sc.work = WORK_MORE;
		mutex_exit(&sc.lock);
		break;
	}
}

static void
flex_thread(void *arg)
{
	struct buf *bp, *list[MOST_WRITES];
	struct job *j;
	int count, limit, error;

	limit = MIN(flex_core_batch_limit(), MOST_WRITES);
	microuptime(&sc.last_credit);
	sc.last_request = sc.last_credit;
	mutex_enter(&sc.lock);
	for (;;) {
		if (sc.reshaped) {
			mutex_exit(&sc.lock);
			reshape();
			mutex_enter(&sc.lock);
		}
		if ((j = STAILQ_FIRST(&sc.jobs)) != NULL) {
			/* A flush covers the writes that had ended by then. */
			STAILQ_REMOVE_HEAD(&sc.jobs, next);
			mutex_exit(&sc.lock);
			serve_job(j);
			mutex_enter(&sc.lock);
			j->done = true;
			cv_broadcast(&sc.answered);
		} else if (sc.stop && bufq_peek(sc.queue) == NULL)
			break;
		else if (may_work()) {
			mutex_exit(&sc.lock);
			work();
			if (flex_core_size() != sc.size)
				sc.reshaped = true;
			mutex_enter(&sc.lock);
			/* Requests take turns with it. */
			if ((bp = bufq_get(sc.queue)) != NULL)
				goto request;
		} else if ((bp = bufq_get(sc.queue)) != NULL) {
request:
			/* Writes that are waiting go together. */
			for (count = 0; bp != NULL && !(bp->b_flags & B_READ);
			    bp = count < limit ? bufq_get(sc.queue) : NULL)
				list[count++] = bp;
			mutex_exit(&sc.lock);
			if (count > 0)
				serve_writes(list, count);
			if (bp != NULL)
				serve_read(bp);
			microuptime(&sc.last_request);
			mutex_enter(&sc.lock);
		} else if (sc.work == WORK_MORE && !sc.broken)
			(void)cv_timedwait(&sc.cv, &sc.lock, 1);
		else if (sc.reshaped)
			(void)cv_timedwait(&sc.cv, &sc.lock, 1);
		else if (!sc.written || sc.broken)
			cv_wait(&sc.cv, &sc.lock);
		else if (cv_timedwait(&sc.cv, &sc.lock, IDLE_SECONDS * hz) ==
		    EWOULDBLOCK) {
			/* Nothing for a while: a power loss now is harmless. */
			sc.written = false;
			mutex_exit(&sc.lock);
			error = flex_core_clean();
			mutex_enter(&sc.lock);
			if (error != 0)
				sc.broken = true;
		}
	}
	mutex_exit(&sc.lock);
	(void)flex_core_clean();
	kthread_exit(0);
}

/* Give the thread something to do, and wait. */
static int
ask(struct job *j)
{

	j->error = 0;
	j->done = false;
	mutex_enter(&sc.lock);
	STAILQ_INSERT_TAIL(&sc.jobs, j, next);
	cv_signal(&sc.cv);
	while (!j->done)
		cv_wait(&sc.answered, &sc.lock);
	mutex_exit(&sc.lock);
	return j->error;
}

static int
flush(bool clean)
{
	struct job j = { .kind = clean ? JOB_CLEAN : JOB_FLUSH };

	return ask(&j);
}

/*
 * Attach and detach
 */

/* One change at a time, and none while the device is open. */
static int
begin_change(bool attached)
{
	struct dk_softc *dksc = device_private(flex_device);
	int error = 0;

	mutex_enter(&sc.lock);
	if (sc.changing || sc.opening > 0 || DK_BUSY(dksc, 0))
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

/* Make the volume a disk of the system. */
static void
disk_appears(void)
{
	struct dk_softc *dksc = device_private(flex_device);
	struct disk_geom *dg = &dksc->sc_dkdev.dk_geom;

	memset(dg, 0, sizeof(*dg));
	dg->dg_secsize = DEV_BSIZE;
	dg->dg_secperunit = sc.size / DEV_BSIZE;
	dg->dg_nsectors = 128;
	dg->dg_ntracks = 16;
	dg->dg_ncylinders = dg->dg_secperunit / (128 * 16);
	dg->dg_physsecsize = flex_core_alignment();
	bufq_alloc(&dksc->sc_bufq, "fcfs", 0);
	dk_attach(dksc);
	disk_attach(&dksc->sc_dkdev);
	disk_set_info(flex_device, &dksc->sc_dkdev, "flexraid");
	dksc->sc_flags &= ~DKF_WARNLABEL;
	dksc->sc_flags |= DKF_INITED;
}

static void
disk_vanishes(void)
{
	struct dk_softc *dksc = device_private(flex_device);

	dkwedge_delall(&dksc->sc_dkdev);
	dksc->sc_flags &= ~(DKF_INITED | DKF_VLABEL | DKF_KLABEL | DKF_WLABEL);
	dk_drain(dksc);
	bufq_free(dksc->sc_bufq);
	dksc->sc_bufq = NULL;
	dk_detach(dksc);
	disk_detach(&dksc->sc_dkdev);
}

static int
flex_attach(struct flex_attach *fa)
{
	struct dk_softc *dksc = device_private(flex_device);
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
	sc.stop = sc.written = sc.broken = sc.background = false;
	sc.reshaped = false;
	sc.work = WORK_MORE;
	sc.least.rate = LEAST_RATE;
	sc.most.rate = 0;
	sc.least.credit = sc.most.credit = 0;
	disk_appears();
	error = kthread_create(PRI_NONE, KTHREAD_MUSTJOIN, NULL, flex_thread,
	    NULL, &sc.thread, "flexraid");
	if (error != 0) {
		disk_vanishes();
		disks_close(sc.disk);
		flex_core_finish();
		end_change(false);
		return error;
	}
	end_change(true);
	printf("flexraid: array %s attached, %" PRId64 " MiB\n",
	    sc.name, sc.size >> 20);
	dkwedge_discover(&dksc->sc_dkdev);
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
	disk_vanishes();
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
 * Requests about the array
 */

/* The array stays attached until leave. */
static int
enter(char *name, size_t size, bool any)
{
	int error = 0;

	name[size - 1] = '\0';
	mutex_enter(&sc.lock);
	if (sc.changing)
		error = EBUSY;
	else if (!sc.attached)
		error = ENXIO;
	else if (!any && strcmp(name, sc.name) != 0)
		error = ESRCH;
	else
		sc.opening++;
	mutex_exit(&sc.lock);
	return error;
}

static void
leave(void)
{

	mutex_enter(&sc.lock);
	sc.opening--;
	mutex_exit(&sc.lock);
}

static int
flex_status(struct flex_status *fs)
{
	struct dk_softc *dksc = device_private(flex_device);
	struct job j = { .kind = JOB_TABLES };
	int i, error;

	if ((error = enter(fs->fs_name, sizeof(fs->fs_name), true)) != 0)
		return error;
	if (fs->fs_tables != NULL) {
		j.data = kmem_zalloc(META, KM_SLEEP);
		error = ask(&j);
		if (error == 0 && j.number > fs->fs_length)
			error = ENOSPC;
		if (error == 0)
			error = copyout(j.data, fs->fs_tables, j.number);
		fs->fs_length = j.number;
		kmem_free(j.data, META);
	}
	mutex_enter(&sc.lock);
	memcpy(fs->fs_name, sc.name, sizeof(fs->fs_name));
	fs->fs_broken = sc.broken;
	fs->fs_open = dksc->sc_dkdev.dk_openmask != 0;
	fs->fs_work = sc.work;
	fs->fs_least = sc.least.rate;
	fs->fs_most = sc.most.rate;
	for (i = 0; i < FLEX_DISKS; i++)
		strlcpy(fs->fs_disk[i], sc.disk[i].path,
		    sizeof(fs->fs_disk[i]));
	mutex_exit(&sc.lock);
	leave();
	return error;
}

static int
flex_fail(struct flex_fail *ff)
{
	struct job j = { .kind = JOB_FAIL, .number = ff->ff_disk };
	int error;

	if ((error = enter(ff->ff_name, sizeof(ff->ff_name), false)) != 0)
		return error;
	error = ask(&j);
	leave();
	return error;
}

static int
flex_replace(struct flex_replace *fr)
{
	struct flex_disk disk;
	struct job j = { .kind = JOB_REPLACE, .number = fr->fr_old,
	    .uid = fr->fr_uid, .disk = &disk };
	int error;

	if ((error = enter(fr->fr_name, sizeof(fr->fr_name), false)) != 0)
		return error;
	fr->fr_disk[sizeof(fr->fr_disk) - 1] = '\0';
	if ((error = disk_open(&disk, fr->fr_disk)) == 0)
		error = ask(&j);
	disk_close(&disk);		/* unless the array took it */
	leave();
	return error;
}

static int
flex_change(struct flex_change *fc)
{
	static bool joining;		/* offered is in use; sc.lock */
	struct job j = { .kind = JOB_CHANGE, .data = fc };
	int i, error;

	if (fc->fc_joining < 0 || fc->fc_joining >= FLEX_DISKS)
		return EINVAL;
	fc->fc_name[sizeof(fc->fc_name) - 1] = '\0';
	if (fc->fc_shrink) {
		/* Nobody may open it until the end is gone. */
		if ((error = begin_change(true)) != 0)
			return error;
		error = strcmp(fc->fc_name, sc.name) != 0 ? ESRCH : ask(&j);
		end_change(true);
		return error;
	}
	if ((error = enter(fc->fc_name, sizeof(fc->fc_name), false)) != 0)
		return error;
	mutex_enter(&sc.lock);
	if (joining)
		error = EBUSY;
	else
		joining = true;
	mutex_exit(&sc.lock);
	if (error != 0) {
		leave();
		return error;
	}
	for (i = 0; i < fc->fc_joining && error == 0; i++) {
		fc->fc_disk[i][sizeof(fc->fc_disk[i]) - 1] = '\0';
		error = disk_open(&offered[i], fc->fc_disk[i]);
		if (error == 0 && offered[i].size < flex_core_disk_size())
			error = EFBIG;
	}
	if (error == 0)
		error = ask(&j);
	disks_close(offered);		/* unless the array took them */
	mutex_enter(&sc.lock);
	joining = false;
	mutex_exit(&sc.lock);
	leave();
	return error;
}

static int
flex_break(struct flex_break *fb)
{
	struct flex_disk *d;
	int error;

	if (fb->fb_disk >= FLEX_DISKS)
		return EINVAL;
	if ((error = enter(fb->fb_name, sizeof(fb->fb_name), false)) != 0)
		return error;
	mutex_enter(&sc.lock);
	d = &sc.disk[fb->fb_disk];
	if (fb->fb_offset < 0)
		d->test_dead = true;
	else {
		d->test_offset = fb->fb_offset;
		d->test_bad = true;
	}
	mutex_exit(&sc.lock);
	leave();
	return 0;
}

static int
flex_rate(struct flex_rate *ft)
{
	int error;

	/* More than any disk does, and far from an overflow. */
	if (ft->ft_least > 1ULL << 40 || ft->ft_most > 1ULL << 40)
		return EINVAL;
	if ((error = enter(ft->ft_name, sizeof(ft->ft_name), false)) != 0)
		return error;
	mutex_enter(&sc.lock);
	sc.least.rate = ft->ft_least;
	sc.most.rate = ft->ft_most;
	sc.least.credit = sc.most.credit = 0;
	cv_signal(&sc.cv);
	mutex_exit(&sc.lock);
	leave();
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
	if (DISKUNIT(dev) != 0)
		return ENXIO;
	mutex_enter(&sc.lock);
	if (!sc.attached)
		error = ENXIO;
	else
		sc.opening++;
	mutex_exit(&sc.lock);
	if (error != 0)
		return error;
	error = dk_open(device_private(flex_device), dev, flags, fmt, l);
	leave();
	return error;
}

static int
flex_close(dev_t dev, int flags, int fmt, struct lwp *l)
{

	if (minor(dev) == FLEX_CONTROL)
		return 0;
	return dk_close(device_private(flex_device), dev, flags, fmt, l);
}

/* Also how a normal shutdown leaves the array clean. */
static int
flex_lastclose(device_t self)
{
	bool written;

	mutex_enter(&sc.lock);
	written = sc.written;
	mutex_exit(&sc.lock);
	return written ? flush(true) : 0;
}

static void
flex_strategy(struct buf *bp)
{

	dk_strategy(device_private(flex_device), bp);
}

static int
flex_diskstart(device_t self, struct buf *bp)
{

	/* The device is open, so the array stays attached. */
	mutex_enter(&sc.lock);
	bufq_put(sc.queue, bp);
	cv_signal(&sc.cv);
	mutex_exit(&sc.lock);
	return 0;
}

static int
flex_read(dev_t dev, struct uio *uio, int flags)
{

	if (minor(dev) == FLEX_CONTROL)
		return ENXIO;
	return physio(flex_strategy, NULL, dev, B_READ, minphys, uio);
}

static int
flex_write(dev_t dev, struct uio *uio, int flags)
{

	if (minor(dev) == FLEX_CONTROL)
		return ENXIO;
	return physio(flex_strategy, NULL, dev, B_WRITE, minphys, uio);
}

/* What the default label lacks, and disklabel(8) checks. */
static void
flex_label(device_t self, struct disklabel *lp)
{

	lp->d_bbsize = BBSIZE;
	lp->d_sbsize = SBLOCKSIZE;
}

static int
flex_size(dev_t dev)
{

	if (minor(dev) == FLEX_CONTROL || DISKUNIT(dev) != 0)
		return -1;
	return dk_size(device_private(flex_device), dev);
}

static int
flex_control(u_long cmd, void *data, int flags)
{

	if (!(flags & FWRITE))
		return EBADF;
	switch (cmd) {
	case FLEXIOC_ATTACH:
		return flex_attach(data);
	case FLEXIOC_DETACH:
		return flex_detach(data);
	case FLEXIOC_STATUS:
		return flex_status(data);
	case FLEXIOC_FAIL:
		return flex_fail(data);
	case FLEXIOC_REPLACE:
		return flex_replace(data);
	case FLEXIOC_RATE:
		return flex_rate(data);
	case FLEXIOC_CHANGE:
		return flex_change(data);
	case FLEXIOC_BREAK:
		return flex_break(data);
	default:
		return ENOTTY;
	}
}

static int
flex_ioctl(dev_t dev, u_long cmd, void *data, int flags, struct lwp *l)
{
	struct dk_softc *dksc = device_private(flex_device);

	if (minor(dev) == FLEX_CONTROL)
		return flex_control(cmd, data, flags);
	switch (cmd) {
	case DIOCGCACHE:
		*(int *)data = DKCACHE_READ | DKCACHE_WRITE;
		return 0;
	case DIOCCACHESYNC:
		return flush(false);
	}
	return dk_ioctl(dksc, dev, cmd, data, flags, l);
}

static const struct dkdriver flex_dkdriver = {
	.d_open = flex_open,
	.d_close = flex_close,
	.d_strategy = flex_strategy,
	.d_minphys = minphys,
	.d_diskstart = flex_diskstart,
	.d_lastclose = flex_lastclose,
	.d_label = flex_label
};

static const struct bdevsw flex_bdevsw = {
	.d_open = flex_open,
	.d_close = flex_close,
	.d_strategy = flex_strategy,
	.d_ioctl = flex_ioctl,
	.d_dump = nodump,
	.d_psize = flex_size,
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
 * The pseudo-device flex0
 */

extern struct cfdriver flex_cd;

static int
flex_match(device_t parent, cfdata_t match, void *aux)
{

	return 1;
}

static void
flex_attach_device(device_t parent, device_t self, void *aux)
{
	struct dk_softc *dksc = device_private(self);

	dk_init(dksc, self, DKTYPE_UNKNOWN);
	disk_init(&dksc->sc_dkdev, dksc->sc_xname, &flex_dkdriver);
	(void)pmf_device_register(self, NULL, NULL);
}

static int
flex_detach_device(device_t self, int flags)
{
	struct dk_softc *dksc = device_private(self);

	pmf_device_deregister(self);
	disk_destroy(&dksc->sc_dkdev);
	return 0;
}

CFDRIVER_DECL(flex, DV_DISK, NULL);
CFATTACH_DECL_NEW(flex, sizeof(struct dk_softc), flex_match,
    flex_attach_device, flex_detach_device, NULL);

static struct cfdata flex_cfdata = {
	.cf_name = "flex",
	.cf_atname = "flex",
	.cf_unit = 0,
	.cf_fstate = FSTATE_STAR
};

/*
 * Module
 */

static int
flex_init(void)
{
	devmajor_t block = FLEX_MAJOR, raw = FLEX_MAJOR;
	int error;

	mutex_init(&sc.lock, MUTEX_DEFAULT, IPL_BIO);
	cv_init(&sc.cv, "flexraid");
	cv_init(&sc.answered, "flexjob");
	STAILQ_INIT(&sc.jobs);
	mutex_init(&started.lock, MUTEX_DEFAULT, IPL_BIO);
	cv_init(&started.cv, "flexio");
	bufq_alloc(&sc.queue, "fcfs", 0);
	if ((error = config_cfdriver_attach(&flex_cd)) != 0)
		goto fail;
	if ((error = config_cfattach_attach("flex", &flex_ca)) != 0)
		goto fail_driver;
	flex_device = config_attach_pseudo(&flex_cfdata);
	if (flex_device == NULL) {
		error = ENXIO;
		goto fail_attach;
	}
	error = devsw_attach(FLEX_DEVICE, &flex_bdevsw, &block, &flex_cdevsw,
	    &raw);
	if (error == 0)
		return 0;
	(void)config_detach(flex_device, DETACH_QUIET);
fail_attach:
	(void)config_cfattach_detach("flex", &flex_ca);
fail_driver:
	(void)config_cfdriver_detach(&flex_cd);
fail:
	bufq_free(sc.queue);
	cv_destroy(&sc.cv);
	cv_destroy(&sc.answered);
	cv_destroy(&started.cv);
	mutex_destroy(&started.lock);
	mutex_destroy(&sc.lock);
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
	(void)config_detach(flex_device, DETACH_QUIET);
	(void)config_cfattach_detach("flex", &flex_ca);
	(void)config_cfdriver_detach(&flex_cd);
	bufq_free(sc.queue);
	cv_destroy(&sc.cv);
	cv_destroy(&sc.answered);
	cv_destroy(&started.cv);
	mutex_destroy(&started.lock);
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
