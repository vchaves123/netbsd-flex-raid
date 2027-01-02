# Power loss with an FFS mounted on the array. Run as root from raid/, with
# the corrected pud module loaded:
#	sh tests/powerloss.sh [cuts per scenario]
# LOGS=no or LOGS=yes tests only an FFS without or with a log.
# The server saves copies of the disks as a power loss would leave them. Each
# copy is then used as an array of its own: everything that the file system
# had reported as safe must be there. The running kernel sees no error.
PATH=/sbin:/usr/sbin:$PATH
here=$(pwd)
LIMIT=${1:-12}
. "$here/tests/lib.sh"
M=$WORK/mnt
mkdir "$M"
server=
writer=
cleanup() {
	cd /
	[ -n "$writer" ] && kill "$writer" 2>/dev/null && wait "$writer"
	umount "$M" 2>/dev/null
	if mount | grep -q "$M"; then
		echo "still mounted: $M; leaving the server running"
		return
	fi
	[ -n "$server" ] && kill "$server" 2>/dev/null && wait "$server"
	rm -rf "$WORK"
}
trap cleanup EXIT
cc -Wall -Werror -O2 -o "$WORK/durable" "$here/tests/durable.c" || exit 1

serve() {
	"$RAID" serve data "$@" > log 2>&1 &
	server=$!
	for try in $(seq 1 100); do
		grep -q Serving log && return
		kill -0 $server 2>/dev/null || break
		sleep 0.1
	done
	echo "the server did not start: $(cat log)"
	# for a later look; the disks here are small
	[ -n "$KEEP" ] && cp -R . "$KEEP"
	exit 1
}
stop() {
	ok stop data
	wait "$server"
	server=
}
run() {
	what=$1
	shift
	CHECKS=$((CHECKS + 1))
	timeout 120 "$@" > out 2>&1 || {
		fail "$what: $(tail -5 out)"
		return 1
	}
}
# check_cut: the disks in the current directory, after a power loss
check_cut() {
	serve
	good=yes
	run "$1: fsck" fsck_ffs -f -y /dev/rflex-data || good=no
	if [ "$LOG" = yes ]; then
		CHECKS=$((CHECKS + 1))
		grep -q "UNEXPECTED\|MISSING\|BAD \|DUP" out && {
			fail "$1: fsck: $(head -20 out)"
			good=no
		}
	fi
	run "$1: second fsck" fsck_ffs -f -n /dev/rflex-data || good=no
	# a broken file system could crash the kernel
	if [ $good = yes ] && run "$1: mount" mount -r -t ffs \
	    /dev/flex-data "$M"; then
		run "$1: files" "$WORK/durable" check "$M" note || good=no
		umount "$M"
	fi
	for try in $(seq 1 600); do
		"$RAID" status data > out 2>&1
		grep -Eq 'State: +(ok|DEGRADED)' out && break
		sleep 0.1
	done
	stop
	ok check data --parity
	has ' 0 bad'
	[ $good = yes ] || lost=$((lost + 1))
}
# scenario NAME COMMAND...: write files, run the raid command meanwhile, and
# check every power loss
scenario() {
	name=$1
	shift
	echo "    $name..."
	OPTIONS=
	[ "$LOG" = yes ] && OPTIONS="-o log"
	serve
	run newfs newfs -O 2 /dev/rflex-data
	stop
	mkdir cuts
	serve --cuts cuts --cut-every "$EVERY"
	# never write to the directory below when this fails
	run mount mount -t ffs $OPTIONS /dev/flex-data "$M" || exit 1
	"$WORK/durable" write "$M" cuts/note > writer.log 2>&1 &
	writer=$!
	for try in $(seq 1 300); do
		[ -s cuts/note ] && break
		sleep 0.1
	done
	# skip those from before the first safe file, and one being saved now
	first=$(($(ls cuts | grep -c cut) + 2))
	[ $# -eq 0 ] || ok "$@"
	for try in $(seq 1 600); do
		[ -e "cuts/cut$((first + LIMIT))" ] && break
		kill -0 $writer 2>/dev/null || break
		sleep 0.1
	done
	kill -0 $writer 2>/dev/null || fail "writer: $(cat writer.log)"
	kill $writer
	wait $writer
	writer=
	run umount umount "$M"
	stop
	top=$(pwd)
	cuts=0
	at=$first
	lost=0
	busy=0
	while [ $cuts -lt "$LIMIT" ] && [ -e "cuts/cut$((at + 1))" ]; do
		cuts=$((cuts + 1))
		cd "cuts/cut$at" || exit 1
		"$RAID" status data > out 2>&1
		when=settled
		grep -Eq 'State: +(ok|DEGRADED)' out || {
			busy=$((busy + 1))
			when="during the change"
		}
		check_cut "$name, cut $cuts ($when)"
		cd "$top" && rm -rf "cuts/cut$at"
		at=$((at + 1))
	done
	[ $cuts -gt 3 ] || fail "$name: only $cuts power losses"
	echo "    $name: $cuts power losses ($busy during a change), $lost bad"
}
# degraded: a RAID 5 that already lacks a disk, without a spare
degraded() {
	start degraded
	disks 6 13312
	ok create data --type raid5 --spares 0 --journal $JOURNAL \
	    $(names 0 5) --yes
	ok resize data --size 24M --yes
	ok fail data disk2.img --yes
}
new() {					# new NAME TYPE
	start "$1"
	disks 9 13312			# 13 MiB each
	ok create data --type "$2" --spares 1 --journal $JOURNAL \
	    $(names 0 6) --yes
	ok resize data --size "${3:-12M}" --yes
}

# MEASURE=1: only count what known weaknesses lose. Losses are expected, unless
# there is a journal: JOURNAL=2M.
if [ -n "$MEASURE" ]; then
	JOURNAL=${JOURNAL:-0}
	export OLD PLAIN_FSYNC
	LOG=yes
	EVERY=20
	OLD=50
	new rebuild5 raid5 24M;	scenario "RAID 5 rebuilding" fail data disk3.img --yes
	new rebuild6 raid6 24M;	scenario "RAID 6 rebuilding" fail data disk3.img --yes
	degraded
	scenario "RAID 5 without a disk or spare"
	OLD=0
	EVERY=60
	LIMIT=12
	PLAIN_FSYNC=1
	new fsynclog raid5;	scenario "FFS with a log, plain fsync"
	LOG=no
	new fsync raid5;	scenario "FFS without a log, plain fsync"
	exit
fi

JOURNAL=${JOURNAL:-2M}
for LOG in ${LOGS:-no yes}; do
	echo "--- FFS with a log: $LOG"
	EVERY=300
	new idle raid5;		scenario "plain use"
	EVERY=60
	new add raid5;		scenario "adding disks" add data disk7.img disk8.img --yes
	new remove raid5;	scenario "removing a disk" remove data disk2.img --yes
	new replace raid5;	scenario "replacing a disk" replace data disk1.img disk7.img --yes
	new convert raid5;	scenario "converting" convert data --type raid6 --yes
	new mirror mirror;	scenario "mirror, removing" remove data disk4.img --yes
	new fail raid6;		scenario "RAID 6 rebuilding" fail data disk3.img --yes
	# the case that loses data without a journal: many more power losses
	EVERY=20
	LIMIT=$((LIMIT * 4))
	OLD=50
	export OLD
	degraded;		scenario "RAID 5 without a disk or spare"
	LIMIT=$((LIMIT / 4))
	OLD=0
done
echo "$CHECKS checks, $FAILURES failures"
[ $FAILURES -eq 0 ]
