# create, status, map and wipe
start "documented layout"
disks 8 10240
ok create data --type raid6 --spares 1 --slack 1 --piece 1M $(names 0 7) --yes
has 'Width: +7 \(5\+2\)'
has 'Capacity: +40 MiB'
ok status data
has 'survives 2 more failures'
ok map data
cat > want <<'X'
      d0    d1    d2    d3    d4    d5    d6    d7
p0    Z0    Z0    Z0    Z0    Z0    Z0    Z0    Z1
p1    Z1    Z1    Z1    Z1    Z1    Z1    Z2    Z2
p2    Z2    Z2    Z2    Z2    Z2    Z3    Z3    Z3
p3    Z3    Z3    Z3    Z3    Z4    Z4    Z4    Z4
p4    Z4    Z4    Z4    Z5    Z5    Z5    Z5    Z5
p5    Z5    Z5    Z6    Z6    Z6    Z6    Z6    Z6
p6    Z6    Z7    Z7    Z7    Z7    Z7    Z7    Z7
p7    sp    sp    sp    sp    sp    sp    sp    sp
p8    sl    sl    sl    sl    sl    sl    sl    sl
X
head -10 out | cmp -s - want || { fail "map differs"; cat out; }
ok map data --zone 0
has '^s0    D0    D1    D2    D3    Q0    P0    D4    --'
has '^s1    D5    D6    D7    Q1    P1    D8    D9    --'
has '^s2    D10   D11   Q2    P2    D12   D13   D14   --'
ok map data --disks 6-7
has '^p0    Z0    Z1$'

start "refusals"
disks 6
refused 'use --spares 0 or add 1 disk' create a --type raid6 $(names 0 3) --yes
refused 'at least 4 disks' create a --type raid6 $(names 0 2) --yes
refused 'type is required' create a $(names 0 3) --yes
refused 'repeated' create a --type mirror disk0.img disk1.img disk0.img --yes
refused 'at most 3 spares' create a --type mirror --spares 4 $(names 0 5) --yes
refused 'use --yes' create a --type raid5 --piece 64K $(names 0 3)
refused 'cannot open' create a --type raid5 --piece 64K nope disk1.img disk2.img disk3.img --yes
ok create a --type raid5 --piece 64K $(names 0 3) --yes
refused 'already exists' create a --type mirror --piece 64K --spares 0 disk4.img disk5.img --yes
refused 'raid wipe disk3.img' create b --type mirror --piece 64K --spares 0 disk3.img disk4.img --yes
refused 'no array named' status b
refused 'use --yes' wipe disk3.img

start "wipe and missing disks"
disks 4
ok create a --type raid5 --piece 64K --spares 0 $(names 0 3) --yes
ok wipe disk1.img --yes
ok status a
has '^1 +MISSING'
has 'survives 0 more'
rm disk2.img
ok status a
has 'data was lost'

start "renamed disks are still recognized"
disks 3
ok create a --type mirror --piece 64K --spares 1 $(names 0 2) --yes
mv disk0.img x.img; mv disk2.img disk0.img; mv x.img disk2.img
ok status a
has '^0 +ok .*disk2.img'
has 'survives 1 more failure now'
