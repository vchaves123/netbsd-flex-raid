--  Reads and writes array contents: blocks, parity and metadata.
with Raid.Tables;

package Raid.Data is

   type Stripe_Buffer is array (Column) of Block;

   function Block_Offset
     (S : Tables.State; M : Tables.Member; Stripe : Natural)
      return Disk_Offset
   is
     (Meta_Bytes
      + (Disk_Offset (M.Piece) * Disk_Offset (S.Piece_Blocks)
         + Disk_Offset (Stripe)) * Block_Bytes);

   --  Write the next generation of the metadata to every working disk. What
   --  was written before is made durable first. This is the moment a table
   --  change takes effect.
   procedure Commit (S : in out Tables.State; Ok : in out Boolean);

   --  Write the current generation again to one disk that missed it.
   procedure Refresh
     (S : Tables.State; Disk : Slot; Ok : in out Boolean);

   --  Fill a zone with zeros, which also makes P and Q right.
   procedure Zero_Zone
     (S : Tables.State; Id : Zone_Id; Ok : in out Boolean);

end Raid.Data;
