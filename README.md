# netbsd-flex-raid

A study project: a flexible software RAID for NetBSD (mirror, RAID 5 and RAID 6
with distributed spare, online grow, shrink and conversion), with kernel code
written in Ada on top of a thin C layer.

**Status:** a simulator that uses ordinary files as disks is working,
and it can present the array as a real disk, formatted with FFS and mounted.
A kernel module runs the same core on real disks; it is only for tests so far.

This is a learning project and is not affiliated with the NetBSD Foundation.

See [PLAN.md](PLAN.md) for the agreed plan and the
[architecture slides](docs/flexible-raid-architecture.pptx) for the design under
discussion.

## Contents

| Directory | What it is |
|---|---|
| `raid/` | The RAID core and its [simulator](raid/README.md) |
| `module/` | The [kernel module](module/README.md): the same core on real disks |
| `pud/` | [Corrected copy](pud/README.md) of the NetBSD driver that lets a program act as a disk |
| `hello_c/` | Minimal kernel module in C, to validate the build environment |
| `hello_ada/` | Minimal kernel module in Ada with a C layer |
| `range_ada/` | Shows an Ada range check failing inside the kernel |
| `raid5ee/` | Early RAID 5EE model in Ada. **Outdated:** it does not match the current design |

## Building the modules

Tested on NetBSD 11.1/amd64 with the kernel sources in `/usr/src` and the
`gcc14-gnat` package. In a module directory:

    make
    modload ./hello_ada.kmod
    modunload hello_ada

**Warning:** `range_ada` panics the kernel on purpose when loaded with a value
outside 0 .. 7. Use it only in a disposable virtual machine.

## License

BSD 2-Clause (see [LICENSE](LICENSE)), except the `system.ads` files, derived
from GNAT, and the driver in `pud/`, from NetBSD. They carry their own license
notices.
