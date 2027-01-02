--  Disks, which are ordinary files or whole disks of NetBSD, with power loss
--  simulation.
with Raid;   use Raid;
with System; use System;

package Disk_Files is

   type File is private;
   No_File : constant File;

   procedure Open (Path : String; Result : out File; Ok : out Boolean);
   --  Open a whole disk by name, such as sd1.
   procedure Open_Device
     (Name : String; Write : Boolean; Result : out File; Ok : out Boolean);
   --  Names of the disks of this machine, separated by spaces.
   function Device_Names return String;
   --  Partitions (wedges) of a disk.
   function Partitions (Item : File) return Natural;
   procedure Close (Item : in out File);
   function Size (Item : File) return Disk_Offset;
   --  Keep others from changing the disk while it is open. False when it is
   --  in use already. Name is only needed for a whole disk.
   function Lock (Item : File; Name : String) return Boolean;

   --  Offset of each metadata copy.
   function Meta_Offset (Item : File; Copy : Meta_Copy) return Disk_Offset;
   procedure Read_Meta
     (Item : File; Copy : Meta_Copy; Data : out Meta_Buffer);
   --  Both places for the metadata hold only zeros.
   function Blank (Item : File) return Boolean;
   --  Destroy both copies.
   procedure Erase_Meta (Item : File; Ok : out Boolean);

   --  Connect a disk number of the array to a file.
   procedure Attach (Disk : Slot; Item : File);
   procedure Detach (Disk : Slot);
   function Attached (Disk : Slot) return Boolean;
   function File_Of (Disk : Slot) return File;

   --  Array reads and writes, by disk number.
   procedure Tracked_Read
     (Disk : Slot; Data : Address; Bytes : Natural; Offset : Disk_Offset;
      Ok   : in out Boolean);
   --  Torn: a power loss may leave only part of it on the disk.
   procedure Tracked_Write
     (Disk : Slot; Data : Address; Bytes : Natural; Offset : Disk_Offset;
      Torn : Boolean; Ok : in out Boolean);
   procedure Flush_All (Ok : in out Boolean);

   --  Stop the program during write number Count, from now on. Writes that
   --  were not flushed yet may or may not reach the disk.
   procedure Crash_After (Count : Positive);

   --  From now on, about every Every writes, save in a new directory under
   --  Directory the disks as a power loss at that moment could leave them.
   --  The program goes on. Nothing is saved until a file named note is in
   --  Directory. It is saved too, so that a test can tell what was safe.
   procedure Save_Power_Losses (Directory : String; Every : Positive);

   --  Really wait for files on each flush, as is always done for whole
   --  disks. Not needed to survive a
   --  simulated crash, and slow.
   Sync : Boolean := False;

   Crash_Status : constant := 99;

private
   type File is new Integer;
   No_File : constant File := -1;
end Disk_Files;
