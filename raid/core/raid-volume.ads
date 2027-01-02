--  Reads and writes of the volume, of any size, and the dirty marks.
--
--  The stripe used last is kept in memory. A write reads whichever is less:
--  the old data and parity, or the rest of the stripe. Arrays with a journal use
--  it for every write, except in mirrors.
with Raid.Tables;
with System;

package Raid.Volume is

   --  Call before the first use of an array.
   procedure Start;

   --  Call whenever something else writes to the array or changes its zones.
   procedure Forget;

   function Size (S : Tables.State) return Disk_Offset is
     (Disk_Offset (S.Current.Slices) * Disk_Offset (S.Piece_Blocks)
      * Block_Bytes);

   procedure Read
     (S      : Tables.State;
      Offset : Disk_Offset;
      Data   : in out Byte_List;
      Ok     : in out Boolean)
     with Pre => Data'First = 0;

   --  A write of at most one block in size, which may touch two.
   type Request is record
      Offset : Disk_Offset;
      Length : Natural;
      Data   : System.Address;
   end record
     with Convention => C;
   type Request_List is array (Natural range <>) of Request;

   --  How many requests Write_Batch takes at once.
   function Batch_Limit (S : Tables.State) return Positive;

   --  Writes that share a stripe are joined, and so are their waits for the
   --  journal. The first write to a zone marks it dirty on the disks. After a
   --  failure P and Q of the zones may be wrong, so the marks must stay: do
   --  not call Clean.
   procedure Write_Batch
     (S    : in out Tables.State;
      List : Request_List;
      Ok   : in out Boolean)
     with Pre => List'First = 0 and then List'Length <= Batch_Limit (S);

   --  One write of any size.
   procedure Write
     (S      : in out Tables.State;
      Offset : Disk_Offset;
      Data   : Byte_List;
      Ok     : in out Boolean)
     with Pre => Data'First = 0;

   --  Finish the writes that a power loss interrupted, with the journal.
   --  Zones that it does not cover become stale, and background work makes them
   --  right. When Changed, the tables must be committed.
   procedure Recover
     (S : in out Tables.State; Changed : out Boolean; Ok : in out Boolean);

   --  No write is in progress: make them all durable and remove the marks.
   procedure Clean (S : in out Tables.State; Ok : in out Boolean);

   --  Remove the marks from the tables only, when a commit comes next.
   procedure Clear_Marks (S : in out Tables.State; Changed : out Boolean);

end Raid.Volume;
