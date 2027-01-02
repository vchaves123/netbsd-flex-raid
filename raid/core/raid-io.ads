--  The only way the core reaches a disk. The simulator implements it with
--  files; a kernel module would implement it with block devices.
--
--  Ok is set to False on failure and left alone on success, so a caller can
--  check it once after several operations.
package Raid.IO is

   procedure Read_Block
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean);

   procedure Write_Block
     (Disk : Slot; Offset : Disk_Offset; Data : Block; Ok : in out Boolean);

   --  Any number of whole sectors.
   procedure Read_Bytes
     (Disk : Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok   : in out Boolean);

   --  The same, but they may return before the end: the data must stay where
   --  it is until Wait. Start_Write takes any number of whole sectors.
   procedure Start_Read
     (Disk : Slot; Offset : Disk_Offset; Data : out Block;
      Ok   : in out Boolean);
   procedure Start_Write
     (Disk : Slot; Offset : Disk_Offset; Data : Byte_List;
      Ok   : in out Boolean);

   --  Wait for everything that was started. Ok is set to False when any of
   --  it failed.
   procedure Wait (Ok : in out Boolean);

   procedure Write_Meta
     (Disk : Slot; Copy : Meta_Copy; Data : Meta_Buffer; Length : Natural;
      Ok   : in out Boolean);

   --  Return only when everything written so far would survive a power loss.
   procedure Flush (Ok : in out Boolean);

end Raid.IO;
