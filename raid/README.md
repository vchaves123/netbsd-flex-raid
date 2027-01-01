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

## Structure

| Directory | Contents |
|---|---|
| `core/` | The RAID itself. No run-time library, no I/O of its own |
| `sim/` | Files as disks, simulated power loss, commands |
| `tests/` | `test_core.adb` tests the tables; `step*.sh` test the program |

## Limits

- Up to 36 disks and 512 pieces per disk. Use a larger `--piece` for big files.
- Writes and background work do not run at the same time. A write can happen
  between two steps, never during one.
- A power loss while writing to an array that already lost a disk may corrupt
  other blocks of the stripe being written.
- Flushes do not wait for the real disk unless `--sync` is given. The simulated
  power loss does not depend on it.
