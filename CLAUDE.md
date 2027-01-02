# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project status: read first

netbsd-flex-raid is a study project: a flexible software RAID for NetBSD with kernel code in Ada on top of a thin C layer. The `raid` program in `raid/` works with ordinary files or whole disks and can present the array as a real disk through pud(4). The kernel module in `module/` runs the same core on whole disks, with disk failures, replacement and changes of shape while in use. `PLAN.md` holds the agreed decisions and the next step; where `docs/flexible-raid-architecture.pptx` differs, `PLAN.md` wins. Discuss new design decisions with the user before coding them.

`raid5ee/` is an early model that **does not match the design**; do not treat it as the base or the specification.

## Commands

Everything targets NetBSD 11.1/amd64, with kernel sources in `/usr/src` and the `gcc14-gnat` package (`/usr/pkg/gcc14-gnat`). The Makefiles use BSD make syntax; the module ones include `<bsd.kmodule.mk>`, so they do not build with GNU make or on Linux.

Kernel modules (in `hello_c/`, `hello_ada/` or `range_ada/`):

    make
    modload ./hello_ada.kmod
    modunload hello_ada

Override `S` (kernel source) and `GNAT_CC` (compiler) if they are elsewhere.

`range_ada` panics the kernel on purpose when loaded with a value outside 0 .. 7. Load it only in a disposable VM:

    modload -i value=5 ./range_ada.kmod     # accepted
    modload -i value=42 ./range_ada.kmod    # panics

Simulator (in `raid/`; override `GNAT_BIN` for another toolchain location):

    make                       # build ./raid
    make test                  # all tests, several minutes
    make journal               # power losses with disks in memory
    sh tests/run.sh step3      # one group of tests, after make
    make kernel-check          # compile core/ under kernel restrictions
    sh tests/devices.sh sd1 ... sd8   # whole disks; ERASES them
    sh tests/serve.sh          # FFS on the array; root, pud module loaded
    sh tests/powerloss.sh      # power loss with FFS mounted; same needs

RAID module (in `module/`; `make`, then from `raid/`):

    sh ../module/tests/run.sh sd1 ... sd8   # ERASES the disks

Corrected pud(4) module (in `pud/`; `make`, `modload ./pud.kmod`, `sh tests/run.sh`). It cannot be unloaded: testing a new build needs a reboot. Never load the original driver; its bugs can crash the kernel.

Old model (in `raid5ee/`; override `GNAT_BIN` for another toolchain location):

    make test            # build and run the tests as an ordinary program
    make kernel-check    # compile under kernel restrictions, list undefined symbols

The `raid5ee/` tests are one program with no option to run a single test. There is no separate lint step: warnings are errors (`-gnatwa -gnatwe`).

## Ada in the kernel

- **Split:** each Ada module has a `*_glue.c` that owns `MODULE()`, the `modcmd` handler and wrappers for kernel macros and variadic functions (such as `printf`), which Ada cannot import directly. Ada exports and imports plain C-convention symbols.
- **Runtime:** there is no GNAT runtime. `--RTS` points to a local `rts/` that contains only `system.ads`. `gnat.adc` forbids elaboration code, exception propagation, allocators, finalization, tasking, the secondary stack and floating point.
- **Failed checks:** run-time checks stay on (`-gnato`). A failure calls `__gnat_last_chance_handler`, which the C glue must define and which panics. Validate external input before converting it to a constrained type.
- **Strings** passed to C need an explicit `& ASCII.NUL`.
- **Flags:** kernel objects need `-mcmodel=kernel -mno-red-zone`, no PIC and no FPU/SIMD.
- **Duplicated files:** `system.ads` and `gnat.adc` are identical copies in `hello_ada/`, `range_ada/` and `raid5ee/kernel/`. Change all three together. `raid/` and `module/` use the `hello_ada/` copy. `system.ads` is derived from GNAT and keeps its own license notice.

## Simulator architecture

- **`core/` must pass `make kernel-check`:** no run-time library, no allocation, no large objects on the stack (12 KiB in the kernel) or at package level (they would be in the module file). Large buffers go in `Raid.Memory.Area`, which the caller allocates. It reaches disks only through the `Raid.IO` spec, whose body is supplied by `sim/` or `module/`.
- **Whole disks:** named like `sd1`, opened by `sim/disk_glue.c`. `Store.Check_Unclaimed` must refuse any disk that has partitions, is in use or is not blank; never weaken it. An array is made of files or of whole disks, never both.
- **State:** `Raid.Tables.State` is the whole array. Zones are stored in the metadata; `Slice_Zone`, `Owner` and `Load` are derived from them.
- **Work loop:** `Raid.Engine.Next` picks the next action from the tables alone, `Step` does part of it, `Apply` changes the tables, and `Raid.Data.Commit` makes it take effect. Resuming is just calling `Step` again, and `Plan` runs the same loop without I/O to refuse work that could not finish.
- **Copies in use:** `State.Job` is the action in progress. Stripes before `Job.Saved` are already at the new place, so never use `Zone.Members` for I/O: ask `Raid.Tables.Member_At` or `Raid.Data.Locate`. Call `Touch` before a write and `Make_Right` before using a stripe.
- **Service:** `Raid.Service` wraps reads, writes, flushes and work for an array in use, and takes out disks that fail. `Raid.IO` reports failures in `Take_Failure`. It never records in the tables that too many disks failed.
- **Server:** `sim/server.adb` handles one pud request or one background step at a time; `sim/pud_glue.c` is its C side. Other `raid` commands find it by its socket and run inside it, so they must not assume a fresh process. `serve --cuts` saves copies of the disks as a power loss would leave them, without disturbing the kernel. It must never touch its own device, and must keep running while the device is open.
- **Crash safety:** `Commit` flushes the data before writing metadata, alternating between two copies per disk. In-place writes mark the zone dirty first. `tests/step5.sh` cuts the power at many points; run it after touching this order.
- **Written map:** `Raid.Map` has one bit for each stripe. Unwritten stripes read as zeros and hold garbage on the disks, so never read a stripe without asking the map. Bits go to the disks only after a flush: use `Raid.Data.Flush`, not `Raid.IO.Flush`. `Blank` zones have no map yet; `Open_Zone` makes it.
- **Journal:** `Raid.Journal` holds batches of RAID 5/6 writes; `Raid.Volume.Write_Batch` is the only user. Entries count only for the generation in which they were written, so `Commit` must follow `Recover`. `make journal` also covers copies, dying disks and bad blocks: run it after touching `Data`, `Engine`, `Service`, `Volume`, `Map` or the journal; `build/test_journal ARRAYS SEED` tries more. `raid write` does not use the journal and clears `Journaled`.

## Kernel module

- `module/flexraid_glue.c` owns the device, the disks and one thread. The core is not reentrant: it runs while attaching, then only in that thread. Other code uses `ask`.
- The volume is `flex0`, on top of NetBSD's `dksubr.c`. The thread also paces background work: see `may_work`.
- `Raid.Volume` (core) reads and writes any range of the volume, for the module and for `raid serve`. It keeps the last stripe in memory: call `Forget` after changing zones. Never clear dirty marks after a failed write.
- Changes to an attached array: `sim/in_module.adb` reads the tables from the module, the command edits that copy and shows the result, and `Raid.Service.Prepare_Change` checks the request again. Never trust what the command computed.
- `raid attach` passes disk paths by ioctl; `Raid.Assembly` reads the metadata again and trusts nothing else. `enum flex_result` must match its `Outcome`.
- Name and major number in `devsw_attach` stay bound until a reboot: "flexraid" belongs to `raid serve` (144), "flex" to the module (146).

## Target design

- **Stages:** simulator using ordinary files as disks, then the same core on virtual disks in a VM, then the kernel module. The core (layout, parity, tables, data movement) must stay separate from I/O so that it survives all three.
- **Array:** one type at a time (mirror, RAID 5 or RAID 6), convertible online. Spares are distributed. Zone width is disks minus spares up to a cap (12 by default); a mirror zone is always 2 wide.
- **Mapping:** the volume is a row of slices, each the size of a piece (512 MiB to 2 TiB, by disk size). A slice table maps each slice to a zone and position; a zone table gives the zone's disks, start on each and width. Every zone takes one piece on each disk it uses, so space does not fragment. Blocks are 64 KiB and parity rotates per stripe.
- **Data movement:** grow, shrink and convert share one mechanism: build a new zone in free space, copy the slices, commit by switching the table entry, free the old zone. Old and new zones coexist meanwhile. Permanent slack space guarantees room to move.
- **Crash safety:** the table switch is the commit point, interrupted work resumes, and a dirty region bitmap covers power loss.
