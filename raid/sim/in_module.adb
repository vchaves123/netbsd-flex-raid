with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with GNAT.OS_Lib;
with Interfaces.C;          use Interfaces.C;
with System;
with Raid.Metadata;
with Raid.Tables;             use Raid.Tables;

package body In_Module is

   type Path_List is array (Slot) of char_array (0 .. 31)
     with Convention => C;

   --  struct flex_status in flexraid_io.h
   type Flex_Status is record
      Name        : char_array (0 .. 39) := (others => nul);
      Broken      : unsigned := 0;
      Open        : unsigned := 0;
      Length      : unsigned := 0;
      Work        : unsigned := 0;
      Least, Most : Disk_Offset := 0;
      Tables      : System.Address := System.Null_Address;
      Disks       : Path_List := (others => (others => nul));
   end record
     with Convention => C;

   function C_Status
     (Name : char_array; Status : in out Flex_Status) return int
     with Import, Convention => C, External_Name => "module_status";
   function C_Fail (Name : char_array; Disk : int) return int
     with Import, Convention => C, External_Name => "module_fail";
   function C_Replace
     (Name : char_array; Old : int; Path : char_array; Uid : U64) return int
     with Import, Convention => C, External_Name => "module_replace";
   function C_Rate (Name : char_array; Least, Most : Disk_Offset) return int
     with Import, Convention => C, External_Name => "module_rate";

   --  struct flex_change
   type Uid_List is array (Slot) of U64 with Convention => C;
   type Number_List is array (Slot) of int with Convention => C;
   type Flex_Change is record
      Uids    : Uid_List := (others => 0);
      Leaving : Number_List := (others => 0);
      Kind    : int := 0;
      Spares  : int := 0;
      Cap     : int := 0;
      Slices  : int := 0;
      Shrink  : int := 0;
      Joining : int := 0;
      Name    : char_array (0 .. 39) := (others => nul);
      Disks   : Path_List := (others => (others => nul));
   end record
     with Convention => C;

   function C_Join
     (Change : in out Flex_Change; Path : char_array; Uid : U64) return int
     with Import, Convention => C, External_Name => "module_join";
   function C_Change
     (Name : char_array; Change : in out Flex_Change) return int
     with Import, Convention => C, External_Name => "module_change";

   --  The metadata is too large for the stack.
   type Buffer_Access is access Meta_Buffer;
   Buffer : Buffer_Access;

   function Load (Name : String) return Boolean is
      Status : Flex_Status;
      Uid    : U64;
      Ok     : Boolean;
   begin
      if Store.Serving or else C_Status (To_C (Name), Status) /= 0 then
         return False;
      end if;
      if Buffer = null then
         Buffer := new Meta_Buffer'(others => 0);
      end if;
      Status.Tables := Buffer.all'Address;
      Status.Length := Meta_Bytes;
      if C_Status (To_C (Name), Status) /= 0 then
         return False;
      end if;
      Raid.Metadata.Decode (Buffer.all, Store.Current, Uid, Ok);
      if not Ok then
         raise Store.Refused with "the kernel module is of another version";
      end if;
      Store.On_Devices := True;
      for D in Slot loop
         Store.Paths (D) := To_Unbounded_String ("(not there)");
         if Status.Disks (D) (0) /= nul then
            declare
               Path : constant String := To_Ada (Status.Disks (D));
            begin
               --  Without /dev/, and without a letter for the whole disk.
               Store.Paths (D) := To_Unbounded_String
                 (Path (Path'First + 5 .. Path'Last
                        - (if Path (Path'Last) in '0' .. '9' then 0 else 1)));
            end;
         end if;
         Store.Missing (D) := False;
      end loop;
      Is_Broken := Status.Broken /= 0;
      Is_Open := Status.Open /= 0;
      Least := Status.Least;
      Most := Status.Most;
      return True;
   end Load;

   procedure Check (Error : int; Busy, Io, None : String) is
   begin
      case Error is
         when 0 =>
            null;
         when 16 =>       --  EBUSY
            raise Store.Refused with Busy;
         when 5 =>        --  EIO
            raise Store.Refused with Io;
         when 2 =>        --  ENOENT
            raise Store.Refused with None;
         when 28 =>       --  ENOSPC
            raise Store.Refused with "the new disk is too small";
         when others =>
            raise Store.Refused with "the kernel module: "
              & GNAT.OS_Lib.Errno_Message (Err => Integer (Error));
      end case;
   end Check;

   procedure Fail (Name : String; Disk : Slot) is
   begin
      Check (C_Fail (To_C (Name), int (Disk)),
             Busy => "the array does not survive this failure",
             Io   => "the disk left, but the other disks failed",
             None => "the disk has already failed");
   end Fail;

   procedure Replace (Name : String; Old : Slot; Path : String; Uid : U64) is
   begin
      Check (C_Replace (To_C (Name), int (Old), To_C (Path), Uid),
             Busy => "another change is in progress, or the disk is in use",
             Io   => "the array has lost data",
             None => "no such disk");
   end Replace;

   procedure Change
     (Name : String; Joining : Store.Path_List; Shrink : Boolean)
   is
      S      : State renames Store.Current;
      Wanted : Flex_Change;
      Error  : int;
   begin
      Wanted.Kind := Raid_Kind'Pos (S.Target.Kind);
      Wanted.Spares := int (S.Target.Spares);
      Wanted.Cap := int (S.Target.Cap);
      Wanted.Slices := int (S.Target.Slices);
      Wanted.Shrink := Boolean'Pos (Shrink);
      for D in Slot loop
         Wanted.Leaving (D) := Boolean'Pos (S.Disks (D).Leaving);
         if Joining (D) /= "" then
            Error := C_Join
              (Wanted, To_C (To_String (Joining (D))), S.Disks (D).Uid);
            if Error /= 0 then
               raise Store.Refused with To_String (Joining (D)) & ": "
                 & GNAT.OS_Lib.Errno_Message (Err => Integer (Error));
            end if;
         end if;
      end loop;
      Error := C_Change (To_C (Name), Wanted);
      if Error = 28 then
         raise Store.Refused with "there is not enough free space";
      end if;
      Check (Error,
             Busy => (if Shrink
                      then "the device is in use; unmount it first"
                      else "other work is in progress, or a disk is in use"),
             Io   => "the array has lost data", None => "no such disk");
   end Change;

   procedure Set_Rate (Name : String; Least, Most : Disk_Offset) is
   begin
      Check (C_Rate (To_C (Name), Least, Most),
             Busy => "the array is being attached or detached",
             Io   => "I/O error", None => "no such array");
   end Set_Rate;

end In_Module;
