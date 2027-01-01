--  RAID 5EE (distributed parity and distributed spare) volume model.
--
--  Terminology:
--    Chunk   smallest unit placed on one disk (64 KiB)
--    Stripe  one chunk on each member disk of a zone
--    Zone    1 GiB of volume data stored as a small RAID 5EE array with its
--            own list of member disks
--    Segment fixed 16 MiB piece of a disk. A zone owns a few segments on
--            each of its disks, not necessarily contiguous ones, so free
--            space never fragments.
--
--  Every zone holds the same amount of data whatever its width. A zone can
--  therefore move to a different set of disks without affecting the others.
package Raid5ee
  with Pure, SPARK_Mode
is
   Sector_Bytes  : constant := 512;
   Chunk_Sectors : constant := 128;
   Zone_Chunks   : constant := 16_384;

   Max_Disks : constant := 16;
   Min_Width : constant := 4;
   Max_Zones : constant := 2 ** 20;

   type Disk_Index is range 0 .. Max_Disks - 1;

   --  Number of member disks in a zone, and position of one of them.
   type Zone_Width is range Min_Width .. Max_Disks;
   type Column is range 0 .. Max_Disks - 1;

   type Zone_Id is range 0 .. Max_Zones - 1;

   --  Data chunk position inside a zone and inside the whole volume.
   type Zone_Chunk is range 0 .. Zone_Chunks - 1;
   type Volume_Chunk is range 0 .. Max_Zones * Zone_Chunks - 1;

   --  The narrowest zone has two data columns and is the longest one.
   Max_Zone_Stripes : constant := Zone_Chunks / (Min_Width - 2);
   type Zone_Stripe is range 0 .. Max_Zone_Stripes - 1;
   type Stripe_Count is range 1 .. Max_Zone_Stripes;

   --  Chunk position and size of a disk, both counted in chunks.
   Max_Disk_Chunks : constant := 2 ** 40;
   type Disk_Chunk is range 0 .. Max_Disk_Chunks - 1;
   type Disk_Size is range 0 .. Max_Disk_Chunks;

   Segment_Chunks : constant := 256;
   Max_Column_Segments : constant := Max_Zone_Stripes / Segment_Chunks;

   --  Position of a segment inside a zone column, and on a disk.
   type Segment_Index is range 0 .. Max_Column_Segments - 1;
   type Segment_Id is range 0 .. Max_Disk_Chunks / Segment_Chunks - 1;

end Raid5ee;
