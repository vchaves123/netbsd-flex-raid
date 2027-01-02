--  Simulator implementation.
with Disk_Files;
with Interfaces.C; use Interfaces.C;
with Raid.Memory;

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

   procedure Read_Bytes
     (Disk : Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok   : in out Boolean) is
   begin
      Disk_Files.Tracked_Read (Disk, Data'Address, Data'Length, Offset, Ok);
   end Read_Bytes;

   --  Nothing is left for later here.

   procedure Start_Read
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean) is
   begin
      Read_Block (Disk, Offset, Data, Ok);
   end Start_Read;

   procedure Start_Write
     (Disk : Slot; Offset : Disk_Offset; Data : Byte_List;
      Ok   : in out Boolean) is
   begin
      Disk_Files.Tracked_Write
        (Disk, Data'Address, Data'Length, Offset, False, Ok);
   end Start_Write;

   procedure Wait (Ok : in out Boolean) is null;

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

   --  Here the first error ends the program, and Store looks after the files.

   procedure Take_Failure
     (Disk : out Any_Slot; Offset : out Disk_Offset; Writing : out Boolean) is
   begin
      Disk := None;
      Offset := 0;
      Writing := False;
   end Take_Failure;

   procedure Retire (Disk : Slot; Erase : Boolean) is null;
   procedure Erase_Retired is null;
   procedure Rename (From, To : Slot) is null;

   function Calloc
     (Count, Size : size_t) return Raid.Memory.Buffers_Access
     with Import, Convention => C, External_Name => "calloc";

begin
   Raid.Memory.Area := Calloc (1, Raid.Memory.Buffers'Size / 8);
   if Raid.Memory."=" (Raid.Memory.Area, null) then
      raise Storage_Error;
   end if;
end Raid.IO;
