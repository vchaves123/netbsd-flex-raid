# Tests of the corrected pud module. Run as root, with the module loaded and
# no other pud server: sh tests/run.sh
# A bug here can hang or crash the kernel. Use a disposable machine.
PATH=/sbin:/usr/sbin:$PATH
here=$(cd "$(dirname "$0")" && pwd)
MAJOR=${MAJOR:-144}			# 144 to 159 are for local use
W=$(mktemp -d /tmp/pudtest.XXXXXX) || exit 1
cd "$W" || exit 1
FAILURES=0
CHECKS=0
check() {				# check NAME STATUS
	CHECKS=$((CHECKS + 1))
	if [ "$2" -eq 0 ]; then echo "ok   $1"
	else echo "FAIL $1"; FAILURES=$((FAILURES + 1)); fi
}
cc -Wall -Werror -o memdisk "$here/memdisk.c" &&
    cc -Wall -Werror -o discard "$here/discard.c" || exit 1
mknod raw c "$MAJOR" 0 && mknod blk b "$MAJOR" 0 || exit 1

serve() {
	./memdisk "$MAJOR" 4096 "$1" > log 2>&1 &
	server=$!
	for wait in 1 2 3 4 5 6 7 8 9 10; do
		grep -q ready log && return
		sleep 1
	done
}
finish() { kill -9 $server; wait $server 2>/dev/null; }

# every command has a time limit, so that a hang is reported
for i in 1 2 3 4 5 6 7 8 9 10; do timeout 10 true < /dev/pud; done
check "open and close without registering" $?

timeout 10 dd if=raw of=/dev/null count=1 2>/dev/null
[ $? -ne 0 ]; check "no server: open fails" $?

dd if=/dev/urandom of=data bs=1k count=4096 2>/dev/null
for i in 1 2 3; do
	serve normal
	timeout 20 dd if=data of=raw bs=1m 2>/dev/null &&
	    timeout 20 dd if=raw of=back bs=3m 2>/dev/null && cmp data back
	check "raw write and read, run $i" $?
	timeout 20 dd if=blk of=back bs=64k 2>/dev/null && cmp data back
	check "block read, run $i" $?
	finish
done

serve normal
timeout 20 dd if=raw of=back bs=1000m count=1 2>/dev/null
[ "$(wc -c < back)" -eq 4194304 ]; check "huge read is cut at the end" $?
timeout 10 ./discard raw; check "discard on the raw device" $?
timeout 10 ./discard blk; check "discard on the block device" $?
./memdisk $((MAJOR + 1)) 64 > log2 2>&1 & second=$!
sleep 1; kill -9 $second; wait $second 2>/dev/null
timeout 10 dd if=raw of=/dev/null count=1 2>/dev/null
check "a second server does not disturb the first" $?
finish

serve kqueue
timeout 20 dd if=data of=raw bs=64k 2>/dev/null &&
    timeout 20 dd if=raw of=back bs=64k 2>/dev/null && cmp data back
check "server that uses kqueue" $?
finish

serve badreply
timeout 10 dd if=raw of=/dev/null bs=512 count=1 2>/dev/null
[ $? -eq 1 ]; check "bad response fails the request" $?
timeout 10 dd if=raw of=/dev/null bs=512 count=1 2>/dev/null
check "and the next one works" $?
finish

serve stall
dd if=raw of=/dev/null bs=512 count=1 2>err & reader=$!
sleep 1
finish
sleep 1
kill -0 $reader 2>/dev/null; [ $? -ne 0 ]
check "server killed with a request pending" $?
grep -q "not configured" err; check "and the request got an error" $?

serve short; finish
check "registration that is too short" 0
serve twice
timeout 10 dd if=raw of=/dev/null count=1 2>/dev/null
check "registering twice keeps the first" $?
finish

i=0
while [ $i -lt 30 ]; do
	serve normal
	dd if=raw of=/dev/null bs=64k 2>/dev/null &
	dd if=blk of=/dev/null bs=64k 2>/dev/null &
	finish
	i=$((i + 1))
done
wait
check "server killed 30 times during reads" 0

cd / && rm -rf "$W"
echo "$CHECKS checks, $FAILURES failures"
[ $FAILURES -eq 0 ]
