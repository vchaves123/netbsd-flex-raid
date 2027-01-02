--  Implementation with disks in memory.
with Interfaces.C; use Interfaces.C;
with Raid.Memory;
with Ram_Disks;

package body Raid.IO is

   procedure Read_Block
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean)
   is
      Bytes : Block_As_Bytes with Import, Address => Data'Address;
   begin
      Ram_Disks.Get (Disk, Offset, Bytes, Ok);
   end Read_Block;

   procedure Write_Block
     (Disk : Slot; Offset : Disk_Offset; Data : Block; Ok : in out Boolean)
   is
      Bytes : Block_As_Bytes with Import, Address => Data'Address;
   begin
      Ram_Disks.Put (Disk, Offset, Bytes, Ok);
   end Write_Block;

   procedure Read_Bytes
     (Disk : Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok   : in out Boolean) is
   begin
      Ram_Disks.Get (Disk, Offset, Data, Ok);
   end Read_Bytes;

   procedure Start_Read
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean) renames Read_Block;

   procedure Start_Write
     (Disk : Slot; Offset : Disk_Offset; Data : Byte_List;
      Ok   : in out Boolean) is
   begin
      Ram_Disks.Put (Disk, Offset, Data, Ok);
   end Start_Write;

   procedure Wait (Ok : in out Boolean) is null;

   procedure Write_Meta
     (Disk : Slot; Copy : Meta_Copy; Data : Meta_Buffer; Length : Natural;
      Ok   : in out Boolean)
   is
      Bytes : Byte_List (0 .. (Length + 511) / 512 * 512 - 1)
        with Import, Address => Data'Address;
   begin
      Ram_Disks.Put
        (Disk,
         (if Copy = 0 then 0 else Ram_Disks.Disk_Bytes - Meta_Bytes),
         Bytes, Ok);
   end Write_Meta;

   procedure Flush (Ok : in out Boolean) is
      pragma Unreferenced (Ok);
   begin
      Ram_Disks.Flush;
   end Flush;

   function Calloc (Count, Size : size_t) return Raid.Memory.Buffers_Access
     with Import, Convention => C, External_Name => "calloc";

begin
   Raid.Memory.Area := Calloc (1, Raid.Memory.Buffers'Size / 8);
end Raid.IO;
