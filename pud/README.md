# Corrected pud(4)

pud(4), the pass-to-userspace device of NetBSD, lets a program act as a disk.
This is the driver of NetBSD 11.1 (`pud.c` 1.11, `pud_dev.c` 1.8) with fixes for
problems found by reading it. The original files carry their own license.

## Changes

1. Closing `/dev/pud` without registering a device no longer tries to detach one,
   which accessed invalid memory.
2. Discard, dump, stop and tty have entries. The kernel called a null pointer on
   discard.
3. The server is notified without holding the mutex that kqueue needs.
4. A response that is too long fails the request. It was left waiting forever.
5. The module no longer attaches an unused device, and only one server can be
   registered at a time, so closing always detaches the right one.
6. Raw reads and writes are split into 64 KiB requests. Their whole size was
   allocated in the kernel.
7. A failed block request reports that nothing was transferred.
8. A registration that is too short is refused.
9. `DIOCGPARTINFO` returns its answer. Without it an FFS with a log cannot be
   mounted.

Requests are also queued without a gap in which the server could disappear.

## Use

    make
    modload ./pud.kmod
    sh tests/run.sh         # as root, in a disposable machine

The module cannot be unloaded, only removed by a reboot.

## Known limits

- putter(4), which is part of the kernel, ignores registration errors. A server
  must open its device to find out if it was registered.
- Killing the server while a file system is mounted on it may hang or crash the
  kernel.
- With very little free memory, the kernel may wait for a server that needs
  memory itself.
