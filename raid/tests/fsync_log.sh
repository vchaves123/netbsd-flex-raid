# Shows that an FFS with a log loses a new small file after fsync(2), on a
# plain vnd(4) disk: no RAID, no pud. Run as root from raid/; uses vnd2, vnd3.
PATH=/sbin:/usr/sbin:$PATH
here=$(pwd)
W=$(mktemp -d /tmp/fsynclog.XXXXXX) || exit 1
cleanup() {
	cd /
	umount "$W/a" 2>/dev/null
	umount "$W/b" 2>/dev/null
	[ -n "$a" ] && vnconfig -u vnd2
	[ -n "$b" ] && vnconfig -u vnd3
	mount | grep -q "$W" || rm -rf "$W"
}
a= b=
trap cleanup EXIT
cd "$W" && mkdir a b && cc -O2 -o durable "$here/tests/durable.c" || exit 1

try() {					# try NAME [VARIABLE=VALUE]
	dd if=/dev/zero of=disk bs=1m count=32 2>/dev/null
	newfs -O 2 -F -s 32m disk > /dev/null || exit 1
	vnconfig vnd2 disk || exit 1
	a=yes
	mount -t ffs -o log /dev/vnd2d a || exit 1
	env LAST=3 $2 ./durable write a note || exit 1
	cp disk copy			# the disk, had the power failed now
	umount a && vnconfig -u vnd2 && a=
	vnconfig vnd3 copy || exit 1
	b=yes
	fsck_ffs -f -y /dev/rvnd3d > fsck.out 2>&1 || cat fsck.out
	mount -r -t ffs /dev/vnd3d b || exit 1
	echo "$1: $(./durable check b note 2>/dev/null)"
	umount b && vnconfig -u vnd3 && b=
}
try "fsync(2)" PLAIN_FSYNC=1
try "fsync_range(2) with a length" PLAIN_FSYNC=0
