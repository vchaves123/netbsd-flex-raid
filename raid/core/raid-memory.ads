--  Working memory of the core, too large for the stack. Whoever uses the core
--  allocates it, filled with zeros, and sets Area before the first call.
with Raid.Data;
with Raid.Map;
with Raid.Tables;

package Raid.Memory is

   --  A zone with a piece on the first disk that could move to the second.
   type Edges is array (Slot, Slot) of Any_Zone;

   type Block_Pool is array (Natural range <>) of Block;

   --  Blocks of a batch of writes: the data, and P and Q of each stripe.
   Pool_Blocks : constant := 3 * 32;
   --  The same batch in the journal, at most: two blocks for each block of
   --  data, twice for RAID 6, and the headers.
   Log_Blocks  : constant := 4 * 32 + 2;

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
      Pool        : Block_Pool (0 .. Pool_Blocks - 1);
      Log         : Block_Pool (0 .. Log_Blocks - 1);
      --  Never written.
      Zero        : Block;
      --  Used by Raid.Map.
      Map_Tags    : Raid.Map.Tag_List;
      Map_Data    : Raid.Map.Sector_List;
      Map_Single  : Raid.Map.Sector;
      Map_Union   : Raid.Map.Sector;
      --  The map of a zone that is being built.
      New_Map     : Raid.Map.Sector;
      --  Tables to try a plan on, or read from a disk while assembling.
      Trial    : Tables.State;
      Edge     : Edges;
   end record;

   type Buffers_Access is access all Buffers;

   Area : Buffers_Access;

end Raid.Memory;
