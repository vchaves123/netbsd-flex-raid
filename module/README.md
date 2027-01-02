# flexraid kernel module

The RAID core of `raid/core` inside the NetBSD kernel, on whole disks. The array is
an ordinary disk for the system: it takes GPT and wedges, disklabels, `iostat`,
`dkctl` and any file system. **Experimental: do not trust it with data yet.**

## Build and use

    make                            # here, and in ../raid
    modload ./flexraid.kmod
    cd ../raid
    ./raid attach data              # an array created on whole disks
    gpt create flex0                # the volume is flex0, or /dev/flex-data
    gpt add -t ffs -l files flex0
    newfs -O 2 /dev/rdk3            # the wedge that gpt printed
    mount -t ffs NAME=files /mnt
    umount /mnt
    ./raid detach data
    modunload flexraid

Without partitions, `newfs -I -O 2 /dev/rflex-data` takes the whole volume.

## While it is in use

    ./raid status data
    ./raid fail data sd3            # take a disk out
    ./raid replace data sd3 sd9     # a new one in its place
    ./raid rate data --min 20 --max 100

- A disk that fails leaves the array, and the kernel log says that it can be pulled
  out. The spare takes over by itself. Sectors that cannot be read are computed from
  the other disks and written again.
- Requests come before background work, which gets at least the minimum speed on
  each disk (10 MB/s) and more when nobody uses the array.
- After too many failures nothing more is written until the array is attached
  again.
- `add`, `remove`, `convert`, `set` and `resize` work as well, with the file system
  mounted. Only a smaller volume needs the device closed.

Zones with writes in progress are marked on the disks. The marks are removed after
five seconds without writes, and when the device is closed. After a power loss
`attach` finishes the interrupted writes of RAID 5 and 6 with the journal, even if
a disk was lost too. Mirrors have no journal: the two copies of marked zones are
made equal again in the background.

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
| `tests/break.c` | Makes a disk fail, for the tests |

About 11 MB of kernel memory is used while an array is attached, none otherwise.
One array, and one request at a time.
