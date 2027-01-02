--  Simulator implementation.
with Disk_Files;

package body Raid.IO is

   procedure Read_Block
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean) is
   begin
      Disk_Files.Tracked_Read (Disk, Data'Address, Block_Bytes, Offset, Ok);
   end Read_Block;

   procedure Write_Block
     (Disk : Slot; Offset : Disk_Offset; Data : Block; Ok : in out Boolean)
   is
   begin
      Disk_Files.Tracked_Write
        (Disk, Data'Address, Block_Bytes, Offset, False, Ok);
   end Write_Block;

   --  Real disks only take whole sectors.
   Sector : constant := 512;

   procedure Write_Meta
     (Disk : Slot; Copy : Meta_Copy; Data : Meta_Buffer; Length : Natural;
      Ok   : in out Boolean) is
   begin
      if Disk_Files.Attached (Disk) then
         Disk_Files.Tracked_Write
           (Disk, Data'Address, (Length + Sector - 1) / Sector * Sector,
            Disk_Files.Meta_Offset (Disk_Files.File_Of (Disk), Copy),
            True, Ok);
      else
         Ok := False;
      end if;
   end Write_Meta;

   procedure Flush (Ok : in out Boolean) is
   begin
      Disk_Files.Flush_All (Ok);
   end Flush;

end Raid.IO;
