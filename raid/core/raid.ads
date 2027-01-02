--  Flexible RAID core. This directory must also compile under the kernel
--  restrictions (see "make kernel-check"), so it uses no run-time library.
--
--  Terminology:
--    Block   64 KiB, the unit of parity
--    Piece   the space one zone takes on one disk
--    Slice   as much volume data as fits in one piece
--    Zone    one small array: Width pieces, each on a different disk
--    Stripe  one block at the same place of every piece of a zone
package Raid
  with Pure
is
   type Byte is mod 2 ** 8;
   type U64 is mod 2 ** 64;

   Max_Disks : constant := 36;
   --  Two more places, so that a disk can be replaced while it still works.
   Max_Slots  : constant := Max_Disks + 2;
   Max_Pieces : constant := 512;
   Max_Zones  : constant := Max_Slots * Max_Pieces / 2;
   Max_Slices : constant := Max_Slots * Max_Pieces;

   Block_Bytes : constant := 65_536;
   Block_Words : constant := Block_Bytes / 8;
   type Block is array (0 .. Block_Words - 1) of U64;

   type Byte_List is array (Natural range <>) of Byte;
   subtype Block_As_Bytes is Byte_List (0 .. Block_Bytes - 1);

   --  2 TiB. With the blocks of a whole zone, numbers still fit in an Integer.
   Max_Piece_Blocks : constant := 2 ** 25;

   None : constant := -1;

   subtype Slot is Integer range 0 .. Max_Slots - 1;
   subtype Any_Slot is Integer range None .. Max_Slots - 1;
   subtype Piece_Id is Integer range 0 .. Max_Pieces - 1;
   subtype Zone_Id is Integer range 0 .. Max_Zones - 1;
   subtype Any_Zone is Integer range None .. Max_Zones - 1;
   subtype Slice_Id is Integer range 0 .. Max_Slices - 1;
   subtype Any_Slice is Integer range None .. Max_Slices - 1;
   subtype Slice_Count is Integer range 0 .. Max_Slices;
   subtype Column is Integer range 0 .. Max_Disks - 1;
   subtype Zone_Width is Integer range 2 .. Max_Disks;

   type Raid_Kind is (Mirror, Raid5, Raid6);

   type Disk_Offset is range 0 .. 2 ** 62;

   --  Each disk keeps two copies of the metadata, one at each end.
   Meta_Bytes : constant := 524_288;
   --  Size of the journal on real disks.
   Journal_Bytes : constant := 16 * 2 ** 20;
   type Meta_Buffer is array (0 .. Meta_Bytes - 1) of Byte;
   type Meta_Copy is mod 2;

end Raid;
