--  Reads and writes of the volume, of any size, and the dirty marks.
--
--  The stripe used last is kept in memory. A write reads whichever is less:
--  the old data and parity, or the rest of the stripe.
with Raid.Tables;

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

   --  The first write to a zone marks it dirty on the disks. After a failure
   --  P and Q of the zone may be wrong, so the mark must stay: do not call
   --  Clean.
   procedure Write
     (S      : in out Tables.State;
      Offset : Disk_Offset;
      Data   : Byte_List;
      Ok     : in out Boolean)
     with Pre => Data'First = 0;

   --  No write is in progress: make them all durable and remove the marks.
   procedure Clean (S : in out Tables.State; Ok : in out Boolean);

   --  Remove the marks from the tables only, when a commit comes next.
   procedure Clear_Marks (S : in out Tables.State; Changed : out Boolean);

end Raid.Volume;
