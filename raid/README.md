# Flexible RAID simulator

The RAID core in Ada, driven by a program that uses ordinary files as disks.
See [PLAN.md](../PLAN.md) for the design decisions.

## Build and test

On NetBSD with the `gcc14-gnat` package:

    make                # builds ./raid
    make test           # all tests, several minutes
    make kernel-check   # compiles the core under the kernel restrictions

After `make`, run one group of tests with `sh tests/run.sh step3`.

## Try it

    mkdir /tmp/lab && cd /tmp/lab
    for i in 0 1 2 3 4 5 6 7 8 9; do
        dd if=/dev/zero of=disk$i.img bs=1m count=16
    done
    alias raid=/path/to/raid/raid

    raid create data --type raid6 --spares 1 disk[0-7].img
    raid write data --all
    raid map data
    raid fail data disk3.img
    raid map data                        # * marks rebuilt pieces
    raid check data
    raid replace data disk3.img disk8.img
    raid add data disk9.img --steps 5    # stop in the middle
    raid status data
    raid resume data

Run `raid` with no arguments for the full list of commands.

## Use whole disks

Instead of files, `create`, `add` and `replace` take whole disks, as root:

    ./raid create data --type raid6 sd1 sd2 sd3 sd4 sd5 sd6

It refuses disks that have partitions, are in use or hold other data. Blank
them by hand if you are sure. Arrays are found by what is on the disks, so their
names may change. Creation takes about a second, whatever the size: what was
never written reads as zeros. Old data stays on the disks until it is written
over. There are 128 to 256 pieces on the smallest disk, of 512 MiB to 2 TiB each,
and 16 MiB of each disk are kept for the journal (`--journal SIZE` changes it, and
0 means none).

After a broken disk is swapped, the new one may get the same name. Use the number
that `status` shows: `./raid replace data 3 sd4`.

## Use it as a disk

This needs root and the corrected module in `../pud`. With an array named
`data` in the current directory:

    ./raid serve data &
    newfs -O 2 /dev/rflex-data
    mount -t ffs /dev/flex-data /mnt

All other commands work meanwhile, and disks can fail or be added. To grow the
file system after the array: unmount, then `resize_ffs -y /dev/rflex-data`.

To shrink, the order matters. resize_ffs only shrinks FFSv1 (`newfs -O 1`), and
takes the size in sectors of 512 bytes:

    umount /mnt
    resize_ffs -y -s 122880 /dev/rflex-data     # 60 MiB
    fsck_ffs -f /dev/rflex-data
    ./raid resize data --size 60M

To know the size beforehand, ask for a preview. It changes nothing and works while
the file system is mounted:

    ./raid remove data sd4 --preview

It shows the exact size that will be left, in every unit, and the commands to
run. `add`, `convert`, `set` and `resize` take `--preview` too.

To finish, unmount and run `./raid stop data`. Never kill the server with
`kill -9` while the file system is mounted. `sh tests/serve.sh` tests all this.

`sh tests/powerloss.sh` checks that files survive a power loss at many points.
`MEASURE=1 sh tests/powerloss.sh 60` counts what known weaknesses lose.

An FFS with a log (`mount -o log`) has a problem of its own in NetBSD 11.1:
`fsync` can return before a small file is safe, and a power loss soon after loses
the new file, or what was added to an old one. It happens on any disk:
`sh tests/fsync_log.sh` shows it without RAID.

## Structure

| Directory | Contents |
|---|---|
| `core/` | The RAID itself. No run-time library, no I/O of its own |
| `sim/` | Files as disks, simulated power loss, commands |
| `tests/` | `test_core.adb` tests the tables; `step*.sh` test the program; `serve.sh` and `powerloss.sh` test it as a disk; `devices.sh` uses whole disks, and erases them |

The same core runs in the kernel: see [`module/`](../module/README.md).

## Limits

- Up to 36 disks and 512 pieces per disk, of up to 2 TiB each.
- Writes and background work do not run at the same time. A write can happen
  between two steps, never during one. On whole disks a step can take minutes,
  or hours on very large ones.
- Without a journal, which files only have with `create --journal 2M`, a power
  loss while writing to an array that already lost a disk may corrupt
  other blocks of the stripe being written, even of files saved long before.
  `MEASURE=1 sh tests/powerloss.sh 60` shows it.
- Flushes do not wait for the real disk unless `--sync` is given. The simulated
  power loss does not depend on it.
