with Ada.Exceptions;
with Ada.Text_IO;           use Ada.Text_IO;
with Commands;
with Disk_Files;
with GNAT.OS_Lib;
with Interfaces;            use Interfaces;
with Interfaces.C;          use Interfaces.C;
with Options;
with Raid;                  use Raid;
with Raid.Data;             use Raid.Data;
with Raid.Engine;           use Raid.Engine;
with Raid.IO;
with Raid.Parity;
with Raid.Tables;           use Raid.Tables;
with Show;
with Store;                 use Store;
with System.Storage_Elements; use System.Storage_Elements;
with Work;

package body Server is

   --  Must match pud_glue.c.
   type Event is
     (No_Event, Read_Event, Write_Event, Flush_Event, Command_Event,
      Stop_Event, Failed_Event)
     with Convention => C;

   function Glue_Start
     (Name, Socket : char_array; Major : int) return int
     with Import, Convention => C, External_Name => "glue_start";
   procedure Glue_Set_Size (Bytes : Unsigned_64)
     with Import, Convention => C, External_Name => "glue_set_size";
   function Glue_Wait
     (Timeout : int;
      Offset  : out Integer_64;
      Length  : out Unsigned_32;
      Data    : out System.Address) return Event
     with Import, Convention => C, External_Name => "glue_wait";
   procedure Glue_Reply (Failed : int)
     with Import, Convention => C, External_Name => "glue_reply";
   function Glue_Is_Open return int
     with Import, Convention => C, External_Name => "glue_is_open";
   function Glue_Read_Command (Buffer : out char_array; Size : int) return int
     with Import, Convention => C, External_Name => "glue_read_command";
   procedure Glue_Begin_Output
     with Import, Convention => C, External_Name => "glue_begin_output";
   procedure Glue_End_Output (Status : int)
     with Import, Convention => C, External_Name => "glue_end_output";
   procedure Glue_Finish
     with Import, Convention => C, External_Name => "glue_finish";
   function Glue_Forward (Fd : int; Args : char_array; Length : int) return int
     with Import, Convention => C, External_Name => "glue_forward";
   procedure Copy (To, From : System.Address; Bytes : size_t)
     with Import, Convention => C, External_Name => "memcpy";

   S : State renames Store.Current;

   --  The state before a command, in case it is refused halfway.
   Saved : State;

   --  Last stripe used. Most requests touch the same one several times.
   Buffer       : Raid.Data.Stripe;
   Cached       : Boolean := False;
   Cached_Place : Raid.Data.Place := (None, 0, 0);
   Single       : Block;

   --  At least one background step is done after this many requests. How
   --  much to slow applications down is still an open design question.
   Requests_Per_Step : constant := 32;

   procedure Update_Size is
   begin
      Glue_Set_Size
        (Unsigned_64 (Disk_Offset (S.Current.Slices) * Show.Slice_Bytes (S)));
   end Update_Size;

   --  No write is in progress between requests, so all parity is right.
   procedure Clear_Dirty (Changed : out Boolean) is
   begin
      Changed := False;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).Dirty then
            S.Zones (Id).Dirty := False;
            Changed := True;
         end if;
      end loop;
   end Clear_Dirty;

   --  Read or write part of the volume, which may start or end inside a
   --  block.
   procedure Transfer
     (Writing : Boolean;
      Offset  : Integer_64;
      Length  : Unsigned_32;
      Data    : System.Address;
      Ok      : in out Boolean)
   is
      First   : Disk_Offset := Disk_Offset (Offset);
      Memory  : System.Address := Data;
      Left    : Natural := Natural (Length);
      Inside  : Natural;
      Count   : Natural;
      Slice   : Slice_Id;
      Number  : Natural;
      Where   : Raid.Data.Place;
      Matches : Boolean;
      Changed : Raid.Parity.Flag_List;
   begin
      while Left > 0 and then Ok loop
         Inside := Natural (First mod Block_Bytes);
         Count := Natural'Min (Left, Block_Bytes - Inside);
         Slice := Slice_Id
           (First / Block_Bytes / Disk_Offset (S.Piece_Blocks));
         Number := Natural
           (First / Block_Bytes mod Disk_Offset (S.Piece_Blocks));
         Where := Locate (S, Slice, Number);
         if Dead (S.Zones (Where.Zone)) then
            Ok := False;
            return;
         end if;

         if Writing then
            if not S.Zones (Where.Zone).Dirty then
               S.Zones (Where.Zone).Dirty := True;
               Commit (S, Ok);
            end if;
            if not Cached or else Cached_Place.Zone /= Where.Zone
              or else Cached_Place.Stripe /= Where.Stripe
            then
               Cached := False;
               Read_Stripe (S, Where.Zone, Where.Stripe, Buffer, Matches, Ok);
            end if;
            if Ok then
               Copy (Buffer.Data (Where.Index)'Address
                     + Storage_Offset (Inside), Memory, size_t (Count));
               Changed := (others => False);
               Changed (Where.Index) := True;
               Write_Stripe
                 (S, Where.Zone, Where.Stripe, Buffer, Changed, Ok);
               Cached := Ok;
               Cached_Place := Where;
            end if;
         elsif Cached and then Cached_Place.Zone = Where.Zone
           and then Cached_Place.Stripe = Where.Stripe
         then
            Copy (Memory, Buffer.Data (Where.Index)'Address
                  + Storage_Offset (Inside), size_t (Count));
         else
            Read_Logical (S, Slice, Number, Single, Ok);
            Copy (Memory, Single'Address + Storage_Offset (Inside),
                  size_t (Count));
         end if;

         First := First + Disk_Offset (Count);
         Memory := Memory + Storage_Offset (Count);
         Left := Left - Count;
      end loop;
   end Transfer;

   --  Run a command sent by another process.
   procedure Serve_Command is
      Text        : char_array (0 .. 65_535);
      Size        : constant Natural :=
        Natural (Glue_Read_Command (Text, Text'Length));
      Status      : Natural;
      First       : size_t := 0;
      Saved_Paths : constant Path_List := Paths;
   begin
      Options.Command_Line.Clear;
      for I in 1 .. size_t (Size) loop
         if Text (I - 1) = nul then
            Options.Command_Line.Append (To_Ada (Text (First .. I - 1)));
            First := I;
         end if;
      end loop;

      Saved := S;
      Device_In_Use := Glue_Is_Open /= 0;
      Flush;
      Glue_Begin_Output;
      begin
         Status := (if Options.Command_Line.Is_Empty then 2 else Commands.Execute);
      exception
         when E : others =>
            --  Such as a client that went away. What was committed stays.
            Status := 1;
            Put_Line (Standard_Error, Ada.Exceptions.Exception_Message (E));
      end;
      Flush;
      Glue_End_Output (int (Status));

      if S.Generation = Saved.Generation then
         --  Nothing was committed: undo changes of a refused command.
         for D in Slot loop
            if Disk_Files.Attached (D)
              and then Saved.Disks (D).State /= Working
            then
               declare
                  Item : Disk_Files.File := Disk_Files.File_Of (D);
               begin
                  Disk_Files.Detach (D);
                  Disk_Files.Close (Item);
               end;
            end if;
         end loop;
         S := Saved;
         Paths := Saved_Paths;
      end if;
      Cached := False;
      Update_Size;
   end Serve_Command;

   procedure Run (Name : String; Major : Natural) is
      Work_Left  : Boolean := True;
      Requests   : Natural := 0;
      What       : Event;
      Offset     : Integer_64;
      Length     : Unsigned_32;
      Data       : System.Address;
      Ok         : Boolean;
      Changed    : Boolean;
      A          : Action;
      Error      : int;

      procedure Background_Step is
      begin
         Requests := 0;
         Clear_Dirty (Changed);
         Next (S, A);
         if A.Kind in Nothing | Blocked then
            Work_Left := False;
            if Changed then
               Commit (S, Ok);
            end if;
         else
            Cached := False;
            Work.Perform (A);
            Update_Size;
         end if;
      end Background_Step;

   begin
      --  Parity left in doubt by a power loss comes first.
      loop
         Next (S, A);
         exit when A.Kind /= Resync;
         Work.Perform (A);
      end loop;

      Update_Size;
      Error := Glue_Start
        (To_C (Name), To_C (Socket_Path (Name)), int (Major));
      if Error /= 0 then
         Glue_Finish;
         raise Refused with "cannot create the device: "
           & GNAT.OS_Lib.Errno_Message (Err => Integer (Error))
           & " (is the pud module loaded?)";
      end if;
      Serving := True;

      loop
         Ok := True;
         What := Glue_Wait ((if Work_Left then 0 else 1000), Offset, Length,
                            Data);
         case What is
            when No_Event =>
               Background_Step;
            when Read_Event | Write_Event =>
               Transfer (What = Write_Event, Offset, Length, Data, Ok);
               Glue_Reply (if Ok then 0 else 1);
               Requests := Requests + 1;
               if Work_Left and then Requests >= Requests_Per_Step then
                  Background_Step;
               end if;
            when Flush_Event =>
               Raid.IO.Flush (Ok);
               Glue_Reply (if Ok then 0 else 1);
            when Command_Event =>
               Serve_Command;
               Work_Left := True;
               exit when Stop_Serving;
            when Stop_Event =>
               exit when Glue_Is_Open = 0;
               Put_Line (Standard_Error,
                         "raid: the device is in use; unmount it first");
            when Failed_Event =>
               Glue_Finish;
               raise Refused with "the device was not registered; try another "
                 & "--major";
         end case;
      end loop;

      Ok := True;
      Clear_Dirty (Changed);
      Commit (S, Ok);
      Glue_Finish;
      Check_IO (Ok);
      Put_Line ("Stopped.");
   end Run;

   function Forward return Natural is
      Text : String (1 .. 65_535);
      Last : Natural := 0;
   begin
      for Item of Options.Command_Line loop
         if Last + Item'Length + 1 > Text'Last then
            raise Options.Usage_Error with "the command is too long";
         end if;
         Text (Last + 1 .. Last + Item'Length + 1) := Item & ASCII.NUL;
         Last := Last + Item'Length + 1;
      end loop;
      return Natural
        (Glue_Forward (int (Server_Connection),
                       To_C (Text (1 .. Last), Append_Nul => False),
                       int (Last)));
   end Forward;

end Server;
