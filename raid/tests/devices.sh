# The raid command on whole disks. ERASES THE DISKS GIVEN. Run as root from
# raid/, with at least 8 unused disks:
#	sh tests/devices.sh sd1 sd2 sd3 sd4 sd5 sd6 sd7 sd8
PATH=/sbin:/usr/sbin:$PATH
[ $# -ge 8 ] || { echo "usage: sh tests/devices.sh DISK... (8 disks)"; exit 2; }
. tests/lib.sh
ALL="$*"
A=$1 B=$2 C=$3 D=$4 E=$5 F=$6 G=$7 H=$8

# denied PATTERN COMMAND...: must fail and say why
denied() {
	CHECKS=$((CHECKS + 1))
	pattern=$1
	shift
	"$RAID" "$@" > out 2>&1 < /dev/null && fail "raid $* was accepted"
	grep -q -- "$pattern" out || fail "raid $*: no '$pattern': $(cat out)"
}
# free: stop if a given disk is not ours to erase
free() {
	for d in $ALL; do
		"$RAID" wipe $d --yes > out 2>&1 || { cat out; exit 1; }
	done
}

start "disks that must be refused"
free
# none of these has --yes, so nothing could be written even if accepted
for d in $(sysctl -n hw.disknames); do
	case " $ALL " in *" $d "*) continue ;; esac
	denied "partitions\|is in use\|cannot open\|holds data" \
	    create t --type mirror --spares 0 $A $d
	echo "    $d: $(tail -1 out)"
done
denied 'confirmation needed' create t --type mirror --spares 0 $A $B
denied 'not a whole disk' create t --type mirror --spares 0 $A /dev/r${B}d
denied 'cannot mix' create t --type mirror --spares 0 $A "$RAID"
denied 'no array named' status t

start "disks with other data"
dd if=/dev/urandom of=/dev/r${H}d bs=512 count=1 2>/dev/null
denied 'holds data' create t --type mirror --spares 0 $A $H
dd if=/dev/zero of=/dev/r${H}d bs=512 count=1 2>/dev/null
gpt create $H > /dev/null 2>&1 && gpt add -t ffs $H > /dev/null 2>&1
dkctl $H makewedges > /dev/null 2>&1
denied 'partitions' create t --type mirror --spares 0 $A $H
dkctl $H delwedge "$(dkctl $H listwedges | awk -F: '/^dk/ { print $1 }')"
denied 'holds data' create t --type mirror --spares 0 $A $H
gpt destroy $H > /dev/null 2>&1
dd if=/dev/zero of=/dev/r${H}d bs=64k count=1 2>/dev/null
# destroy leaves the copy at the end of the disk
denied 'holds data' create t --type mirror --spares 0 $A $H
dd if=/dev/zero of=/dev/r${H}d bs=512 seek=$(($(sectors $H) - 64)) count=64 \
    2>/dev/null
denied 'confirmation needed' create t --type mirror --spares 0 $A $H

start "create and use"
ok create t --type raid6 --spares 1 --piece 16M --size 200M $A $B $C $D $E $F --yes
ok write t --all
intact_t() {
	ok check t
	has '^Blocks: +[0-9]+ written, 0 empty, 0 wrong, 0 lost'
	has '^Parity: +[0-9]+ stripes ok, 0 bad'
}
intact_t
denied 'belongs to array t' create u --type mirror --spares 0 $A $G
denied 'already exists' create t --type mirror --spares 0 $G $H

start "a disk fails and is replaced"
ok fail t /dev/$C --yes
intact_t
ok replace t $C $G --yes
intact_t
ok status t
has "$G"

start "a new disk with the name of the old one"
# copies of the metadata of a disk, to bring it back under another name
ends() {				# ends COMMAND: save or load, disk in $1
	last=$(($(sectors $2) / 128 - 8))
	case $1 in
	save)	dd if=/dev/r$2d of=head bs=64k count=8
		dd if=/dev/r$2d of=tail bs=64k skip=$last count=8 ;;
	load)	dd if=head of=/dev/r$2d bs=64k
		dd if=tail of=/dev/r$2d bs=64k seek=$last ;;
	clear)	dd if=/dev/zero of=/dev/r$2d bs=64k count=8
		dd if=/dev/zero of=/dev/r$2d bs=64k seek=$last count=8 ;;
	esac 2>/dev/null
}
ok fail t $D --yes			# the spare takes over
intact_t
ends save $D
ends clear $D				# pulled out; a blank disk came instead
ok status t
has '^3 +FAILED'
echo "    $(grep '^3 ' out)"
intact_t
ends load $H				# the old disk is back, with another name
ok status t
has '^3 +FAILED'
echo "    $(grep '^3 ' out)"
intact_t
ok replace t 3 $D --yes			# same name, by number
ok status t
has "^3 +ok +[0-9]+ +$D"
echo "    $(grep '^3 ' out)"
has 'State: +ok'
intact_t
denied 'belongs to array t' add t $H --yes	# never taken by mistake
ok wipe $H --yes

start "grow, with power losses"
for cut in 50 3000 90; do
	if [ $cut -eq 50 ]; then set -- add t $H --yes; else set -- resume t; fi
	"$RAID" "$@" --crash-after $cut > out 2>&1
	CHECKS=$((CHECKS + 1))
	grep -q "power loss" out || fail "$*: $(tail -1 out)"
	ok status t
	has "$H"
	has 'State: +REORGANIZING'
done
ok resume t
intact_t

start "convert"
ok convert t --type raid5 --yes
intact_t
ok status t
has 'Type: +RAID 5'
free

start "zones stop growing at the maximum width"
ok create t --type raid5 --spares 0 --max-width 6 --piece 16M --size 160M \
    $A $B $C $D $E --yes
ok write t --all
ok add t $F $G $H --yes
ok status t
has '^Width: +6 \(5\+1\)'
intact_t
free
denied 'no array named' status t
echo "$CHECKS checks, $FAILURES failures"
[ $FAILURES -eq 0 ]
