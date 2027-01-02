with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Streams.Stream_IO;
with Disk_Files;
with Interfaces.C;
with Raid.Data;
with Raid.Map;
with Raid.Metadata;
with Raid.Volume;

package body Store is
   use Raid.Tables;

   Scratch : State;
   Buffer  : Meta_Buffer;

   function Full_Path (Path : String) return String is
     (if Path'Length > 0 and then Path (Path'First) = '/' then Path
      else To_String (Directory) & "/" & Path);

   --  Whole disks are known by their names, without /dev/.
   function Short (Path : String) return String is
     (if Path'Length > 5
        and then Path (Path'First .. Path'First + 4) = "/dev/"
      then Path (Path'First + 5 .. Path'Last) else Path);

   function Is_Device (Path : String) return Boolean is
      Names : constant String := " " & Disk_Files.Device_Names & " ";
      Known : constant Boolean :=
        Path /= "" and then Ada.Strings.Fixed.Index (Path, " ") = 0
        and then Ada.Strings.Fixed.Index (Names, " " & Short (Path) & " ") > 0;
   begin
      if Short (Path) /= Path then
         if not Known then
            raise Refused with Path & " is not a whole disk; use a name such "
              & "as sd1";
         end if;
         return True;
      end if;
      return Known and then not Ada.Directories.Exists (Full_Path (Path));
   end Is_Device;

   procedure Open_Disk
     (Path  : String;
      Write : Boolean;
      Item  : out Disk_Files.File)
   is
      Ok : Boolean;
   begin
      if Is_Device (Path) then
         Disk_Files.Open_Device (Short (Path), Write, Item, Ok);
      else
         Disk_Files.Open (Full_Path (Path), Item, Ok);
      end if;
      if not Ok then
         raise Refused with "cannot open " & Path;
      end if;
   end Open_Disk;

   function Socket_Path (Name : String) return String is
     (To_String (Directory) & "/.raid-" & Name & ".sock");

   procedure Lock (Item : Disk_Files.File; Path : String) is
   begin
      if not Disk_Files.Lock (Item, Short (Path)) then
         raise Refused with Path
           & (if Is_Device (Path) then " is in use"
              else " is in use by another raid program");
      end if;
   end Lock;

   function Name_Of (S : State) return String is (S.Name (1 .. S.Name_Last));

   --  Newest valid metadata of a file, left in Scratch.
   procedure Newest
     (Item : Disk_Files.File; Uid : out U64; Found : out Boolean)
   is
      Best  : U64 := 0;
      Which : Meta_Copy := 0;
      Valid : Boolean;
   begin
      Found := False;
      Uid := 0;
      for Copy in Meta_Copy loop
         Disk_Files.Read_Meta (Item, Copy, Buffer);
         Raid.Metadata.Decode (Buffer, Scratch, Uid, Valid);
         if Valid and then (not Found or else Scratch.Generation > Best) then
            Found := True;
            Best := Scratch.Generation;
            Which := Copy;
         end if;
      end loop;
      if Found then
         Disk_Files.Read_Meta (Item, Which, Buffer);
         Raid.Metadata.Decode (Buffer, Scratch, Uid, Valid);
      end if;
   end Newest;

   --  Call Process for each whole disk that holds metadata. The disks are only
   --  read.
   procedure Scan_Devices
     (Process : not null access procedure
        (Path : String; Item : in out Disk_Files.File; Uid : U64))
   is
      Names : constant String := Disk_Files.Device_Names & " ";
      First : Positive := 1;
      File  : Disk_Files.File;
      Uid   : U64;
      Found : Boolean;
   begin
      for I in Names'Range loop
         if Names (I) = ' ' then
            if I > First then
               Disk_Files.Open_Device
                 (Names (First .. I - 1), False, File, Found);
               if Found then
                  Newest (File, Uid, Found);
                  if Found then
                     Process (Names (First .. I - 1), File, Uid);
                  end if;
                  Disk_Files.Close (File);
               end if;
            end if;
            First := I + 1;
         end if;
      end loop;
   end Scan_Devices;

   --  Call Process for each disk that holds metadata: files of the directory
   --  or whole disks.
   procedure Scan
     (Process : not null access procedure
        (Path : String; Item : in out Disk_Files.File; Uid : U64))
   is
      use Ada.Directories;
      Search : Search_Type;
      Item   : Directory_Entry_Type;
      File   : Disk_Files.File;
      Uid    : U64;
      Found  : Boolean;
   begin
      if On_Devices then
         Scan_Devices (Process);
         return;
      end if;
      Start_Search (Search, To_String (Directory), "",
                    (Ordinary_File => True, others => False));
      while More_Entries (Search) loop
         Get_Next_Entry (Search, Item);
         Disk_Files.Open (Full_Name (Item), File, Found);
         if Found then
            Newest (File, Uid, Found);
            if Found then
               Process (Simple_Name (Item), File, Uid);
            end if;
            Disk_Files.Close (File);
         end if;
      end loop;
      End_Search (Search);
   exception
      when Name_Error | Use_Error =>
         raise Refused with "cannot read directory " & To_String (Directory);
   end Scan;

   procedure Load (Name : String; Write : Boolean) is
      Found : Boolean := False;
      Late  : array (Slot) of Boolean := (others => False);

      procedure Pick
        (Path : String; Item : in out Disk_Files.File; Uid : U64)
      is
         pragma Unreferenced (Path, Item, Uid);
      begin
         if Name_Of (Scratch) /= Name then
            return;
         end if;
         if Found and then Scratch.Array_Id /= Current.Array_Id then
            raise Refused with "two arrays are named " & Name
              & "; use --dir or wipe the old disks";
         end if;
         if not Found or else Scratch.Generation > Current.Generation then
            Current := Scratch;
            Found := True;
         end if;
      end Pick;

      procedure Connect
        (Path : String; Item : in out Disk_Files.File; Uid : U64) is
      begin
         if Scratch.Array_Id /= Current.Array_Id then
            return;
         end if;
         if Contradicts (Scratch, Current) then
            raise Refused with Path & " was used without the other disks, and "
              & "they without it; wipe the side to give up";
         end if;
         for D in Slot loop
            if Current.Disks (D).State /= Unused
              and then Current.Disks (D).Uid = Uid
            then
               Paths (D) := To_Unbounded_String (Path);
               if Current.Disks (D).State = Working then
                  if Disk_Files.Attached (D) then
                     raise Refused with To_String (Paths (D))
                       & " is a copy of another disk of the array";
                  end if;
                  --  One generation behind is normal after a power loss.
                  if Scratch.Generation + 1 >= Current.Generation then
                     Late (D) := Scratch.Generation < Current.Generation;
                     if Write then
                        if On_Devices then
                           Disk_Files.Close (Item);
                           Open_Disk (Path, True, Item);
                        end if;
                        Lock (Item, Path);
                     end if;
                     Disk_Files.Attach (D, Item);
                     Item := Disk_Files.No_File;
                  end if;
               end if;
            end if;
         end loop;
      end Connect;

      function Connect_To_Server
        (Path : Interfaces.C.char_array) return Interfaces.C.int
        with Import, Convention => C, External_Name => "glue_connect";

      Ok        : Boolean := True;
      Recovered : Boolean;
   begin
      if Serving then
         if Name_Of (Current) /= Name then
            raise Refused with "this server only has " & Name_Of (Current);
         end if;
         return;
      end if;
      Server_Connection := Integer
        (Connect_To_Server (Interfaces.C.To_C (Socket_Path (Name))));
      if Server_Connection >= 0 then
         raise Served_Elsewhere;
      end if;
      On_Devices := False;
      Scan (Pick'Access);
      if not Found then
         On_Devices := True;
         Scan (Pick'Access);
      end if;
      if not Found then
         raise Refused with "no array named " & Name & " in "
           & To_String (Directory) & " or on the disks";
      end if;
      Paths := (others => To_Unbounded_String ("(not found)"));
      Scan (Connect'Access);
      for D in Slot loop
         while Current.Disks (D).State = Working
           and then not Disk_Files.Attached (D)
         loop
            if D = Current.Swap_From then
               --  The disk that was replacing it takes its number.
               declare
                  New_Disk : constant Slot := Current.Swap_To;
               begin
                  if Disk_Files.Attached (New_Disk) then
                     Promote (D, New_Disk);
                     Late (D) := Late (New_Disk);
                     Late (New_Disk) := False;
                  end if;
               end;
            else
               Missing (D) := D /= Current.Swap_To;
            end if;
            Lose_Disk (Current, D);
         end loop;
      end loop;
      if Write then
         for D in Slot loop
            if Late (D) then
               Raid.Data.Refresh (Current, D, Ok);
            end if;
         end loop;
         Raid.Volume.Recover (Current, Recovered, Ok);
         if Recovered then
            Raid.Data.Commit (Current, Ok);
         end if;
         Check_IO (Ok);
      end if;
   end Load;

   procedure Join (Disk : Slot; Path : String) is
      Item : Disk_Files.File;
   begin
      Open_Disk (Path, True, Item);
      Lock (Item, Path);
      Disk_Files.Attach (Disk, Item);
      Paths (Disk) := To_Unbounded_String (Short (Path));
   end Join;

   Released : array (Slot) of Disk_Files.File :=
     (others => Disk_Files.No_File);

   procedure Release (Disk : Slot) is
   begin
      Released (Disk) := Disk_Files.File_Of (Disk);
      Disk_Files.Detach (Disk);
      Paths (Disk) := Null_Unbounded_String;
   end Release;

   procedure Promote (From, To : Slot) is
      Item : constant Disk_Files.File := Disk_Files.File_Of (To);
      Path : constant Unbounded_String := Paths (To);
   begin
      Disk_Files.Detach (To);
      Paths (To) := Null_Unbounded_String;
      Release (From);
      Disk_Files.Attach (From, Item);
      Paths (From) := Path;
   end Promote;

   procedure Erase_Released is
      use type Disk_Files.File;
      Ok : Boolean;
   begin
      for Item of Released loop
         if Item /= Disk_Files.No_File then
            Disk_Files.Erase_Meta (Item, Ok);
            Disk_Files.Close (Item);
            Check_IO (Ok);
         end if;
      end loop;
   end Erase_Released;

   function Find_Disk (Path : String) return Slot is
   begin
      if (for all C of Path => C in '0' .. '9') and then Path'Length in 1 .. 2
        and then Integer'Value (Path) in Slot
        and then Current.Disks (Integer'Value (Path)).State /= Unused
      then
         return Integer'Value (Path);
      end if;
      for D in Slot loop
         if Current.Disks (D).State /= Unused and then Paths (D) = Short (Path)
         then
            return D;
         end if;
      end loop;
      raise Refused with Path & " is not a disk of this array";
   end Find_Disk;

   function Size_Of (Path : String) return Disk_Offset is
      Item : Disk_Files.File;
   begin
      Open_Disk (Path, False, Item);
      return Result : constant Disk_Offset := Disk_Files.Size (Item) do
         Disk_Files.Close (Item);
      end return;
   end Size_Of;

   function Pieces_In
     (Path : String; Piece_Blocks : Positive; Journal_Blocks : Natural)
      return Natural
   is
      Blocks : constant Disk_Offset := Size_Of (Path) / Block_Bytes;
      Meta   : constant Disk_Offset :=
        2 * Meta_Bytes / Block_Bytes + Disk_Offset (Journal_Blocks)
        + Disk_Offset (Raid.Map.Area_Blocks (Piece_Blocks));
   begin
      return
        (if Blocks < Meta then 0
         else Natural
           (Disk_Offset'Min
              ((Blocks - Meta) / Disk_Offset (Piece_Blocks),
               Disk_Offset (Natural'Last))));
   end Pieces_In;

   function Has_Metadata (Path : String) return Boolean is
      Item  : Disk_Files.File;
      Found : Boolean;
      Uid   : U64;
   begin
      Open_Disk (Path, False, Item);
      Newest (Item, Uid, Found);
      Disk_Files.Close (Item);
      return Found;
   end Has_Metadata;

   procedure Check_Same_Sort (Path : String) is
   begin
      if Is_Device (Path) /= On_Devices then
         raise Refused with "an array cannot mix files and whole disks";
      end if;
   end Check_Same_Sort;

   procedure Check_Unclaimed (Path : String) is
      Item  : Disk_Files.File;
      Parts : Natural;
      Free  : Boolean;
      Blank : Boolean;
   begin
      Check_Same_Sort (Path);
      if Has_Metadata (Path) then
         raise Refused with Path & " belongs to array " & Name_Of (Scratch)
           & "; run: raid wipe " & Path;
      end if;
      if On_Devices then
         Open_Disk (Path, False, Item);
         Parts := Disk_Files.Partitions (Item);
         Free := Disk_Files.Lock (Item, Short (Path));
         Blank := Disk_Files.Blank (Item);
         Disk_Files.Close (Item);
         if Parts > 0 then
            raise Refused with Path & " has partitions";
         elsif not Free then
            raise Refused with Path & " is in use";
         elsif not Blank then
            raise Refused with Path & " holds data that is not from an array";
         end if;
      end if;
   end Check_Unclaimed;

   function Array_Exists (Name : String) return Boolean is
      Result : Boolean := False;

      procedure Compare
        (Path : String; Item : in out Disk_Files.File; Uid : U64)
      is
         pragma Unreferenced (Path, Item, Uid);
      begin
         Result := Result or else Name_Of (Scratch) = Name;
      end Compare;
   begin
      Scan (Compare'Access);
      return Result;
   end Array_Exists;

   procedure Wipe (Path : String) is
      Item : Disk_Files.File;
      Ok   : Boolean;
   begin
      Open_Disk (Path, True, Item);
      Lock (Item, Path);
      Disk_Files.Erase_Meta (Item, Ok);
      Disk_Files.Close (Item);
      Check_IO (Ok);
   end Wipe;

   function New_Uid return U64 is
      use Ada.Streams;
      Source : Stream_IO.File_Type;
      Bytes  : Stream_Element_Array (1 .. 8);
      Last   : Stream_Element_Offset;
      Result : U64 := 0;
   begin
      Stream_IO.Open (Source, Stream_IO.In_File, "/dev/urandom");
      Stream_IO.Read (Source, Bytes, Last);
      Stream_IO.Close (Source);
      for B of Bytes (1 .. Last) loop
         Result := Result * 256 + U64 (B);
      end loop;
      return Result;
   end New_Uid;

   procedure Check_IO (Ok : Boolean) is
   begin
      if not Ok then
         raise Refused with "I/O error; the operation did not finish";
      end if;
   end Check_IO;

end Store;
