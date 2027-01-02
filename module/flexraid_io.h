/* Requests to the flexraid module, on the control device. */
#ifndef FLEXRAID_IO_H
#define FLEXRAID_IO_H

#include <sys/ioccom.h>

#define FLEX_MAJOR	145	/* 144 to 159 are for local use */
#define FLEX_DEVICE	"flexvol"	/* "flexraid" is what raid serve uses */
#define FLEX_VOLUME	0	/* minor numbers */
#define FLEX_CONTROL	1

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

#define FLEXIOC_ATTACH	_IOWR('x', 1, struct flex_attach)
#define FLEXIOC_DETACH	_IOW('x', 2, struct flex_detach)

#endif
