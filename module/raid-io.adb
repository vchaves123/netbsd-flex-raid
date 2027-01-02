--  Kernel implementation: disks are block devices, reached through C.
with C_Types; use C_Types;
with System;

package body Raid.IO is

   function C_Read_Block
     (Disk : int; Offset : Disk_Offset; Data : System.Address) return int
     with Import, Convention => C, External_Name => "flex_read_block";

   procedure Read_Block
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean) is
   begin
      if C_Read_Block (int (Disk), Offset, Data'Address) /= 0 then
         Data := (others => 0);
         Ok := False;
      end if;
   end Read_Block;

   --  Nothing is written yet.

   procedure Write_Block
     (Disk : Slot; Offset : Disk_Offset; Data : Block; Ok : in out Boolean)
   is
      pragma Unreferenced (Disk, Offset, Data);
   begin
      Ok := False;
   end Write_Block;

   procedure Write_Meta
     (Disk : Slot; Copy : Meta_Copy; Data : Meta_Buffer; Length : Natural;
      Ok   : in out Boolean)
   is
      pragma Unreferenced (Disk, Copy, Data, Length);
   begin
      Ok := False;
   end Write_Meta;

   procedure Flush (Ok : in out Boolean) is
   begin
      Ok := False;
   end Flush;

end Raid.IO;
