# write and check
for shape in "mirror 2 0 1" "mirror 5 1 1" "raid5 3 0 2" "raid5 7 1 5" \
    "raid6 4 0 2" "raid6 8 2 4" "raid6 14 1 10"; do
	set -- $shape
	start "write and check $shape"
	disks "$2" 1792			# 12 pieces of 64 KiB
	ok create data --type "$1" --spares "$3" --piece 64K $(names 0 $(($2 - 1))) --yes
	ok check data
	has '^Blocks: +0 written, [0-9]+ empty, 0 wrong, 0 lost'
	ok write data --offset 64K --length 192K
	ok check data
	has '^Blocks: +3 written'
	ok write data --all
	ok check data
	has '^Blocks: +[0-9]+ written, 0 empty, 0 wrong, 0 lost'
	has '^Parity: +[0-9]+ stripes ok, 0 bad'

	# any disk may be missing, and the data is still readable
	n=0
	while [ $n -lt "$2" ]; do
		mv disk$n.img away
		ok check data
		has ' written, 0 empty, 0 wrong, 0 lost'
		mv away disk$n.img
		n=$((n + 1))
	done
done

start "raid6 reads with any two disks missing"
disks 5 1408				# 6 pieces
ok create data --type raid6 --spares 0 --piece 64K $(names 0 4) --yes
ok write data --all
for a in 0 1 2 3; do
	for b in 1 2 3 4; do
		[ $a -lt $b ] || continue
		mv disk$a.img a; mv disk$b.img b
		ok check data
		has ' written, 0 empty, 0 wrong, 0 lost'
		mv a disk$a.img; mv b disk$b.img
	done
done

start "larger pieces and sizes"
disks 4 4096
ok create data --type raid5 --spares 0 --piece 1M $(names 0 3) --yes
ok write data --all
ok check data
refused 'multiples of 64K' write data --offset 1K --length 64K
refused 'beyond the end' write data --offset 900M --length 64K
refused 'use --all' write data --all --length 64K

start "check notices damage"
disks 3 1408
ok create data --type raid5 --spares 0 --piece 64K $(names 0 2) --yes
ok write data --all
CHECKS=$((CHECKS + 1))
echo damage | dd of=disk1.img bs=65536 seek=13 conv=notrunc 2>/dev/null
"$RAID" check data > out 2>&1 && fail "damage was not noticed"
has ' 1 bad|[1-9][0-9]* wrong'
