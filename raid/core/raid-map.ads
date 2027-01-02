--  The map of stripes that were written. All others read as zeros, whatever
--  is on the disks, so an array can be used as soon as it is created.
--
--  Each disk keeps one bit for each stripe of each of its pieces, so all disks
--  of a zone hold the same. A zone that is Blank has no written stripe, and no
--  map on the disks yet.
--
--  The first write to a stripe writes all of it. Its bit goes to the disks
--  only when the stripe is safe there. So a bit that is found set is always
--  true, and one that a power loss left behind only means that data not yet
--  reported as safe reads as zeros again.
with Raid.Tables;

package Raid.Map is

   Sector_Bytes   : constant := 512;
   Sector_Stripes : constant := Sector_Bytes * 8;
   type Sector is array (0 .. Sector_Bytes / 8 - 1) of U64;

   --  Parts of the map in memory.
   Cache_Size : constant := 4096;
   type Tag is record
      Valid   : Boolean;
      --  Has bits that are not on the disks.
      Pending : Boolean;
      Zone    : Zone_Id;
      Number  : Natural;
   end record;
   type Tag_List is array (0 .. Cache_Size - 1) of Tag;
   type Sector_List is array (0 .. Cache_Size - 1) of Sector;

   --  Sectors for one piece, and blocks for the whole map of a disk. It comes
   --  after the first copy of the metadata.
   function Piece_Sectors (Piece_Blocks : Positive) return Positive is
     ((Piece_Blocks + Sector_Stripes - 1) / Sector_Stripes);
   function Area_Blocks (Piece_Blocks : Positive) return Positive is
     (Positive
        ((Disk_Offset (Piece_Sectors (Piece_Blocks)) * Max_Pieces
          * Sector_Bytes + Block_Bytes - 1) / Block_Bytes));

   --  Call when an array is opened, and after the zones change. Bits that
   --  were not saved are lost.
   procedure Forget;

   procedure Get
     (S : Tables.State; Id : Zone_Id; Stripe : Natural;
      Written : out Boolean; Ok : in out Boolean);

   --  The first written stripe from From to Limit - 1, or Limit.
   procedure Next_Written
     (S : Tables.State; Id : Zone_Id; From, Limit : Natural;
      Stripe : out Natural;
      Ok : in out Boolean);

   --  The stripe was written, maybe only to the caches of the disks. No
   --  request may be in progress.
   procedure Mark
     (S : Tables.State; Id : Zone_Id; Stripe : Natural;
      Ok : in out Boolean);

   --  Flush the disks and write the bits that they lack. The bits are safe
   --  only after another flush.
   procedure Save (S : Tables.State; Ok : in out Boolean);

   --  Prepare the map of a blank zone on its disks.
   procedure Clear
     (S : Tables.State; Id : Zone_Id; Ok : in out Boolean);

   --  Write the map of a zone for a new piece of it.
   procedure Copy
     (S : Tables.State; Id : Zone_Id; To : Slot; Piece : Piece_Id;
      Ok : in out Boolean);
   procedure Put
     (S : Tables.State; Disk : Slot; Piece : Piece_Id; Number : Natural;
      Item : Sector; Ok : in out Boolean);

   --  After a power loss: bits that reached some of the disks go to all.
   procedure Reconcile
     (S : Tables.State; Id : Zone_Id; Ok : in out Boolean);

end Raid.Map;
