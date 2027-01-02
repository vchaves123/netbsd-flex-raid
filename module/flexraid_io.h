/* Requests to the flexraid module, on the control device. */
#ifndef FLEXRAID_IO_H
#define FLEXRAID_IO_H

#include <sys/ioccom.h>

#define FLEX_MAJOR	146	/* 144 to 159 are for local use */
#define FLEX_DEVICE	"flex"	/* "flexraid" is what raid serve uses */
#define FLEX_UNIT	"flex0"	/* the disk, for dkctl, gpt and iostat */
#define FLEX_CONTROL	65536	/* minor number, beyond those of disks */

#define FLEX_DISKS	38	/* Max_Slots in raid.ads */

/* Why an array was refused. Must match Raid.Assembly.Outcome. */
enum flex_result {
	FLEX_OK, FLEX_NOT_FOUND, FLEX_TWO_ARRAYS, FLEX_SPLIT, FLEX_COPY,
	FLEX_LOST_DATA, FLEX_UNSAFE, FLEX_CANNOT_OPEN
};

struct flex_attach {
	uint32_t	fa_count;			/* in */
	uint32_t	fa_result;			/* out */
	uint32_t	fa_which;	/* out: disk that cannot be opened */
	uint32_t	fa_missing;	/* out: disks not found */
	uint64_t	fa_bytes;	/* out: size of the volume */
	char		fa_name[40];	/* out */
	char		fa_disk[FLEX_DISKS][32];	/* in: block devices */
};

struct flex_detach {
	char		fd_name[40];
};

/* The array as it is now. Any pointer may be NULL. */
struct flex_status {
	char		fs_name[40];			/* out */
	uint32_t	fs_broken;	/* out: too many disks failed */
	uint32_t	fs_open;	/* out: the volume is in use */
	uint32_t	fs_length;	/* in: room in fs_tables; out: used */
	uint32_t	fs_work;	/* out: see flex_core_work */
	uint64_t	fs_least;	/* out: background work, bytes/s */
	uint64_t	fs_most;	/* of each disk; most 0: no limit */
	void		*fs_tables;	/* out: as on the disks */
	char		fs_disk[FLEX_DISKS][32];	/* out: block devices */
};

struct flex_fail {
	char		ff_name[40];
	uint32_t	ff_disk;		/* number in the array */
};

struct flex_replace {
	char		fr_name[40];
	uint32_t	fr_old;			/* number in the array */
	char		fr_disk[32];		/* block device */
	uint64_t	fr_uid;			/* its new identity */
};

/* A new shape for the array, all at once. */
struct flex_change {
	/* flexraid_core.adb knows this part. */
	uint64_t	fc_uid[FLEX_DISKS];	/* of the disks that join */
	int32_t		fc_leaving[FLEX_DISKS];	/* by disk number; 0 or 1 */
	int32_t		fc_kind;		/* Raid_Kind in raid.ads */
	int32_t		fc_spares;
	int32_t		fc_cap;			/* largest width */
	int32_t		fc_slices;		/* size of the volume */
	int32_t		fc_shrink;	/* smaller: the volume must be closed */
	int32_t		fc_joining;		/* how many */

	char		fc_name[40];
	char		fc_disk[FLEX_DISKS][32];	/* block devices */
};

struct flex_rate {
	char		ft_name[40];
	uint64_t	ft_least;
	uint64_t	ft_most;
};

#define FLEXIOC_STATUS	_IOWR('x', 3, struct flex_status)
#define FLEXIOC_FAIL	_IOW('x', 4, struct flex_fail)
#define FLEXIOC_REPLACE	_IOW('x', 5, struct flex_replace)
#define FLEXIOC_RATE	_IOW('x', 6, struct flex_rate)

/*
 * For tests: from now on all requests to a disk fail, or reads of one sector
 * until it is written.
 */
struct flex_break {
	char		fb_name[40];
	uint32_t	fb_disk;		/* number in the array */
	int64_t		fb_offset;		/* -1: the whole disk */
};

#define FLEXIOC_BREAK	_IOW('x', 7, struct flex_break)

#define FLEXIOC_CHANGE	_IOW('x', 8, struct flex_change)

#define FLEXIOC_ATTACH	_IOWR('x', 1, struct flex_attach)
#define FLEXIOC_DETACH	_IOW('x', 2, struct flex_detach)

#endif
