--  Reads and writes array contents: blocks, parity and metadata.
with Raid.Map;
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

   --  A disk holds: metadata, map, journal, pieces, and the metadata again.
   function Journal_Offset (S : Tables.State) return Disk_Offset is
     (Meta_Bytes
      + Disk_Offset (Map.Area_Blocks (S.Piece_Blocks)) * Block_Bytes);

   function Block_Offset
     (S : Tables.State; M : Tables.Member; Stripe : Natural)
      return Disk_Offset
   is
     (Journal_Offset (S) + Disk_Offset (S.Journal_Blocks) * Block_Bytes
      + (Disk_Offset (M.Piece) * Disk_Offset (S.Piece_Blocks)
         + Disk_Offset (Stripe)) * Block_Bytes);

   --  Write the next generation of the metadata to every working disk. What
   --  was written before is made durable first. This is the moment a table
   --  change takes effect.
   procedure Commit (S : in out Tables.State; Ok : in out Boolean);

   --  Write the current generation again to one disk that missed it.
   procedure Refresh
     (S : Tables.State; Disk : Slot; Ok : in out Boolean);

   --  Return when everything written so far would survive a power loss.
   procedure Flush (S : Tables.State; Ok : in out Boolean);

   --  Mark a zone dirty, before a write to it. Commit must come next.
   procedure Open_Zone
     (S : in out Tables.State; Id : Zone_Id; Ok : in out Boolean);

   --  Read a stripe, recomputing what was lost. Matches is False when the P
   --  or Q on the disks disagree with the data. P and Q in the buffer are
   --  always the right ones for the data. Stripes that were never written are
   --  zeros.
   procedure Read_Stripe
     (S       : Tables.State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Matches : out Boolean;
      Ok      : in out Boolean);

   --  Read one block of the volume, recomputing it if its disk was lost.
   procedure Read_Logical
     (S      : Tables.State;
      Slice  : Slice_Id;
      Offset : Natural;
      Item   : out Block;
      Ok     : in out Boolean)
     with Pre => S.Slice_Zone (Slice) /= None
                 and then Offset < S.Piece_Blocks;

   --  Compute P and Q and write the data blocks of Changed plus P and Q.
   --  Columns without a working disk are skipped. The first write to a stripe
   --  writes all of it.
   procedure Write_Stripe
     (S       : Tables.State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Changed : Parity.Flag_List;
      Ok      : in out Boolean);

   --  Copy the next stripes of the job in the tables, at most Count of them
   --  that hold data, and advance its Copied. Only the part after Saved is
   --  written, which nobody uses yet, or wrong P and Q.
   Most_Copied : constant := 64;
   procedure Advance
     (S : in out Tables.State; Count : Positive; Ok : in out Boolean)
     with Pre => S.Job.Active and then Count <= Most_Copied;

   --  Call before using a stripe. In a stale zone its copies may differ, or P
   --  and Q be wrong: make them right now, so that losing a disk later does
   --  not change what was read.
   procedure Make_Right
     (S : Tables.State; Id : Zone_Id; Number : Natural; Ok : in out Boolean);

   --  Call before a write to a block. The job must copy it again.
   procedure Touch
     (S : in out Tables.State; Slice : Slice_Id; Offset : Natural;
      Where : Place);

   --  A new zone with these slices would be blank.
   function Blank_Slices
     (S : Tables.State; Slices : Tables.Slice_List) return Boolean;

   --  A block of a disk cannot be read. Compute it from the others and write
   --  it again. Useless: there is not enough left to compute it. Fixed: it can
   --  be read now.
   procedure Repair
     (S : Tables.State; Disk : Slot; Offset : Disk_Offset;
      Fixed, Useless : out Boolean);

end Raid.Data;
