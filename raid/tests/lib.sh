# Helpers for the tests. Each test runs in an empty directory.
RAID=$(pwd)/raid
WORK=$(mktemp -d "${TMPDIR:-/tmp}/raidtest.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILURES=0
CHECKS=0

fail() {
	FAILURES=$((FAILURES + 1))
	echo "FAIL: $TEST: $*"
}

# start NAME: begin a test in a clean directory
start() {
	TEST=$1
	rm -rf "$WORK/t"
	mkdir "$WORK/t"
	cd "$WORK/t" || exit 1
}

# disks COUNT [KIB]: create disk0.img ... filled with garbage, so that
# nothing passes just because the files were empty
disks() {
	n=0
	while [ $n -lt "$1" ]; do
		disk $n "${2:-2048}"
		n=$((n + 1))
	done
}
disk() {
	yes "garbage $1" | dd of="disk$1.img" bs=1024 count="$2" \
	    iflag=fullblock 2>/dev/null ||
	    yes "garbage $1" | head -c $(($2 * 1024)) > "disk$1.img"
}

# names FIRST LAST: list of disk files
names() {
	i=$1
	while [ "$i" -le "$2" ]; do
		printf 'disk%d.img ' "$i"
		i=$((i + 1))
	done
}

ok() {
	CHECKS=$((CHECKS + 1))
	"$RAID" "$@" > out 2>&1 < /dev/null || fail "raid $*: $(tail -2 out)"
}

# refused PATTERN COMMAND...: the command must fail, explain why, and leave
# every disk as it was
refused() {
	CHECKS=$((CHECKS + 1))
	pattern=$1
	shift
	before=$(cat disk*.img | cksum)
	if "$RAID" "$@" > out 2>&1 < /dev/null; then
		fail "raid $* was accepted"
	elif ! grep -q -- "$pattern" out; then
		fail "raid $*: expected '$pattern', got: $(tail -1 out)"
	fi
	[ "$before" = "$(cat disk*.img | cksum)" ] || fail "raid $* wrote"
}

# has PATTERN: the last output contains it
has() {
	CHECKS=$((CHECKS + 1))
	grep -Eq -- "$1" out || { fail "no '$1' in:"; cat out; }
}
