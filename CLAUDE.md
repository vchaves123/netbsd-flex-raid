# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project status: read first

netbsd-flex-raid is a study project: a flexible software RAID for NetBSD with kernel code in Ada on top of a thin C layer. The RAID itself is **not implemented**. `PLAN.md` says the project is in architecture discussion only: **do not code until asked**. Check its status line and "Next step" before proposing work.

The current design is in `docs/flexible-raid-architecture.pptx` (`PLAN.md` holds the stages and open items). `raid5ee/` is an early model that **does not match that design**; do not treat it as the base or the specification.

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

Model (in `raid5ee/`; override `GNAT_BIN` for another toolchain location):

    make test            # build and run the tests as an ordinary program
    make kernel-check    # compile under kernel restrictions, list undefined symbols

The tests are one program, `tests/test_model.adb`, with no option to run a single test. There is no separate lint step: warnings are errors (`-gnatwa -gnatwe`).

## Ada in the kernel

- **Split:** each Ada module has a `*_glue.c` that owns `MODULE()`, the `modcmd` handler and wrappers for kernel macros and variadic functions (such as `printf`), which Ada cannot import directly. Ada exports and imports plain C-convention symbols.
- **Runtime:** there is no GNAT runtime. `--RTS` points to a local `rts/` that contains only `system.ads`. `gnat.adc` forbids elaboration code, exception propagation, allocators, finalization, tasking, the secondary stack and floating point.
- **Failed checks:** run-time checks stay on (`-gnato`). A failure calls `__gnat_last_chance_handler`, which the C glue must define and which panics. Validate external input before converting it to a constrained type.
- **Strings** passed to C need an explicit `& ASCII.NUL`.
- **Flags:** kernel objects need `-mcmodel=kernel -mno-red-zone`, no PIC and no FPU/SIMD.
- **Duplicated files:** `system.ads` and `gnat.adc` are identical copies in `hello_ada/`, `range_ada/` and `raid5ee/kernel/`. Change all three together. `system.ads` is derived from GNAT and keeps its own license notice.

## Target design

- **Stages:** simulator using ordinary files as disks, then the same core on virtual disks in a VM, then the kernel module. The core (layout, parity, tables, data movement) must stay separate from I/O so that it survives all three.
- **Array:** one type at a time (mirror, RAID 5 or RAID 6), convertible online. Spares are distributed. Zone width is computed as disks minus spares, not fixed.
- **Mapping:** the volume is a row of 512 MiB slices. A slice table maps each slice to a zone and position; a zone table gives the zone's disks, start on each and width. Every zone takes 512 MiB on each disk it uses, so space does not fragment. Blocks are 64 KiB and parity rotates per stripe.
- **Data movement:** grow, shrink and convert share one mechanism: build a new zone in free space, copy the slices, commit by switching the table entry, free the old zone. Old and new zones coexist meanwhile. Permanent slack space guarantees room to move.
- **Crash safety:** the table switch is the commit point, interrupted work resumes, and a dirty region bitmap covers power loss.
