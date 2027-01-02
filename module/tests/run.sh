# The read-only module with real disks. ERASES THE DISKS GIVEN. Run as root
# from raid/, after make here and in module/, with the corrected pud module
# loaded (it is used to put files on the array) and flexraid not loaded:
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
server=
cleanup() {
	cd /
	umount "$M" 2>/dev/null
	if mount | grep -q "$M"; then
		echo "still mounted: $M"
		return
	fi
	"$RAID" detach t > /dev/null 2>&1
	modunload flexraid 2>/dev/null
	[ -n "$server" ] && kill "$server" 2>/dev/null && wait "$server"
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
# The first 32 MiB and the last MiB of each disk: both copies of the tables,
# the journal area and the first pieces.
disks_sum() {
	for d in $ALL; do
		last=$(($(dmesg | sed -n "s/.*$d: .* x \\([0-9]*\\) sectors/\\1/p" |
		    tail -1) / 2048 - 1))
		dd if=/dev/r${d}d bs=1m count=32
		dd if=/dev/r${d}d bs=1m skip=$last
	done 2>/dev/null | cksum -a sha256
}
ends() {				# ends save|load|clear DISK [FILE]
	last=$(($(dmesg | sed -n "s/.*$2: .* x \\([0-9]*\\) sectors/\\1/p" |
	    tail -1) / 128 - 8))
	case $1 in
	save)	dd if=/dev/r$2d of=$3.head bs=64k count=8
		dd if=/dev/r$2d of=$3.tail bs=64k skip=$last count=8 ;;
	load)	dd if=$3.head of=/dev/r$2d bs=64k
		dd if=$3.tail of=/dev/r$2d bs=64k seek=$last ;;
	clear)	dd if=/dev/zero of=/dev/r$2d bs=64k count=8
		dd if=/dev/zero of=/dev/r$2d bs=64k seek=$last count=8 ;;
	esac 2>/dev/null
}
compare() {				# the files on the array are right
	run mount -t ffs -r /dev/flex-t "$M"
	for f in "$SOURCE"/*.h; do
		CHECKS=$((CHECKS + 1))
		cmp -s "$f" "$M/${f##*/}" || { fail "${f##*/} differs"; break; }
	done
	refuse 'in use' "$RAID" detach t
	refuse 'busy' modunload flexraid
	run umount "$M"
}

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

start "files written through raid serve"
run "$RAID" create t --type raid5 --spares 0 --piece 16M --size 200M \
    $A $B $C $D --yes
"$RAID" serve t > log 2>&1 &
server=$!
for try in 1 2 3 4 5 6 7 8 9 10; do
	grep -q Serving log && break
	sleep 1
done
run newfs -O 2 /dev/rflex-t
run mount -t ffs /dev/flex-t "$M"
run cp "$SOURCE"/*.h "$M/"
run umount "$M"
want=$(volume)
run "$RAID" stop t
wait $server
server=
before=$(disks_sum)

start "the same files through the module"
run "$RAID" attach t
echo "    $(cat out)"
compare
same "volume" "$want" "$(volume)"
same "volume, odd requests" "$want" "$(volume 50688)"
refuse 'Read-only\|read-only' dd if=/dev/zero of=/dev/rflex-t bs=64k count=1
refuse 'Read-only\|read-only' mount -t ffs /dev/flex-t "$M"
refuse 'already has' "$RAID" attach t
refuse 'in use' "$RAID" fail t $B --yes
run "$RAID" detach t
refuse 'not attached' "$RAID" detach t
same "the disks, which must not be written," "$before" "$(disks_sum)"
for i in 1 2 3 4 5; do
	run "$RAID" attach t
	run "$RAID" detach t
done

start "a disk is missing"
ends save $B b
ends clear $B
run "$RAID" attach t
has 'without 1 of its disks'
compare
same "volume without a disk" "$want" "$(volume)"
run "$RAID" detach t
ends save $C c
ends clear $C
refuse . "$RAID" attach t
echo "    $(tail -1 out)"
ends load $C c
ends load $B b
run "$RAID" attach t
has 'read only\.$'
run "$RAID" detach t

start "RAID 6 and mirror"
for type in raid6 mirror; do
	free
	run "$RAID" create t --type $type --spares 1 --piece 16M --size 200M \
	    $ALL --yes
	run "$RAID" write t --all
	run "$RAID" attach t
	want=$(volume)
	run "$RAID" detach t
	run "$RAID" fail t $D --yes	# the spare takes over
	ends clear $E
	[ $type = raid6 ] && ends clear $F
	run "$RAID" attach t
	same "$type without disks" "$want" "$(volume)"
	run "$RAID" detach t
done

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
