# disks of hundreds of terabytes, as sparse files, and creation without writing
# TIB=300: larger than most file systems allow in a file
TIB=${TIB:-120}
# huge N [TIB]: disks that take no space
huge() {
	n=0
	while [ $n -lt "$1" ]; do
		dd if=/dev/zero of=disk$n.img bs=1024k count=1 \
		    seek=$(($2 * 1048576 - 1)) 2>/dev/null ||
		    fail "cannot make a file of $2 TiB"
		n=$((n + 1))
	done
}
# small: the disks still take little space
small() {
	CHECKS=$((CHECKS + 1))
	used=$(du -ck disk*.img | tail -1 | cut -f1)
	[ "$used" -lt "$1" ] || fail "$used KiB used, expected less than $1"
}

start "eight disks of $TIB TiB"
huge 8 $TIB
ok create data --type raid6 --spares 1 --journal 16M $(names 0 7) --yes
has '^Capacity: +([0-9]{3}|1).*(TiB|PiB)'
small 40960
ok check data
has '^Blocks: +0 written, [0-9]+ empty, 0 wrong, 0 lost'
# the beginning, past 2^32 sectors, and near the end
ok write data --offset 0 --length 1M
ok write data --offset 3T --length 1M
ok write data --offset $((TIB * 4))T --length 1M
ok check data
has '^Blocks: +48 written, [0-9]+ empty, 0 wrong, 0 lost'
has '^Parity: +[0-9]+ stripes ok, 0 bad'

start "a full disk of an almost empty array is rebuilt at once"
huge 7 20
ok create data --type raid5 --spares 1 --journal 16M $(names 0 5) --yes
ok write data --offset 0 --length 4M
ok write data --offset 50T --length 4M
rm disk2.img
ok resume data
ok check data
has '^Blocks: +128 written, [0-9]+ empty, 0 wrong, 0 lost'
ok replace data 2 disk6.img --yes
ok check data
has '^Blocks: +128 written, [0-9]+ empty, 0 wrong, 0 lost'
ok status data
has 'State: +ok'
small 204800

start "the largest piece"
huge 4 64
# not "refused", which would read all of the disks
CHECKS=$((CHECKS + 1))
"$RAID" create data --type raid5 --spares 0 --piece 4T $(names 0 3) --yes \
    > out 2>&1 && fail "a piece of 4 TiB was accepted"
has 'multiple of 64K, up to 2T'
