# Flexible RAID for NetBSD: agreed plan

Status (2027-01-01): architecture discussion only. Do not code until asked.
Design reference: [architecture slides](docs/flexible-raid-architecture.pptx).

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

## Open items
Background rate, slack size, disk count limit, NetBSD integration, admin commands.

## Existing experiments
- hello_ada/, range_ada/: Ada modules proven in the kernel (NetBSD 11.1 test VM).
- raid5ee/: early Ada model, outdated by the current design.
