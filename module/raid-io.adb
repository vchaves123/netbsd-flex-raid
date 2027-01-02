--  Kernel implementation: disks are block devices, reached through C.
with C_Types; use C_Types;
with System;

package body Raid.IO is

   function C_Read_Block
     (Disk : int; Offset : Disk_Offset; Data : System.Address) return int
     with Import, Convention => C, External_Name => "flex_read_block";
   function C_Write_Block
     (Disk : int; Offset : Disk_Offset; Data : System.Address) return int
     with Import, Convention => C, External_Name => "flex_write_block";
   procedure C_Start
     (Disk : int; Offset : Disk_Offset; Data : System.Address;
      Length, Writing : int)
     with Import, Convention => C, External_Name => "flex_start_io";
   function C_Wait return int
     with Import, Convention => C, External_Name => "flex_wait_io";
   function C_Write_Meta
     (Disk, Copy : int; Data : System.Address; Length : int) return int
     with Import, Convention => C, External_Name => "flex_write_meta";
   function C_Flush return int
     with Import, Convention => C, External_Name => "flex_flush_disks";

   procedure Read_Block
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean) is
   begin
      if C_Read_Block (int (Disk), Offset, Data'Address) /= 0 then
         Data := (others => 0);
         Ok := False;
      end if;
   end Read_Block;

   procedure Write_Block
     (Disk : Slot; Offset : Disk_Offset; Data : Block; Ok : in out Boolean)
   is
   begin
      if C_Write_Block (int (Disk), Offset, Data'Address) /= 0 then
         Ok := False;
      end if;
   end Write_Block;

   procedure Read_Bytes
     (Disk : Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok   : in out Boolean) is
   begin
      C_Start (int (Disk), Offset, Data'Address, Data'Length, 0);
      Wait (Ok);
   end Read_Bytes;

   procedure Start_Read
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean)
   is
      pragma Unreferenced (Ok);
   begin
      C_Start (int (Disk), Offset, Data'Address, Block_Bytes, 0);
   end Start_Read;

   procedure Start_Write
     (Disk : Slot; Offset : Disk_Offset; Data : Byte_List;
      Ok   : in out Boolean)
   is
      pragma Unreferenced (Ok);
   begin
      C_Start (int (Disk), Offset, Data'Address, Data'Length, 1);
   end Start_Write;

   --  Failures of what was started are reported here.
   procedure Wait (Ok : in out Boolean) is
   begin
      if C_Wait /= 0 then
         Ok := False;
      end if;
   end Wait;

   procedure Write_Meta
     (Disk : Slot; Copy : Meta_Copy; Data : Meta_Buffer; Length : Natural;
      Ok   : in out Boolean) is
   begin
      if C_Write_Meta
        (int (Disk), int (Copy), Data'Address, int (Length)) /= 0
      then
         Ok := False;
      end if;
   end Write_Meta;

   procedure Flush (Ok : in out Boolean) is
   begin
      if C_Flush /= 0 then
         Ok := False;
      end if;
   end Flush;

end Raid.IO;
