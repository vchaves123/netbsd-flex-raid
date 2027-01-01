# power loss
# crash_sweep STEP COMMAND...: starting from the files saved in base/, run the
# command with a power loss at write 1, 1 + STEP, 1 + 2 STEP... until it ends
# before the power loss. After each one, lose the power again while resuming,
# then finish and check the contents. WANT is the number of blocks expected,
# or empty to accept any.
crash_sweep() {
	step=$1
	shift
	at=1
	points=0
	while :; do
		cp base/* .
		CHECKS=$((CHECKS + 1))
		"$RAID" "$@" --crash-after $at > out 2>&1
		status=$?
		[ $status -eq 99 ] || break
		points=$((points + 1))
		after_crash "$at"
		at=$((at + step))
	done
	[ $status -eq 0 ] || fail "raid $*, power loss at $at: $(tail -1 out)"
	[ $points -gt 3 ] || fail "raid $*: only $points power losses"
	echo "    $points power losses: $*"
}
after_crash() {
	"$RAID" resume data --crash-after $(($1 % 37 + 1)) > out 2>&1
	case $? in
	0|99) ;;
	*) fail "power loss at $1, resume: $(tail -1 out)" ;;
	esac
	if ! "$RAID" resume data > out 2>&1 || ! "$RAID" check data > out 2>&1
	then
		fail "power loss at $1: $(tail -3 out)"
	elif [ -n "$WANT" ] && ! grep -q "^Blocks: *$WANT written" out; then
		fail "power loss at $1: expected $WANT, $(grep Blocks out)"
	fi
}
# base: save the array as the starting point
base() {
	WANT=$("$RAID" check data | sed -n 's/^Blocks: *\([0-9]*\) written.*/\1/p')
	mkdir base
	cp disk*.img base
}

start "power loss while growing"
disks 8 1536				# 8 pieces of 64 KiB
ok create data --type raid6 --spares 1 --piece 64K $(names 0 5) --yes
ok write data --all
base
crash_sweep 3 add data disk6.img disk7.img --yes

start "power loss while growing with larger pieces"
disks 6 2560				# 6 pieces of 256 KiB
ok create data --type raid5 --spares 0 --piece 256K $(names 0 3) --yes
ok write data --all
base
crash_sweep 11 add data disk4.img disk5.img --spares 1 --yes

start "power loss while shrinking"
disks 7 1536
ok create data --type raid6 --spares 1 --piece 64K $(names 0 6) --yes
ok resize data --size 768K --yes
ok write data --all
base
crash_sweep 3 remove data disk2.img disk5.img --yes

start "power loss while converting"
disks 6 1536
ok create data --type mirror --spares 1 --piece 64K $(names 0 5) --yes
ok write data --all
base
crash_sweep 3 convert data --type raid6 --yes

start "power loss while rebuilding"
disks 8 1536
ok create data --type raid6 --spares 1 --piece 64K $(names 0 6) --yes
ok write data --all
base
crash_sweep 2 fail data disk3.img --yes

start "power loss while replacing a failed disk"
disks 8 1536
ok create data --type raid6 --spares 1 --piece 64K $(names 0 6) --yes
ok write data --all
ok fail data disk3.img
base
crash_sweep 2 replace data 3 disk7.img --yes

start "power loss while replacing a working disk"
disks 6 1536
ok create data --type raid5 --spares 0 --piece 64K $(names 0 4) --yes
ok write data --all
base
crash_sweep 2 replace data disk1.img disk5.img --yes

start "power loss while shrinking the volume"
disks 5 1536
ok create data --type raid5 --spares 0 --piece 64K $(names 0 4) --yes
ok write data --all
base
WANT=					# either size is right
crash_sweep 1 resize data --size 512K --yes

# A write in progress may be lost in part, but parity must match afterwards
# and nothing else may change.
for type in mirror raid5 raid6; do
	start "power loss while writing, $type"
	disks 5 1536
	ok create data --type $type --spares 0 --piece 64K $(names 0 4) --yes
	ok write data --offset 0 --length 256K
	base
	WANT=
	crash_sweep 3 write data --all
done
