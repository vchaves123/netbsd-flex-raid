# fail, replace, resume and --steps
# intact: all written data is there, readable and protected
intact() {
	ok check data
	has '^Blocks: +[0-9]+ written, 0 empty, 0 wrong, 0 lost'
	has '^Parity: +[0-9]+ stripes ok, 0 bad'
}
# kill_disk N: destroy the contents of a disk, to prove nobody reads it
kill_disk() {
	yes "broken disk" | dd of="disk$1.img" bs=65536 count=20 \
	    conv=notrunc 2>/dev/null
}

start "documented failure"
disks 9 10240
ok create data --type raid6 --spares 1 --slack 1 --piece 1M $(names 0 7) --yes
ok write data --all
ok map data
cp out before
ok fail data disk3.img
has 'Rebuilt 7 pieces'
kill_disk 3
ok map data
has '^p0    Z0    Z0    Z0    XX    Z0    Z0    Z0    Z1$'
has '^p7    Z7\*   Z6\*   Z5\*   XX    Z3\*   Z2\*   Z1\*   Z0\*$'
has '^p8    sl    sl    sl    XX    sl    sl    sl    sl$'
ok status data
has 'survives 2 more failures'
intact
ok replace data 3 disk8.img --yes
has 'Moved 7 pieces'
ok map data
cmp -s out before || { fail "map differs after replace"; cat out; }
intact

# a full round for many shapes: fail, check, second failure, replace both
for shape in "mirror 4 1 0" "mirror 7 2 0" "raid5 5 1 3" "raid5 9 2 6" \
    "raid6 6 1 2" "raid6 9 2 5" "raid6 15 1 9" "raid6 16 3 12"; do
	set -- $shape
	start "round $shape"
	disks $(($2 + 2)) 1920		# 14 pieces
	ok create data --type "$1" --spares "$3" --piece 64K $(names 0 $(($2 - 1))) --yes
	ok write data --all
	ok fail data disk1.img
	kill_disk 1
	has 'Done'
	intact
	ok fail data disk$4.img
	kill_disk "$4"
	intact
	ok write data --offset 128K --length 640K
	ok replace data 1 disk$2.img --yes
	intact
	ok replace data "$4" disk$(($2 + 1)).img --yes
	has 'Done'
	intact
	ok status data
	has 'State: +ok'
	# balanced again: every disk holds the same, give or take one piece
	CHECKS=$((CHECKS + 1))
	awk 'NF == 4 && $2 == "ok" { if (!n++ || $3 < lo) lo = $3; if ($3 > hi) hi = $3 }
	    END { exit !(hi - lo <= 1) }' out || { fail "unbalanced"; cat out; }
done

start "sequence of failures with spares"
disks 8 1920
ok create data --type raid6 --spares 2 --piece 64K $(names 0 7) --yes
ok write data --all
for n in 0 1 2 3; do
	ok fail data disk$n.img
	kill_disk $n
	intact
done
ok status data
has 'survives 0 more'
refused 'use --yes' fail data disk4.img
ok fail data disk4.img --yes
has 'Data was lost'
ok status data
has 'State: +FAILED'

start "no spare"
disks 5 1920
ok create data --type raid5 --spares 0 --piece 64K $(names 0 3) --yes
ok write data --all
ok fail data disk2.img
has 'degraded until'
kill_disk 2
ok status data
has 'DEGRADED'
intact
ok replace data disk2.img disk4.img --yes
has 'Rebuilt 12 pieces'
intact

start "stop, look and resume"
disks 10 1920
ok create data --type raid6 --spares 1 --piece 64K $(names 0 7) --yes
ok write data --all
ok fail data disk3.img --steps 3
has 'Rebuilt 3 pieces'
has 'raid resume data'
kill_disk 3
ok status data
has 'REBUILDING [1-9][0-9]*%'
has 'survives 1 more failure now'
intact
# a second disk fails in the middle of the rebuild
ok fail data disk5.img --steps 2
kill_disk 5
intact
ok resume data
intact
ok replace data 3 disk8.img --yes --steps 1
intact
ok resume data
ok replace data 5 disk9.img --yes --steps 4
ok resume data
has 'Done'
intact
ok status data
has 'survives 2 more'
has 'State: +ok'

start "replace a working disk"
disks 7 1920
ok create data --type raid5 --spares 0 --piece 64K $(names 0 4) --yes
ok write data --all
ok replace data disk2.img disk5.img --yes --steps 3
ok status data
has 'survives 1 more'
has 'joining'
intact
refused 'another disk is being replaced' replace data disk1.img disk6.img --yes
ok resume data
ok status data
has '^2 +ok .*disk5.img'
intact
CHECKS=$((CHECKS + 1))
"$RAID" wipe disk2.img | grep -q 'holds no array' || fail "old disk not released"

# either disk of an unfinished replacement fails
for victim in disk2.img disk5.img; do
	start "replacement interrupted by the failure of $victim"
	disks 7 1920
	ok create data --type raid5 --spares 0 --piece 64K $(names 0 4) --yes
	ok write data --all
	ok replace data disk2.img disk5.img --yes --steps 3
	ok fail data $victim
	yes broken | dd of=$victim bs=65536 count=20 conv=notrunc 2>/dev/null
	has 'Done'
	intact
	ok status data
	has 'State: +ok'
done

start "replace refusals"
disks 5 1920
disk 9 1280
ok create data --type raid5 --spares 0 --piece 64K $(names 0 3) --yes
refused 'too small' replace data disk1.img disk9.img --yes
refused 'belongs to array data' replace data disk1.img disk2.img --yes
refused 'not a disk of this array' replace data disk4.img disk9.img --yes
refused 'use --yes' replace data disk1.img disk4.img
