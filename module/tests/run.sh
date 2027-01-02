# The module with real disks. ERASES THE DISKS GIVEN. Run as root from raid/,
# after make here and in module/, with flexraid not loaded:
#	sh ../module/tests/run.sh sd1 sd2 sd3 sd4 sd5 sd6 sd7 sd8
PATH=/sbin:/usr/sbin:$PATH
[ $# -ge 8 ] || { echo "usage: sh run.sh DISK... (8 disks)"; exit 2; }
here=$(pwd)
KMOD=$here/../module/flexraid.kmod
SOURCE=/usr/include/sys
. "$here/tests/lib.sh"
ALL="$*"
A=$1 B=$2 C=$3 D=$4 E=$5 F=$6 G=$7 H=$8
M=$WORK/mnt
mkdir "$M"
cleanup() {
	cd /
	umount "$M" 2>/dev/null
	if mount | grep -q "$M"; then
		echo "still mounted: $M"
		return
	fi
	"$RAID" detach t > /dev/null 2>&1
	modunload flexraid 2>/dev/null
	rm -rf "$WORK"
}
trap cleanup EXIT

run() {					# run COMMAND...
	CHECKS=$((CHECKS + 1))
	timeout 300 "$@" > out 2>&1 || fail "$*: $(tail -3 out)"
}
refuse() {				# refuse PATTERN COMMAND...
	CHECKS=$((CHECKS + 1))
	pattern=$1
	shift
	timeout 300 "$@" > out 2>&1 < /dev/null && fail "$* was accepted"
	grep -q -- "$pattern" out || fail "$*: no '$pattern': $(cat out)"
}
same() {				# same WHAT WANTED FOUND
	CHECKS=$((CHECKS + 1))
	[ -n "$2" ] && [ "$2" = "$3" ] || fail "$1 differs"
}
free() {
	for d in $ALL; do
		"$RAID" wipe $d --yes > out 2>&1 || { cat out; exit 1; }
	done
}
volume() {				# checksum of the whole volume
	dd if=/dev/rflex-t bs=${1:-1m} 2>/dev/null | cksum -a sha256
}
volume_bytes() {
	dd if=/dev/rflex-t bs=1m 2>/dev/null | wc -c
}
ends() {				# ends save|load|clear DISK [FILE]
	last=$(($(sectors $2) / 128 - 8))
	case $1 in
	save)	dd if=/dev/r$2d of=$3.head bs=64k count=8
		dd if=/dev/r$2d of=$3.tail bs=64k skip=$last count=8 ;;
	load)	dd if=$3.head of=/dev/r$2d bs=64k
		dd if=$3.tail of=/dev/r$2d bs=64k seek=$last ;;
	clear)	dd if=/dev/zero of=/dev/r$2d bs=64k count=8
		dd if=/dev/zero of=/dev/r$2d bs=64k seek=$last count=8 ;;
	esac 2>/dev/null
}
files() {				# the files on the array are right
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
copy() {				# copy N: write a set of files
	run mkdir "$M/set$1"
	run cp "$SOURCE"/*.h "$M/set$1/"
}
intact() {				# parity is right, no mark is left
	run "$RAID" check t --parity
	has '^Parity: +[0-9]+ stripes ok, 0 bad'
}
attach() {
	run "$RAID" attach t
}
detach() {
	run "$RAID" detach t
}
settle() {				# wait for the background work
	CHECKS=$((CHECKS + 1))
	tries=0
	while "$RAID" status t > out 2>&1 &&
	    grep -q '^State:.*\(BUILDING\|ORGANIZING\|PLACING\|CHECKING\)' out; do
		tries=$((tries + 1))
		[ $tries -gt 240 ] && { fail "the work never ends"; return; }
		sleep 0.5
	done
}
state() {				# state PATTERN
	run "$RAID" status t
	has "^State: +$1"
}
create() {				# create TYPE SPARES SIZE DISK...
	free
	type=$1 spares=$2 size=$3
	shift 3
	run "$RAID" create t --type $type --spares $spares --piece 16M \
	    --size $size "$@" --yes
}

cc -O2 -Wall -o "$WORK/stress" "$here/../module/tests/stress.c" &&
cc -O2 -Wall -o "$WORK/break" "$here/../module/tests/break.c" || exit 1

start "without an array"
free
refuse 'loaded\|configured' "$RAID" detach t
for i in 1 2 3; do
	run modload "$KMOD"
	run modunload flexraid
done
run modload "$KMOD"
refuse 'not attached' "$RAID" detach t
refuse 'no array named' "$RAID" attach t

start "files"
create raid5 0 200M $A $B $C $D
attach
echo "    $(cat out)"
run newfs -I -O 2 /dev/rflex-t
for options in "" "-o log"; do
	run mount -t ffs $options /dev/flex-t "$M"
	copy 1
	refuse 'in use' "$RAID" detach t
	refuse 'busy' modunload flexraid
	refuse 'already has' "$RAID" attach t
	run umount "$M"
	run fsck_ffs -f -n /dev/rflex-t
	CHECKS=$((CHECKS + 1))
	grep -q "UNEXPECTED\|INCONSISTENCY\|BAD" out && fail "fsck: $(cat out)"
	detach				# nothing stays in the cache
	attach
	run mount -t ffs /dev/flex-t "$M"
	files
	run rm -r "$M/set1"
	run umount "$M"
done
run mount -t ffs /dev/flex-t "$M"
copy 2
run umount "$M"
want=$(volume)
same "volume, odd requests" "$want" "$(volume 50688)"
detach
refuse 'not attached' "$RAID" detach t
intact
for i in 1 2 3 4 5; do
	attach
	detach
done

start "a disk is missing"
ends save $B b
ends clear $B
attach
has 'without 1 of its disks'
same "volume without a disk" "$want" "$(volume)"
detach
ends load $B b				# nothing was written: still good
attach
has 'is ready\.$'
detach
ends clear $B
attach
run mount -t ffs /dev/flex-t "$M"
files
copy 3
run umount "$M"
detach
ends load $B b				# now it is late
attach
has 'without 1 of its disks'
run mount -t ffs -r /dev/flex-t "$M"
files
run umount "$M"
detach
ends save $C c
ends clear $C
refuse 'missing' "$RAID" attach t
ends load $C c
ends clear $B
run "$RAID" replace t 1 $E --yes	# the rebuilt disk is right as well
intact

start "a disk disappears while it is being replaced"
for lost in "$B" "$E" "$B $E"; do
	create raid6 0 200M $A $B $C $D
	attach
	run "$WORK/stress" /dev/rflex-t 7 500
	want=$(volume)
	detach
	run "$RAID" replace t $B $E --yes --steps 3
	for d in $lost; do ends clear $d; done
	attach
	same "volume without $lost" "$want" "$(volume)"
	run "$WORK/stress" /dev/rflex-t 8 300
	detach
	intact
done

start "a new array reads as zeros"
# the disks are full of what the arrays above left there
for type in raid6 mirror; do
	create $type 1 200M $A $B $C $D $E
	attach
	zeros=$(dd if=/dev/zero bs=1m \
	    count=$(($(volume_bytes) / 1048576)) 2>/dev/null | cksum -a sha256)
	same "a new volume" "$zeros" "$(volume)"
	# the first write to a stripe makes the rest of it zeros
	dd if=/dev/urandom of=/dev/rflex-t bs=4k seek=777 count=1 2>/dev/null
	same "before the block" \
	    "$(dd if=/dev/zero bs=4k count=777 2>/dev/null | cksum)" \
	    "$(dd if=/dev/rflex-t bs=4k count=777 2>/dev/null | cksum)"
	same "after the block" \
	    "$(dd if=/dev/zero bs=4k count=2000 2>/dev/null | cksum)" \
	    "$(dd if=/dev/rflex-t bs=4k skip=778 count=2000 2>/dev/null | cksum)"
	want=$(volume)
	detach
	attach
	same "attached again" "$want" "$(volume)"
	detach
	intact
done

start "an ordinary disk"
create raid5 0 200M $A $B $C $D
attach
run gpt create flex0
run gpt add -t ffs -l flextest flex0
wedge() {
	dkctl flex0 listwedges | sed -n 's/^\(dk[0-9]*\): flextest.*/\1/p'
}
detach
attach					# it finds the partition by itself
same "a partition" "1" "$(wedge | wc -l | tr -d ' ')"
run newfs -O 2 /dev/r$(wedge)
run mount -t ffs NAME=flextest "$M"
copy 1
refuse 'in use' "$RAID" detach t
files
run umount "$M"
run fsck_ffs -f -n /dev/r$(wedge)
run iostat -x flex0
has '^flex0 '
run dkctl flex0 getcache
run dkctl flex0 synccache
run dkctl flex0 strategy
run disklabel flex0
run gpt destroy flex0
detach

start "disks fail in use"
busy() {				# busy SEED REQUESTS: in the background
	"$WORK/stress" /dev/rflex-t $1 $2 > stress.out 2>&1 &
	writer=$!
}
idle() {
	CHECKS=$((CHECKS + 1))
	wait $writer || fail "the writer: $(cat stress.out)"
}
for type in "raid5 1" "raid6 1" "mirror 1"; do
	echo "    $type"
	create $type 200M $A $B $C $D $E
	attach
	run dd if=/dev/urandom of=/dev/rflex-t bs=1m count=190
	# a spare takes over
	busy 21 800
	run "$WORK/break" t 1
	idle
	settle
	state ok
	has '^1 +FAILED'
	want=$(volume)
	# the next one leaves no spare space: another takes its place at once
	busy 22 800
	run "$RAID" fail t $C --yes
	idle
	want=$(volume)
	busy 23 800
	run "$RAID" replace t $C $F --yes
	idle
	want=$(volume)
	settle
	run "$RAID" replace t 1 $G --yes
	settle
	state ok
	same "volume, two disks replaced" "$want" "$(volume)"
	# one that still works, and then the new one dies
	run "$RAID" wipe $B --yes
	busy 24 800
	run "$RAID" replace t $D $B --yes
	idle
	settle
	state ok
	# sectors that cannot be read are written again
	want=$(volume)
	for n in 300 301 420 500; do
		run "$WORK/break" t $((n % 5)) $((n * 65536 + 1024))
	done
	same "volume with bad sectors" "$want" "$(volume)"
	run "$RAID" status t
	CHECKS=$((CHECKS + 1))
	grep -q FAILED out && fail "a bad sector cost a disk"
	detach
	attach
	same "attached again" "$want" "$(volume)"
	detach
	intact
done

start "too many disks fail"
create raid5 0 200M $A $B $C $D
attach
run dd if=/dev/urandom of=/dev/rflex-t bs=1m count=100
want=$(volume)
run "$RAID" fail t $A --yes
refuse 'does not survive' "$RAID" fail t $B --yes
same "degraded" "$want" "$(volume)"
run "$WORK/break" t 2
CHECKS=$((CHECKS + 1))
timeout 60 dd if=/dev/zero of=/dev/rflex-t bs=64k count=10 oseek=100 \
    > out 2>&1 && fail "a write without enough disks was accepted"
state FAILED
detach
# the disk was only out of reach: nothing is lost
attach
same "back again" "$(echo "$want")" "$(volume)"
detach

start "speed of the background work"
create raid5 1 1G $A $B $C $D $E
attach
run dd if=/dev/zero of=/dev/rflex-t bs=1m count=1000
run "$RAID" rate t --max 20
run "$RAID" fail t $A --yes
sleep 3
state 'REBUILDING'			# 350 MB would take a second or two
run "$RAID" rate t --min 50 --max 0
settle
state ok
detach
intact

start "stopped in the middle of a copy"
create raid5 1 1G $A $B $C $D $E
attach
run dd if=/dev/urandom of=/dev/rflex-t bs=1m count=1000
want=$(volume)
run "$RAID" rate t --max 20
run "$RAID" fail t $A --yes
for i in 1 2 3; do
	sleep 2
	detach
	attach
	run "$RAID" rate t --max 20
done
same "volume, half rebuilt" "$want" "$(volume)"
run "$RAID" rate t --max 0
settle
state ok
same "volume, rebuilt" "$want" "$(volume)"
detach
intact

start "changes with a file system in use"
churn() {				# write files until told to stop
	while [ ! -f "$WORK/stop" ]; do
		rm -rf "$M/churn"
		mkdir "$M/churn" && cp "$SOURCE"/*.h "$M/churn/" || break
	done > churn.out 2>&1
}
change() {				# change WHAT...: a command, to its end
	run "$RAID" "$@" --yes
	settle
	state ok
	files
}
create raid5 0 400M $A $B $C
attach
run newfs -I -O 2 /dev/rflex-t
run mount -t ffs -o log /dev/flex-t "$M"
copy 1
rm -f "$WORK/stop"
churn &
writer=$!
change add t $D $E --spares 1
has '^Width: +4'
change convert t --type raid6
has '^Type: +RAID 6'
change add t $F $G
change set t --max-width 5
has '^Width: +5'
change remove t $A
CHECKS=$((CHECKS + 1))
grep -q "^0 " out && fail "$A is still there"
refuse 'in use' "$RAID" wipe $B --yes
change convert t --type mirror
change convert t --type raid5
change resize t --size 600M
has '^Capacity: +608 MiB'
refuse 'in use' "$RAID" resize t --size 500M --yes
# a disk dies in the middle of a change
run "$RAID" rate t --max 20
run "$RAID" convert t --type raid6 --yes
refuse 'in progress' "$RAID" set t --max-width 4 --yes
sleep 1
run "$WORK/break" t 3
run "$RAID" rate t --max 0
settle
state ok
files
refuse 'replace it first' "$RAID" convert t --type raid5 --yes
run "$RAID" wipe $A --yes
change replace t 3 $A
# the array goes away in the middle of a change
touch "$WORK/stop"
wait $writer
rm "$WORK/stop"
run umount "$M"
want=$(volume)
run "$RAID" rate t --max 20
run "$RAID" convert t --type raid5 --yes
for i in 1 2 3; do
	sleep 1
	detach
	attach
	run "$RAID" rate t --max 20
done
same "volume, half converted" "$want" "$(volume)"
run "$RAID" rate t --max 0
settle
state ok
same "volume, converted" "$want" "$(volume)"
run fsck_ffs -f -n /dev/rflex-t
CHECKS=$((CHECKS + 1))
grep -q "UNEXPECTED\|INCONSISTENCY\|BAD" out && fail "fsck: $(cat out)"
# smaller again, and the system sees it
run "$RAID" resize t --size 400M --yes
same "a smaller volume" "$((400 * 1048576))" "$(volume_bytes)"
detach
intact

start "random writes"
seed=1
random() {				# random REQUESTS
	attach
	run "$WORK/stress" /dev/rflex-t $seed $1
	want=$(volume)
	detach
	attach
	same "volume after attaching again" "$want" "$(volume)"
	settle
	detach
	seed=$((seed + 1))
}
for type in "raid5 0" "raid6 0" "mirror 0"; do
	create $type 80M $A $B $C $D $E $F
	random 3000
	intact
	ends clear $C
	random 1500
	if [ "$type" = "raid6 0" ]; then
		ends clear $F
		random 1500
	fi
done

start "stopped in the middle of writes"
create raid5 0 80M $A $B $C $D
attach
run dd if=/dev/urandom of=/dev/rflex-t bs=64k count=100
want=$(volume)
detach
# Tables with the mark of unfinished writes, as a power loss leaves them.
attach
dd if=/dev/rflex-t bs=64k count=1 of=first 2>/dev/null
(
	dd if=first bs=64k 2>/dev/null
	for d in $A $B $C $D; do ends save $d $d; done
) > /dev/rflex-t
detach
# The same power loss twice, with all disks and with one less. The parity of
# the stripe that was being written is wrong, and the journal solves it.
for lost in "" $A; do
	dd if=/dev/urandom of=/dev/r${D}d bs=64k seek=268 count=1 2>/dev/null
	refuse ' 1 bad' "$RAID" check t --parity
	for d in $A $B $C $D; do ends load $d $d; done
	[ -n "$lost" ] && ends clear $lost
	attach
	same "volume without '$lost'" "$want" "$(volume)"
	detach
	intact
done
# Written by the raid command, which does not use the journal.
create raid5 0 80M $A $B $C $D
refuse 'power loss' "$RAID" write t --all --crash-after 300
ends save $A $A
ends clear $A
refuse 'unfinished' "$RAID" attach t
ends load $A $A
attach
settle
detach
intact

start "a mirror used in two halves"
free
run "$RAID" create t --type mirror --spares 0 --piece 16M --size 200M \
    $A $B --yes
ends save $A a0
ends save $B b0
run "$RAID" fail t $B --yes
ends save $A a1
ends load $A a0
ends load $B b0
run "$RAID" fail t $A --yes
ends load $A a1
refuse 'without the other' "$RAID" attach t
refuse 'without the other' "$RAID" status t
echo "    $(tail -1 out)"
run "$RAID" wipe $B --yes
run "$RAID" attach t
run "$RAID" detach t

start "leave"
run modunload flexraid
free
echo "$CHECKS checks, $FAILURES failures"
[ $FAILURES -eq 0 ]
