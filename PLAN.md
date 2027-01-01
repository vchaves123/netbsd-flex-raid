# Flexible RAID for NetBSD: agreed plan

Status (2027-01-01): architecture discussion only. Do not code until asked.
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

## Next step (no code)
Define what the simulator must let the user do: commands and their output.

## Zone width
Computed (disks minus spares) up to a configurable cap, 12 by default. Beyond
the cap, width stays fixed and new disks only receive moved pieces.

## Hot spares
0 to 3, chosen by the user and distributed. Warn below 1 per 12 disks (rounded
up); never change the count automatically. When a disk is added, ask whether it
becomes data or spare. As spare, the width stays the same and only some pieces
move.

## Adding disks and failures
- At most 36 disks per array.
- One add command takes a list of disks and starts the reorganization at once,
  a single pass for the whole list.
- When a disk fails, rebuilding into the spare space starts immediately, with
  no command.

## Open items
Background rate, slack size, NetBSD integration, admin commands.

## Existing experiments
- hello_ada/, range_ada/: Ada modules proven in the kernel (NetBSD 11.1 test VM).
- raid5ee/: early Ada model, outdated by the current design.
