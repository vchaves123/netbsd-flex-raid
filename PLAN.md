# Flexible RAID for NetBSD: agreed plan

Status (2027-01-02): stage 1, the simulator, is done (see [raid/](raid/README.md)).
Design reference: [architecture slides](docs/flexible-raid-architecture.pptx).
Where the slides differ from this plan, this plan wins.

## Stages
1. Simulate with ordinary files as disks, in a normal program.
2. Same core on virtual disks in the VM, still a normal program.
3. Kernel module (Ada, thin C layer).

Keep the core (layout, parity, tables, data movement) separate from I/O.

## Simulator notes
- Sizes are parameters (e.g. 1 MiB slices instead of 512 MiB).
- A command that prints the block map per disk.
- Blocks tagged with their logical address.
- Inject disk failures and interrupted writes.

## Array as a disk
`raid serve` presents the array to NetBSD as a real disk through pud(4), and it
can be formatted with FFS and mounted. Requests and background work take turns
in one program. The driver in `pud/` is a corrected copy: the one in NetBSD 11.1
can crash or hang the kernel. To shrink, unmount, shrink the file system, then
the array. resize_ffs only shrinks FFSv1.

## Later: shrink while mounted
A goal, not for now: shrink the volume with the file system mounted. FFS cannot
shrink while mounted, so `raid resize` refuses to shrink a device in use. That
refusal is a temporary guard, not part of the design: the core must stay able to
shrink online. Once a file system can do it, the order stays the same: the file
system leaves the end of the volume first, then the array cuts it.

## Power loss with a mounted file system
Tested with simulated power losses while files were written and disks were
added, removed, replaced, rebuilt or the array converted: no file reported as
safe was lost, with and without an FFS log.

Without a journal, while a RAID 5 lacks a disk, a power loss during a write can
corrupt other files of the same stripe, even old ones. Seen in 1 of 160 simulated
power losses without a spare, and in 2 of 180 with one, of which only 20 fell
during the rebuild. Resync cannot help, because the lost block was only in the
parity. The journal below closes this gap.

## Journal area
**Done** in `Raid.Journal`. Each disk has 16 MiB for it, apart from the slack,
which may be in use when the journal is needed. Arrays of files have none unless
`create --journal SIZE` asks for it.

RAID 5 and 6 use it for every write: a power loss may also take a disk with it,
and then a healthy array has the same problem. A mirror does not need it.

- Before writing to a stripe, the disk of its parity gets a copy of the sectors
  that change: the new data and the new parity. RAID 6 does it on the disks of
  both P and Q, because it may still lose one of them.
- Writes that are waiting go together in a batch, with one wait for the disks.
  Only then are the stripes written.
- Batches take turns on two halves of the journal. After a power loss the last
  two are written again, in order. The last one alone is not enough: it may have
  reached the disks before the flush, while the stripes of the one before had not.
- A record has a checksum, the generation of the tables and the number of its
  batch. A batch that lacks a record on a disk that is present never began, and is
  ignored.
- The first idea, saving the XOR of the blocks that do not change, was dropped. It
  depends on what is in the stripe, so it cannot be repeated for two batches.
- Writes by `raid write` do not use it, and are marked so in the tables.
- Cost measured on a RAID 5 of 4 virtual disks: 24 MB/s instead of 35 when
  writing in sequence, and 28 s instead of 20 to copy `/usr/include`.
- `create --journal 0` makes an array without it, for those who prefer speed.
- Later: change it on an existing array, with `full` (the default), `degraded`
  (only stripes that lack a disk) or `off`. The space stays reserved.

Never go on in silence: when an array without a journal starts with unfinished
writes and a missing disk, name the suspect zones and ask for
confirmation. Now the simulator clears the mark without a warning.

A RAID 6 that lacks one disk can name the exact stripes: the lost block computed
from P and from Q differs when a write was cut. That shows the error, but not
which value is right, so it does not replace the journal. With two disks missing
nothing can be compared, and the whole zone is suspect.

## Hot swap
**Done** in the module. NetBSD finds new disks with `scsictl BUS scan any any` and
lets one go with `scsictl BUS detach TARGET LUN`. Both are manual.

- A disk that cannot be written leaves the array at once: its requests end, the
  other disks record that it left, and it is closed. Then the kernel says that it
  can be pulled out. The request that failed is done again without it.
- The spare takes over by itself.
- A block that cannot be read is computed from the others and written again, which
  makes most disks replace it. Only if that fails, or after 256 of them, the disk
  leaves.
- A disk that disappears is a failed disk. A request never waits longer than the
  disk's own driver does.
- When too many disks fail nothing more is written, and the tables do not say that
  they failed. If they were only out of reach, attaching again brings all back.
- `raid replace` puts a new disk in the place of a failed one, or of one that
  still works, while the array is in use. A replaced disk that works loses its
  metadata.
- A new disk is never erased by itself: it always takes the command.
- A new disk may have another name: disks are known by the ID in their metadata.
- Later: serial numbers in `raid status`, so that the right disk is pulled out.

## Stop and start
- Every zone has a dirty mark, saved before its first write and cleared when its
  parity is right. On a normal shutdown the module waits for the writes, flushes
  the disks and clears all marks. Then a disk can be missing on the next start
  without any risk, even without the journal.
- After a sudden stop the journal finishes the writes. Only dirty zones that it
  does not cover are checked: mirrors, and arrays without a journal.
- Record that a disk is missing before the first write without it. When it comes
  back late, the newer tables of the other disks keep it out.

- A mirror of two disks started once with each alone: stop and ask which one is
  right, because each has writes that the other lacks. During the module work.
- After step 5: `raid rejoin` takes back a disk of the same array without
  `wipe`, and only what was written while it was away is rebuilt. A second map,
  one bit for each stripe and in use only while a disk is missing, says what. It
  helps only without a spare.

## Small writes
Done in `Raid.Volume`. Reading only the old data and the old parity is enough: new parity = old parity
XOR old data XOR new data. With 12 disks that is 2 reads instead of 12. When most
of the stripe changes, reading the rest is cheaper; use whichever reads less.

## Experimental phase
The on-disk format may change at any time. Old arrays need not open: wipe the
disks and create them again.

Disks of hundreds of terabytes each must work, in arrays of up to 36. The size of
a piece follows the smallest disk: 128 to 256 pieces, up to 2 TiB each. So the
tables stay small, and disks 2 to 4 times larger can take the place of the first
ones later.

## Immediate creation
**Done** in `Raid.Map`. A map with one bit for each stripe says whether it was ever
written. `create` writes only the tables, and takes about a second.

- A stripe that was never written reads as zeros, without touching the disks.
- The first write to a stripe writes all of it at once, in parallel: the new data,
  zeros in the rest, and the parity. It needs no reads.
- The bit goes to the disks only after the stripe is safe there, and before a
  flush is reported as done. A power loss may leave a bit behind, and then data
  not yet reported as safe reads as zeros again. So no write waits for its bit.
- Each disk holds the map of its own pieces, between the tables and the journal,
  so a zone's map survives the same losses as its data and moves with its pieces.
  It takes 1 KiB for 512 MiB, or 2 MiB for each TiB. Only the parts in use are in
  memory, 2 MiB at most.
- A zone that was never written is marked so in the tables, and has no map yet.
- The map is permanent. Zeroing the rest in the background is an option, off by
  default.
- Rebuilds and moves skip stripes that were never written.
- Later, TRIM of whole stripes only has to clear their bits. Without it, stripes
  of deleted files still count as written, and rebuilds get slower with time.

## Disk interface
**Done.** The volume is the disk `flex0`, also called `/dev/flex-NAME`. NetBSD's
common disk code (dksubr.c) answers the ioctls:

- Partitions: disklabels up to 2 TiB, and wedges with GPT for any size. They are
  found when the array is attached. Tested with a file system of 3.5 TiB.
- Size, sector, alignment to the stripe, disk properties, cache and its flush.
- Statistics, for `iostat`.
- Ejecting and locking make no sense here, and get the error that fixed disks
  give.
- Open: TRIM, which comes with the map of written stripes, and kernel dumps.

## Background work and response time
**Done.** `Raid.Engine.Step` does a little at a time, and `Raid.Service` runs it
between requests.

- Chunks of 1 MiB on each disk. A chunk of one block would cost a hard disk most
  of its time in moves of the head.
- Requests come first. A token bucket gives background work a minimum: it fills at
  10 MB/s for each disk, and a chunk takes its size out of it. With requests
  waiting, a chunk is done only when there is credit. The bucket is small, so that
  a busy period is not followed by a long burst.
- With no request for 50 ms it runs without a limit.
- `raid rate` changes the minimum and a maximum (none by default) while in use.
- Requests to the disks for background work have a lower priority.
- The tables record what is being copied and how far it is, every 1024 stripes
  (64 MiB on each disk). What is before that mark is already in use at the new
  place, and only there; the rest is still at the old one. So a power loss does not
  start the step again, and nothing has to be written twice. A write between the
  mark and the last stripe copied goes to the old place, and is copied again.
- After a power loss the copies of a mirror, and the parity of zones without a
  journal, are made right in the background too. A stripe used before that is made
  right first, so what was read never changes when a disk is lost later.

Measured on a RAID 5 of 4 virtual disks, reading 4 KiB at random: 1.2 ms on average
without background work and 3.2 ms during a rebuild, 64 ms at worst. With a minimum
that the disks cannot reach (40 MB/s), each request waits for a chunk: 55 ms. A
rebuild alone runs at about 20 MB/s on each disk, because it reads one stripe at a
time; reading several ahead is the way to make it faster.

## Next step
The kernel module, on real disks. pud(4) was only a quick way to get a device:
`pud/` and `raid serve` stay as they are. The simulator stays too, because it
tests power losses without risk.

1. The `raid` command accepts real disks, still without a module. **Done.**
2. Module that only reads: finds the disks, shows the device, unloads cleanly.
   **Done** (`module/`).
3. Writes: FFS on the device, the journal, immediate creation, large disks, pauses
   in background work and the disk interface. **Done.**
4. Disk errors: the disk leaves the array and the spare takes over. **Done.**
5. Online changes with the file system mounted: add, remove, convert, set and a
   larger volume. **Done.** The command shows the change and sends it; the module
   checks all of it again. The disk `flex0` gets its new size by itself at the end.
   A smaller volume still needs the device closed.

**Next**, from the sections above: `raid rejoin`, changing the journal of an array,
TRIM, and reading several stripes ahead.

The first version has one array and handles one request at a time. The core stays
the same; a thin C layer does the disk access and the device, a kernel thread
does the background work, and the `raid` command sends requests to the module.

## Zone width
- RAID 5 and 6: computed (disks minus spares) up to a configurable cap, 12 by
  default. Beyond the cap, width stays fixed and new disks only receive moved
  pieces.
- Mirror: always 2, one copy on each of two disks, with any number of disks in
  the array, odd or even. Pairs are mixed across the disks. Usable space is
  (disks minus spares) / 2. Adding disks only moves pieces.

## Hot spares
0 to 3, chosen by the user and distributed. Warn below 1 per 12 disks (rounded
up); never change the count automatically. Added disks become data unless the
add command raises the spare count. If every added disk goes to spare, the width
stays the same and only some pieces move. Spares work the same way for all three
types.

## Disks and names
- Every array has a name, used by all commands.
- The same commands take ordinary files (simulator) or devices (NetBSD). Only
  the I/O layer knows the difference.
- A disk is recognized by the ID in its header, never by file or device name.
- The simulator finds an array by reading the headers of the files in the current
  directory, or in the one given with `--dir`.

## Creating an array
`raid create data --type raid6 --spares 1 disk0.img disk1.img ...`
- `--type` is required: mirror, raid5 or raid6.
- `--spares` defaults to 1 per 12 disks (rounded up), `--max-width` to 12.
- Shows a summary and asks for confirmation. `--yes` works as in add.
- Refuses, changing nothing: too few disks (2, 3 or 4 by type, plus spares),
  more than 36, a repeated disk, or a disk that belongs to another array, even
  with `--yes`.
- When only the spares make the disk count too low, the error says how to fix it:
  `use --spares 0 or add 1 disk`.
- Reusing a disk from an old array requires `raid wipe disk3.img` first. Wipe
  asks for confirmation (`--yes` skips it).
- The smallest disk sets the size used. The summary reports the unused excess.

## Adding disks and failures
- At most 36 disks per array.
- One add command takes a list of disks and starts the reorganization at once,
  a single pass for the whole list. Example:
  `raid add data disk8.img disk9.img --spares 2`.
- `--spares N` is the resulting total, not an increment. Without it, the count
  does not change.
- Before starting, add shows disks, spares, width, capacity (before and after)
  and the work involved, then asks for confirmation.
- `--yes` skips the confirmation, for scripts. It does not skip safety checks.
  Without a terminal and without `--yes`, the command fails and changes nothing.
- Refuses a disk that is too small or belongs to another array.
- When a disk fails, rebuilding into the spare space starts immediately, with
  no command. If a reorganization is running, it pauses, the rebuild goes first,
  and then it resumes by itself.

## Inspecting an array
Read-only commands.
- `raid status data`: type, width, spares, state with progress, capacity, one
  line per disk, and how many more failures the array survives right now.
- `raid map data`: one column per disk, one row per piece, showing the zone
  (`Z0`), spare (`sp`), slack (`sl`), free space (`--`) or failed disk (`XX`) at
  each place.
- `raid map data --zone 0`: one row per stripe, showing numbered data, P and Q
  blocks (`D0`, `P0`, `Q0`), and `--` for a disk the zone does not use.
- `--disks 0-11` limits the map to some disks. Each row stays on one line.

## Failing and replacing a disk
- `raid fail data disk3.img` simulates a disk failure and starts the rebuild.
- Each lost piece is rebuilt on a disk that does not already hold that zone.
- `raid replace data disk3.img disk8.img` shows a summary, asks for confirmation
  (`--yes` skips it) and copies the rebuilt pieces to the new disk, which frees
  the spare. Without a spare, it rebuilds straight onto the new disk.
- Replace also works on a disk that has not failed, copying from it directly so
  that protection is never reduced.
- Refuses a disk that is too small or belongs to another array.
- Simulator only: `--steps N` stops the work after N pieces, to inspect it or
  inject another failure. `raid resume data` continues.

- While a disk is failed, add, remove, convert and set are refused until replace
  restores it. A reorganization already running still resumes after the rebuild.

## Changing settings
`raid set data --spares 2` changes the spare count without adding disks;
`--max-width` works the same way. It shows a summary, asks for confirmation
(`--yes` skips it) and refuses if the volume does not fit in the result.

## Volume size
- If the volume uses the whole capacity, it grows by itself when an operation
  that adds capacity finishes. Growing the file system is up to the user.
- If the user chose a smaller size with `raid resize`, that size is kept.

## Writing data (simulator only)
`raid write data --offset 0 --length 10M` writes blocks tagged with their own
logical address. `raid write data --all` fills the volume. `raid check` uses the
tags to verify placement.

## Slack
- 2 pieces per disk by default, set with `--slack` at creation.
- Tested with the simulator's planner on 17,844 changes of a full volume (2 to 20
  disks, all types, some cases up to 36, 9 pieces per disk plus slack): 2, 3 and
  4 always have enough room, 1 gets stuck in 13 cases. This is a test, not a
  proof.
- Before moving data, compute whether the whole operation can finish. If not,
  refuse and change nothing.

## Shrinking and converting
- `raid resize data --size 24M` sets the volume size. It warns that the file
  system must be shrunk first, which the RAID cannot verify, and asks for
  confirmation.
- `raid remove data disk6.img disk7.img` moves the data off the listed disks and
  releases them.
- `raid convert data --type raid5` changes the array type. The summary warns when
  protection drops.
- Remove and convert show a summary and ask for confirmation. Both refuse if the
  volume does not fit in the result, even with `--yes`.

## Testing power loss (simulator only)
- `--crash-after N` kills the program abruptly after N writes, with no cleanup,
  unlike `--steps`. `raid resume data` then continues.
- `raid check data` reads everything and verifies that each block is in the right
  place and that P and Q match.

## Last in the queue: CPU use
After everything else in this plan, in this order:

1. Leave the kernel's global lock, which the module has only because it is the
   default for drivers. It has locks of its own. To check first: opening and
   closing disks in the thread, attach and detach, loading and unloading.
2. One thread does everything, so a rebuild of a wide RAID 6 on fast disks may be
   limited by one CPU. Measure it, then go from simple to complex: vector
   instructions for the parity; other CPUs that only compute parity, without
   touching tables or disks; several zones rebuilt at once, only if the others
   are not enough.

## Existing experiments
- hello_ada/, range_ada/: Ada modules proven in the kernel (NetBSD 11.1 test VM).
- raid5ee/: early Ada model, outdated by the current design.
