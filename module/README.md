# flexraid kernel module

The RAID core of `raid/core` inside the NetBSD kernel, on whole disks. **For now
it only reads:** it finds the disks, shows the array as a disk and never writes.

## Build and use

    make                            # here, and in ../raid
    modload ./flexraid.kmod
    cd ../raid
    ./raid attach data              # an array created on whole disks
    mount -t ffs -r /dev/flex-data /mnt
    umount /mnt
    ./raid detach data
    modunload flexraid

While the array is attached its disks belong to the module, so the commands that
change the array are refused. Lost disks are recomputed from the others.

`attach` refuses an array when too many disks are missing, when a disk is missing
and there are unfinished writes, or when its disks were used in two halves, each
without the other.

## Test

With the corrected `pud` module loaded, as root, from `raid/`. **Erases the
disks:**

    sh ../module/tests/run.sh sd1 sd2 sd3 sd4 sd5 sd6 sd7 sd8

## Structure

| File | Contents |
|---|---|
| `flexraid_glue.c` | Device, disks, requests, and the thread that runs the core |
| `flexraid_core.ad?` | What the C layer calls |
| `raid-io.adb` | How the core reaches the disks |
| `flexraid_io.h` | Requests from the `raid` command |

About 11 MB of kernel memory is used while an array is attached, none otherwise.
One array, and one request at a time.
