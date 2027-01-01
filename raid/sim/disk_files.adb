with Ada.Containers.Doubly_Linked_Lists;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.OS_Lib;
with Interfaces.C; use Interfaces.C;

package body Disk_Files is

   function C_Pread
     (Fd : int; Buf : Address; Count : size_t; Offset : Long_Long_Integer)
      return ptrdiff_t
     with Import, Convention => C, External_Name => "pread";
   function C_Pwrite
     (Fd : int; Buf : Address; Count : size_t; Offset : Long_Long_Integer)
      return ptrdiff_t
     with Import, Convention => C, External_Name => "pwrite";
   function C_Lseek
     (Fd : int; Offset : Long_Long_Integer; Whence : int)
      return Long_Long_Integer
     with Import, Convention => C, External_Name => "lseek";
   function C_Flock (Fd : int; Operation : int) return int
     with Import, Convention => C, External_Name => "flock";
   function C_Fsync (Fd : int) return int
     with Import, Convention => C, External_Name => "fsync";

   Files : array (Slot) of File := (others => No_File);

   --  What was on the disk before each write since the last flush.
   type Undo is record
      Target : File;
      Offset : Disk_Offset;
      Before : Unbounded_String;
      Torn   : Boolean;
   end record;
   package Undo_Lists is new Ada.Containers.Doubly_Linked_Lists (Undo);

   Pending   : Undo_Lists.List;
   Countdown : Natural := 0;
   Seed      : U64 := 0;

   --  Power losses saved while the program goes on.
   Cut_Directory : Unbounded_String;
   Cut_Every     : Natural := 0;
   Next_Cut      : Natural := 0;
   Cuts          : Natural := 0;

   function Get
     (Item : File; Data : Address; Bytes : Natural; Offset : Disk_Offset)
      return Boolean
   is
     (C_Pread (int (Item), Data, size_t (Bytes), Long_Long_Integer (Offset))
      = ptrdiff_t (Bytes));

   function Put
     (Item : File; Data : Address; Bytes : Natural; Offset : Disk_Offset)
      return Boolean
   is
     (C_Pwrite (int (Item), Data, size_t (Bytes), Long_Long_Integer (Offset))
      = ptrdiff_t (Bytes));

   procedure Open (Path : String; Result : out File; Ok : out Boolean) is
      use GNAT.OS_Lib;
      Fd : File_Descriptor;
   begin
      Result := No_File;
      Ok := False;
      if Is_Regular_File (Path) then
         Fd := Open_Read_Write (Path, Binary);
         if Fd /= Invalid_FD then
            Result := File (Fd);
            Ok := True;
         end if;
      end if;
   end Open;

   procedure Close (Item : in out File) is
   begin
      if Item /= No_File then
         GNAT.OS_Lib.Close (GNAT.OS_Lib.File_Descriptor (Item));
         Item := No_File;
      end if;
   end Close;

   function Size (Item : File) return Disk_Offset is
      Seek_End : constant := 2;
      Result   : constant Long_Long_Integer :=
        C_Lseek (int (Item), 0, Seek_End);
   begin
      return (if Result < 0 then 0 else Disk_Offset (Result));
   end Size;

   function Lock (Item : File) return Boolean is
      Exclusive_No_Wait : constant := 2 + 4;
   begin
      return C_Flock (int (Item), Exclusive_No_Wait) = 0;
   end Lock;

   function Meta_Offset (Item : File; Copy : Meta_Copy) return Disk_Offset is
     (if Copy = 0 then 0
      else Size (Item) / Block_Bytes * Block_Bytes - Meta_Bytes);

   procedure Read_Meta
     (Item : File; Copy : Meta_Copy; Data : out Meta_Buffer) is
   begin
      if Size (Item) < 2 * Meta_Bytes
        or else not Get (Item, Data'Address, Meta_Bytes,
                         Meta_Offset (Item, Copy))
      then
         Data := (others => 0);
      end if;
   end Read_Meta;

   procedure Erase_Meta (Item : File; Ok : out Boolean) is
      Zero : constant Meta_Buffer := (others => 0);
   begin
      Ok := Size (Item) >= 2 * Meta_Bytes;
      for Copy in Meta_Copy loop
         Ok := Ok and then Put (Item, Zero'Address, Meta_Bytes,
                                Meta_Offset (Item, Copy));
      end loop;
      Ok := Ok and then C_Fsync (int (Item)) = 0;
   end Erase_Meta;

   procedure Attach (Disk : Slot; Item : File) is
   begin
      Files (Disk) := Item;
   end Attach;

   procedure Detach (Disk : Slot) is
   begin
      Files (Disk) := No_File;
   end Detach;

   function Attached (Disk : Slot) return Boolean is
     (Files (Disk) /= No_File);

   function File_Of (Disk : Slot) return File is (Files (Disk));

   procedure Crash_After (Count : Positive) is
   begin
      Countdown := Count;
      Seed := U64 (Count) * 16#9E37_79B9_7F4A_7C15#;
   end Crash_After;

   function Random (Limit : U64) return U64 is
   begin
      Seed := Seed * 6_364_136_223_846_793_005 + 1_442_695_040_888_963_407;
      return (Seed / 2 ** 33) mod Limit;
   end Random;

   --  Each unflushed write survives or is lost. Metadata, which spans many
   --  sectors, may also survive in part. Only changes files of Source, and
   --  does it in Target, its copy.
   procedure Lose_Writes (Source, Target : File; Done : in out Boolean) is
   begin
      for Item of reverse Pending loop
         if Item.Target = Source then
            declare
               Before : aliased constant String := To_String (Item.Before);
               Lost   : constant U64 := Random (if Item.Torn then 3 else 2);
               Bytes  : constant Natural :=
                 (case Lost is
                     when 0      => 0,
                     when 1      => Before'Length,
                     when others => Before'Length / 2);
            begin
               if Bytes > 0 then
                  Done := Put (Target, Before'Address, Bytes, Item.Offset)
                    and then Done;
               end if;
            end;
         end if;
      end loop;
   end Lose_Writes;

   procedure Crash is
      Done : Boolean := True;
   begin
      for Item of Files loop
         if Item /= No_File then
            Lose_Writes (Item, Item, Done);
         end if;
      end loop;
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "raid: simulated power loss" & (if Done then "" else " (failed)"));
      Ada.Text_IO.Flush;
      GNAT.OS_Lib.OS_Exit (Crash_Status);
   end Crash;

   procedure Save_Power_Losses (Directory : String; Every : Positive) is
   begin
      Cut_Directory := To_Unbounded_String (Directory);
      Cut_Every := Every;
      Next_Cut := Every;
   end Save_Power_Losses;

   procedure Save_Cut is
      use Ada.Strings;

      function Image (N : Natural) return String is
        (Fixed.Trim (N'Image, Left));

      Base   : constant String := To_String (Cut_Directory);
      Target : constant String := Base & "/cut" & Image (Cuts + 1);
      Buffer : aliased Block;
      Copy   : File;
      Done   : Boolean := True;
      Left   : Disk_Offset;
      Bytes  : Natural;
   begin
      Cuts := Cuts + 1;
      Seed := U64 (Cuts) * 16#9E37_79B9_7F4A_7C15#;
      Ada.Directories.Create_Path (Target);
      Ada.Directories.Copy_File (Base & "/note", Target & "/note");
      for D in Slot loop
         if Files (D) /= No_File then
            Copy := File
              (GNAT.OS_Lib.Create_File
                 (Target & "/disk" & Image (D) & ".img", GNAT.OS_Lib.Binary));
            Left := Size (Files (D));
            while Left > 0 and then Done loop
               Bytes := Natural (Disk_Offset'Min (Left, Block_Bytes));
               Done := Get (Files (D), Buffer'Address, Bytes,
                            Size (Files (D)) - Left)
                 and then Put (Copy, Buffer'Address, Bytes,
                               Size (Files (D)) - Left);
               Left := Left - Disk_Offset (Bytes);
            end loop;
            Lose_Writes (Files (D), Copy, Done);
            Close (Copy);
         end if;
      end loop;
      if not Done then
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error, "raid: cannot save " & Target);
      end if;
      Next_Cut := Cut_Every / 2 + Natural (Random (U64 (Cut_Every))) + 1;
   end Save_Cut;

   --  All array writes pass through here.
   procedure Tracked_Write
     (Disk  : Slot; Data : Address; Bytes : Natural; Offset : Disk_Offset;
      Torn  : Boolean; Ok : in out Boolean)
   is
      Target : constant File := Files (Disk);
   begin
      if Target = No_File then
         Ok := False;
         return;
      end if;
      if Countdown > 0 or else Cut_Every > 0 then
         declare
            Before : aliased String (1 .. Bytes) := (others => ASCII.NUL);
         begin
            Ok := Get (Target, Before'Address, Bytes, Offset) and then Ok;
            Pending.Append
              ((Target, Offset, To_Unbounded_String (Before), Torn));
         end;
      end if;
      Ok := Put (Target, Data, Bytes, Offset) and then Ok;
      if Countdown > 0 then
         Countdown := Countdown - 1;
         if Countdown = 0 then
            Crash;
         end if;
      end if;
      if Cut_Every > 0 then
         Next_Cut := Next_Cut - 1;
         if Next_Cut = 0 then
            if Ada.Directories.Exists (To_String (Cut_Directory) & "/note")
            then
               Save_Cut;
            else
               Next_Cut := Cut_Every;
            end if;
         end if;
      end if;
   end Tracked_Write;

   procedure Flush_All (Ok : in out Boolean) is
   begin
      Pending.Clear;
      if Sync then
         for Item of Files loop
            if Item /= No_File and then C_Fsync (int (Item)) /= 0 then
               Ok := False;
            end if;
         end loop;
      end if;
   end Flush_All;

   procedure Tracked_Read
     (Disk : Slot; Data : Address; Bytes : Natural; Offset : Disk_Offset;
      Ok   : in out Boolean) is
   begin
      if Files (Disk) = No_File
        or else not Get (Files (Disk), Data, Bytes, Offset)
      then
         Ok := False;
      end if;
   end Tracked_Read;

end Disk_Files;
