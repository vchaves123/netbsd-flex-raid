# Use an array as a disk, with an FFS on it, while disks fail and the array
# changes. Run as root from raid/, with the corrected pud module loaded:
#	sh tests/serve.sh
# Not part of "make test": a bug can hang or crash the kernel.
PATH=/sbin:/usr/sbin:$PATH
here=$(pwd)
. "$here/tests/lib.sh"
M=$WORK/mnt
mkdir "$M"
server=
cleanup() {
	cd /
	umount "$M" 2>/dev/null
	if mount | grep -q "$M"; then
		echo "still mounted: $M; leaving the server running"
		return
	fi
	[ -n "$server" ] && kill "$server" 2>/dev/null && wait "$server"
	rm -rf "$WORK"
}
trap cleanup EXIT

serve() {
	"$RAID" serve data > log 2>&1 &
	server=$!
	for try in 1 2 3 4 5 6 7 8 9 10; do
		grep -q Serving log && return
		sleep 1
	done
	echo "the server did not start: $(cat log)"
	exit 1
}
run() {					# run NAME COMMAND...
	name=$1
	shift
	CHECKS=$((CHECKS + 1))
	timeout 120 "$@" > out 2>&1 || fail "$name: $(tail -3 out)"
}
denied() {				# denied PATTERN COMMAND...
	CHECKS=$((CHECKS + 1))
	pattern=$1
	shift
	"$RAID" "$@" > out 2>&1 && fail "raid $* was accepted"
	grep -q -- "$pattern" out || fail "raid $*: no '$pattern': $(cat out)"
}
settled() {				# wait for background work to end
	for try in $(seq 1 120); do
		"$RAID" status data > out 2>&1
		grep -Eq "State: +($1)" out && return
		sleep 1
	done
	fail "work did not end: $(grep State out)"
}
copy() {				# copy N: write a set of files
	mkdir "$M/set$1" && cp "$SOURCE"/*.h "$M/set$1/" && sync
}
compare() {				# every set is still right
	for set in "$M"/set*; do
		for f in "$SOURCE"/*.h; do
			CHECKS=$((CHECKS + 1))
			cmp -s "$f" "$set/${f##*/}" || {
				fail "$set/${f##*/} differs"
				return
			}
		done
	done
}
remount() {				# drop the cache, check, mount again
	run umount umount "$M"
	run fsck fsck_ffs -f -n /dev/rflex-data
	CHECKS=$((CHECKS + 1))
	grep -q "UNEXPECTED\|INCONSISTENCY\|BAD" out && fail "fsck: $(cat out)"
	ok check data
	run mount mount -t ffs /dev/flex-data "$M"
	compare
}
SOURCE=/usr/include

start "format and mount"
disks 12 33792				# 32 pieces of 1 MiB
ok create data --type raid6 --spares 1 $(names 0 7) --yes
serve
run newfs newfs -O 2 /dev/rflex-data
run mount mount -t ffs /dev/flex-data "$M"
copy 1
compare
remount
ok status data
has 'Device: +/dev/flex-data, in use'
denied 'in use' stop data
"$RAID" status data | head -1 > /dev/null	# a client that goes away
ok status data
denied 'destroy the file system' write data --all
denied 'use --yes' add data disk8.img
denied 'already being served' serve data
denied 'in use by another' wipe disk0.img --yes
denied 'do not work' resume data --steps 1
denied 'too small\|cannot open' add data nope.img --yes
kill "$server"
sleep 2
CHECKS=$((CHECKS + 1))
kill -0 "$server" 2>/dev/null || fail "the server stopped with a mounted disk"

echo "    disks fail while files are copied"
copy 2 & writer=$!
ok fail data disk3.img
kill_disk 3
ok fail data disk5.img
kill_disk 5
wait $writer
settled 'ok|DEGRADED'
compare
remount
copy 3 & writer=$!
ok replace data disk3.img disk8.img --yes
ok replace data disk5.img disk9.img --yes
wait $writer
settled ok
remount
ok status data
has 'survives 2 more'

echo "    the array grows while files are copied"
before=$(df -k "$M" | awk 'END { print $2 }')
copy 4 & writer=$!
ok add data disk10.img disk11.img --yes
wait $writer
settled ok
remount
has_size=$("$RAID" status data | awk '/^Capacity/ { print $2 }')
run umount umount "$M"
run "grow the file system" resize_ffs -y /dev/rflex-data
run mount mount -t ffs /dev/flex-data "$M"
compare
after=$(df -k "$M" | awk 'END { print $2 }')
CHECKS=$((CHECKS + 1))
[ "$after" -gt "$before" ] || fail "file system: $before to $after KiB"
echo "    file system: $before KiB to $after KiB, volume $has_size MiB"

echo "    the array is converted while files are copied"
copy 5 & writer=$!
ok convert data --type raid5 --yes
wait $writer
settled ok
remount
ok status data
has 'Type: +RAID 5'

echo "    stop and serve again"
run umount umount "$M"
ok stop data
wait "$server"
CHECKS=$((CHECKS + 1))
[ ! -e /dev/flex-data ] && [ ! -e /dev/rflex-data ] || fail "nodes left"
ok check data --parity
has ' 0 bad'
serve
run mount mount -t ffs /dev/flex-data "$M"
compare
remount

echo "    shrink: first the file system, then the array"
# resize_ffs can only shrink the older format, FFSv1
run umount umount "$M"
run newfs newfs -O 1 /dev/rflex-data
run mount mount -t ffs /dev/flex-data "$M"
copy 1
copy 2
compare
denied 'unmount it first' resize data --size 60M --yes
run umount umount "$M"
run "shrink the file system" resize_ffs -y -s $((60 * 2048)) /dev/rflex-data
run fsck fsck_ffs -f -y /dev/rflex-data
ok resize data --size 60M --yes
settled ok
run mount mount -t ffs /dev/flex-data "$M"
compare
remount
echo "    volume now: $("$RAID" status data | awk '/^Capacity/ { print $2, $3 }')"
echo "    file system now: $(df -k "$M" | awk 'END { print $2 }') KiB"

echo "    and grow again"
ok resize data --size 100M --yes
settled ok
run umount umount "$M"
run "grow the file system" resize_ffs -y /dev/rflex-data
run fsck fsck_ffs -f -y /dev/rflex-data
run mount mount -t ffs /dev/flex-data "$M"
compare
remount
echo "    file system now: $(df -k "$M" | awk 'END { print $2 }') KiB"

run umount umount "$M"
ok stop data
wait "$server"
server=

echo "$CHECKS checks, $FAILURES failures"
[ $FAILURES -eq 0 ]
