# add, set, resize, remove and convert
# written: blocks written so far, from the last check
written() {
	"$RAID" check data | sed -n 's/^Blocks: *\([0-9]*\) written.*/\1/p'
}

# kept BLOCKS: everything written before is still there
kept() {
	CHECKS=$((CHECKS + 1))
	ok check data
	has '^Blocks: +[0-9]+ written, [0-9]+ empty, 0 wrong, 0 lost'
	has '^Parity: +[0-9]+ stripes ok, 0 bad'
	[ "$(written)" = "$1" ] || fail "expected $1 blocks, found $(written)"
}

start "add disks: from 8 to 11, with one more spare"
disks 11 10240
ok create data --type raid6 --spares 1 --slack 1 --piece 1M $(names 0 7) --yes
ok write data --all
n=$(written)
ok add data $(names 8 10) --spares 2 --yes
has '^Disks: +8 -> 11'
has '^Spares: +1 -> 2 \(recommended: 1\)'
has '^Width: +7 \(5\+2\) -> 9 \(7\+2\)'
has '^Capacity: +40 MiB -> 56 MiB when finished'
has '^Work: +rewrite all data'
kept "$n"
ok status data
has 'Capacity: +56 MiB'
has 'State: +ok'
balanced
ok write data --all
intact
ok fail data disk0.img
ok fail data disk9.img
intact

start "add a disk as spare only moves pieces"
disks 9 1920
ok create data --type raid6 --spares 1 --piece 64K $(names 0 7) --yes
ok write data --all
n=$(written)
ok add data disk8.img --spares 2 --yes
has '^Width: +7 \(5\+2\)$'
has '^Work: +move [0-9]+ pieces, write 0 zones'
kept "$n"
balanced

start "above the maximum width only moves pieces"
disks 20 1920
ok create data --type raid6 --spares 1 --piece 64K $(names 0 14) --yes
has '^Width: +12'
ok write data --all
n=$(written)
ok add data $(names 15 19) --spares 2 --yes
has '^Work: +move'
kept "$n"
balanced
ok write data --all
intact

start "the new size appears only at the end"
disks 6 1920
ok create data --type raid5 --spares 0 --piece 64K $(names 0 3) --yes
ok write data --all
n=$(written)
ok status data
size=$(grep Capacity out)
ok add data disk4.img disk5.img --yes --steps 4
kept "$n"
ok status data
has 'REORGANIZING [1-9][0-9]*%'
has "$size"
refused 'work is in progress' set data --spares 1 --yes
refused 'work is in progress' convert data --type raid6 --yes
ok write data --all
kept "$n"
ok resume data
kept "$n"
ok write data --all
intact

start "shrink"
disks 8 10240
ok create data --type raid6 --spares 1 --slack 1 --piece 1M $(names 0 7) --yes
ok write data --all
refused 'raid resize data --size 24576K' remove data disk6.img disk7.img --yes
has '24576 KiB = 49152 sectors'
has 'resize_ffs -y -s 49152 /dev/rflex-data'
before=$(cat disk*.img | cksum)
for change in "remove data disk6.img disk7.img" "resize data --size 24M" \
    "set data --spares 1" "remove data disk7.img"; do
	ok $change --preview
	has 'Preview only: nothing was changed'
	has 'KiB = [0-9]+ sectors'
done
ok remove data disk6.img disk7.img --preview
has '24576 KiB = 49152 sectors'
CHECKS=$((CHECKS + 1))
[ "$before" = "$(cat disk*.img | cksum)" ] || fail "a preview changed a disk"
refused 'use --yes' resize data --size 24M
ok resize data --size 24M --yes
intact
n=$(written)
ok remove data disk6.img disk7.img --yes
has '^Width: +7 \(5\+2\) -> 5 \(3\+2\)'
kept "$n"
balanced
CHECKS=$((CHECKS + 1))
grep -q 'disk[67].img' out && fail "removed disks still listed"
"$RAID" wipe disk7.img | grep -q 'holds no array' || fail "disk7 not released"
refused 'at least 4 disks' remove data $(names 0 2) --yes
refused 'use --spares 0' remove data disk0.img disk1.img --yes

start "a size chosen by the user is kept"
disks 6 1920
ok create data --type raid5 --spares 0 --piece 64K $(names 0 4) --yes
ok write data --all
ok resize data --size 1M --yes
ok add data disk5.img --yes
ok status data
has 'Capacity: +1 MiB'
kept 16
ok resize data --size 2M --yes
kept 16
refused 'holds at most' resize data --size 1G --yes
ok write data --all
intact

start "convert through every type"
disks 7 1920
ok create data --type mirror --spares 1 --piece 64K $(names 0 6) --yes
ok write data --all
n=$(written)
ok convert data --type raid5 --yes
has '^Work: +rewrite all data'
kept "$n"
# RAID 5 holds more than RAID 6, and the volume grew to use it all
refused 'raid resize data' convert data --type raid6 --yes
ok resize data --size $((n * 64))K --yes
ok convert data --type raid6 --yes
kept "$n"
ok resize data --size 3M --yes
refused 'raid resize data' convert data --type mirror --yes
ok resize data --size $((n * 64))K --yes
ok convert data --type mirror --yes
has 'protection drops from 2 failures to 1'
kept "$n"
refused 'already mirror' convert data --type mirror --yes
balanced

start "change spares and maximum width without new disks"
disks 8 1920
ok create data --type raid5 --spares 0 --piece 64K $(names 0 7) --yes
ok resize data --size 3M --yes
ok write data --all
n=$(written)
ok set data --spares 2 --yes
kept "$n"
ok set data --max-width 4 --yes
has '^Width: +6 \(5\+1\) -> 4'
kept "$n"
ok set data --spares 1 --max-width 12 --yes
kept "$n"
balanced

start "a failure in the middle of a reorganization"
disks 12 1920
ok create data --type raid6 --spares 1 --piece 64K $(names 0 7) --yes
ok write data --all
n=$(written)
ok add data disk8.img disk9.img --yes --steps 5
ok fail data disk2.img --steps 2
kill_disk 2
kept "$n"
ok resume data
kept "$n"
ok status data
has 'survives 2 more'
refused 'replace it first' add data disk10.img --yes
ok replace data disk2.img disk10.img --yes
kept "$n"
balanced
ok write data --all
intact

start "no spare: the reorganization waits for the new disk"
disks 8 1920
ok create data --type raid5 --spares 0 --piece 64K $(names 0 3) --yes
ok write data --all
n=$(written)
ok add data disk4.img disk5.img --yes --steps 3
ok fail data disk1.img
has 'paused until'
kill_disk 1
kept "$n"
ok replace data disk1.img disk6.img --yes
has 'Done'
kept "$n"
ok status data
has 'State: +ok'
has 'survives 1 more'
ok write data --all
intact

start "a leaving disk fails"
disks 7 1920
ok create data --type raid6 --spares 1 --piece 64K $(names 0 6) --yes
ok resize data --size 1M --yes
ok write data --all
ok remove data disk3.img --yes --steps 2
ok fail data disk3.img
kill_disk 3
has 'Done'
kept 16
ok status data
has 'State: +ok'

start "add refusals"
disks 6 1920
disk 9 1280
ok create data --type raid5 --spares 0 --piece 64K $(names 0 3) --yes
refused 'too small' add data disk4.img disk9.img --yes
refused 'belongs to array' add data disk1.img --yes
refused 'repeated' add data disk4.img disk4.img --yes
refused 'use --yes' add data disk4.img
refused 'at most 3 spares' add data disk4.img disk5.img --spares 4 --yes
