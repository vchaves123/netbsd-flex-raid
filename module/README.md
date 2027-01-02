# flexraid kernel module

The RAID core of `raid/core` inside the NetBSD kernel, on whole disks. It shows the
array as a disk that can be formatted and mounted. **Only for tests so far:** a
disk that fails in use is not replaced by the spare yet.

## Build and use

    make                            # here, and in ../raid
    modload ./flexraid.kmod
    cd ../raid
    ./raid attach data              # an array created on whole disks
    newfs -O 2 /dev/rflex-data
    mount -t ffs /dev/flex-data /mnt
    umount /mnt
    ./raid detach data
    modunload flexraid

While the array is attached its disks belong to the module, so the commands that
change the array are refused. Lost disks are recomputed from the others. After
an error while writing, nothing more is written until the array is attached again.

Zones with writes in progress are marked on the disks. The marks are removed after
five seconds without writes, and when the device is closed. After a power loss
`attach` finishes the interrupted writes of RAID 5 and 6 with the journal, even if
a disk was lost too. Mirrors have no journal: the two copies of marked zones are
made equal again, which can take minutes.

`attach` refuses an array when too many disks are missing, when a disk is missing
and there are unfinished writes that the journal does not cover, or when its disks were used in two halves, each
without the other.

## Test

As root, from `raid/`. **Erases the disks:**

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
