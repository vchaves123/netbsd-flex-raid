--  Reads and writes array contents: blocks, parity and metadata.
with Raid.Parity;
with Raid.Tables;

package Raid.Data is

   --  A whole stripe: data in volume order, then P and Q.
   type Stripe is record
      Data : Parity.Block_List;
      P, Q : Block;
   end record;

   --  Where a block of the volume is.
   type Place is record
      Zone   : Any_Zone;
      Stripe : Natural;
      Index  : Column;
   end record;

   function Locate
     (S : Tables.State; Slice : Slice_Id; Offset : Natural) return Place
     with Pre => S.Slice_Zone (Slice) /= None
                 and then Offset < S.Piece_Blocks;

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

   --  Read a stripe, recomputing what was lost. Matches is False when the P
   --  or Q on the disks disagree with the data. P and Q in the buffer are
   --  always the right ones for the data.
   procedure Read_Stripe
     (S       : Tables.State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Matches : out Boolean;
      Ok      : in out Boolean)
     with Pre => not Tables.Dead (S.Zones (Id));

   --  Compute P and Q and write the data blocks of Changed plus P and Q.
   --  Columns without a working disk are skipped.
   procedure Write_Stripe
     (S       : Tables.State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Changed : Parity.Lost_List;
      Ok      : in out Boolean);

end Raid.Data;
