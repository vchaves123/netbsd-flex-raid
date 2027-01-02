--  Working memory of the core, too large for the stack. Whoever uses the core
--  allocates it, filled with zeros, and sets Area before the first call.
with Raid.Data;
with Raid.Tables;

package Raid.Memory is

   --  A zone with a piece on the first disk that could move to the second.
   type Edges is array (Slot, Slot) of Any_Zone;

   type Buffers is limited record
      Meta     : Meta_Buffer;
      --  P and Q as found on the disks.
      Disk_P   : Block;
      Disk_Q   : Block;
      --  The stripe being read, and the one being written.
      Source   : Raid.Data.Stripe;
      Output   : Raid.Data.Stripe;
      Transfer : Block;
      --  Used by Raid.Volume: the last stripe, the last block read, and how
      --  a block changed.
      Held        : Raid.Data.Stripe;
      Single      : Block;
      Delta_Block : Block;
      --  Tables to try a plan on, or read from a disk while assembling.
      Trial    : Tables.State;
      Edge     : Edges;
   end record;

   type Buffers_Access is access all Buffers;

   Area : Buffers_Access;

end Raid.Memory;
