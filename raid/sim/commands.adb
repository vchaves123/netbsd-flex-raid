with Ada.Exceptions;    use Ada.Exceptions;
with Ada.Strings.Fixed; use Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;       use Ada.Text_IO;
with Interfaces.C;
with Disk_Files;
with In_Module;
with Options;           use Options;
with Raid;              use Raid;
with Raid.Data;
with Raid.Engine;       use Raid.Engine;
with Raid.Layout;
with Raid.Map;
with Raid.Parity;
with Raid.Tables;       use Raid.Tables;
with Show;              use Show;
with Store;             use Store;
with Server;
with Tags;
with Work;

package body Commands is

   S : State renames Store.Current;

   function Arg (I : Positive) return String is (Arguments (I));

   procedure Expect (Count : Natural; What : String) is
   begin
      if Natural (Arguments.Length) /= Count then
         raise Usage_Error with "expected " & What;
      end if;
   end Expect;

   --  Without a terminal there is nobody to ask, so a script needs --yes.
   --  Only show what a change would do. Works while the array is in use.
   function Previewing return Boolean is (Has ("--preview"));

   procedure Confirm is
      function Isatty (Fd : Interfaces.C.int) return Interfaces.C.int
        with Import, Convention => C, External_Name => "isatty";
      use type Interfaces.C.int;
   begin
      if Previewing then
         raise Previewed;
      elsif Has ("--yes") then
         return;
      end if;
      if Serving then
         raise Refused with "confirmation needed; use --yes while the array is "
           & "being served";
      end if;
      if Isatty (0) = 0 then
         raise Refused with "confirmation needed; use --yes in a script";
      end if;
      New_Line;
      Put ("Continue? [y/N] ");
      declare
         Answer : constant String := Get_Line;
      begin
         if Answer /= "y" and then Answer /= "Y" and then Answer /= "yes" then
            raise Cancelled;
         end if;
      end;
   exception
      when End_Error =>
         raise Cancelled;
   end Confirm;

   function Volume_Image (Slices : Natural) return String is
     (Size_Image (Disk_Offset (Slices) * Slice_Bytes (S)));

   --  The same size in the units that other programs ask for.
   function Exact_Image (Bytes : Disk_Offset) return String is
     (Size_Image (Bytes) & " ="
      & Disk_Offset'Image (Bytes / 2 ** 20) & " MiB ="
      & Disk_Offset'Image (Bytes / 1024) & " KiB ="
      & Disk_Offset'Image (Bytes / 512) & " sectors ="
      & Disk_Offset'Image (Bytes) & " bytes");

   function Spares_Image (Spares, Disks : Natural) return String is
     (Image (Spares) & " (recommended: "
      & Image (Raid.Layout.Recommended_Spares (Disks)) & ")");

   procedure Check_Spares (Spares, Disks : Natural) is
   begin
      if Spares < Raid.Layout.Recommended_Spares (Disks) then
         Line ("Warning", "fewer spares than the recommended 1 per 12 disks");
      end if;
   end Check_Spares;

   --  Refuse settings that cannot hold one zone.
   procedure Check_Shape (Kind : Raid_Kind; Disks, Spares, Cap : Natural) is
      Least : constant Positive := Raid.Layout.Min_Width (Kind);
   begin
      if Spares > 3 then
         raise Refused with "at most 3 spares";
      elsif Disks > Max_Disks then
         raise Refused with "at most" & Max_Disks'Image & " disks";
      elsif Disks < Least then
         raise Refused with Kind_Image (Kind) & " needs at least "
           & Image (Least) & " disks plus spares";
      elsif Disks < Least + Spares then
         declare
            Short : constant Positive := Least + Spares - Disks;
         begin
            raise Refused with Kind_Image (Kind) & " with "
              & Image (Spares) & " spare" & (if Spares = 1 then "" else "s")
              & " needs " & Image (Least + Spares) & " disks; use --spares "
              & Image (Disks - Least) & " or add " & Image (Short) & " disk"
              & (if Short = 1 then "" else "s");
         end;
      elsif Cap > Max_Disks or else (Kind /= Mirror and then Cap < Least) then
         raise Refused with "--max-width must be from " & Image (Least)
           & " to" & Max_Disks'Image;
      end if;
   end Check_Shape;

   procedure Check_Repeated (First : Positive) is
   begin
      for I in First .. Arguments.Last_Index loop
         for J in First .. I - 1 loop
            if Arg (I) = Arg (J) then
               raise Refused with Arg (I) & " is repeated";
            end if;
         end loop;
      end loop;
   end Check_Repeated;

   Work_Options : constant String := 
     " --yes --steps --crash-after --sync ";

   Change_Options : constant String := Work_Options & "--preview ";

   --  From here on, count writes towards the simulated power loss.
   procedure Arm_Crash is
   begin
      if Has ("--crash-after") then
         Disk_Files.Crash_After
           (Positive'Max (1, Number ("--crash-after", 1)));
      end if;
   end Arm_Crash;

   procedure Create is
      Disks   : Natural;
      Kind    : Raid_Kind;
      Spares  : Natural;
      Cap     : Natural;
      Piece   : Disk_Offset;
      Largest : Natural := 0;
      Ok      : Boolean := True;

      Largest_Piece : constant := Max_Piece_Blocks * Block_Bytes;

      --  At most 256 pieces on the smallest disk, so that larger disks can
      --  take its place later.
      function Default_Piece return Disk_Offset is
         Smallest : Disk_Offset := Disk_Offset'Last;
         Result   : Disk_Offset := (if On_Devices then 2 ** 29 else 2 ** 20);
      begin
         for D in 2 .. Disks + 1 loop
            Check_Same_Sort (Arg (D));
            Smallest := Disk_Offset'Min (Smallest, Size_Of (Arg (D)));
         end loop;
         while Disks > 0 and then Result < Largest_Piece
           and then Smallest / Result > 256
         loop
            Result := Result * 2;
         end loop;
         return Result;
      end Default_Piece;
   begin
      Parse (" --type --spares --max-width --slack --piece --size --journal"
             & " --yes --sync ");
      if Arguments.Is_Empty then
         raise Usage_Error with "expected an array name and its disks";
      elsif not Has ("--type") then
         raise Usage_Error with "--type is required: mirror, raid5 or raid6";
      end if;
      Kind := Options.Kind ("--type");
      Disks := Natural (Arguments.Length) - 1;
      Spares := Number ("--spares", Raid.Layout.Recommended_Spares (Disks));
      Cap := Number ("--max-width", 12);
      if Disks > 0 then
         On_Devices := Is_Device (Arg (2));
      end if;
      Piece := Size ("--piece", Default_Piece);
      if Arg (1)'Length not in 1 .. 32 then
         raise Refused with "the array name must have 1 to 32 characters";
      elsif Piece not in Block_Bytes .. Largest_Piece
        or else Piece mod Block_Bytes /= 0
      then
         raise Refused with "--piece must be a multiple of 64K, up to 2T";
      end if;
      Check_Shape (Kind, Disks, Spares, Cap);
      Check_Repeated (2);
      if Array_Exists (Arg (1)) then
         raise Refused with "an array named " & Arg (1)
           & " already exists here";
      end if;

      Clear (S);
      S.Array_Id := New_Uid;
      S.Name_Last := Arg (1)'Length;
      S.Name := Head (Arg (1), 32);
      S.Piece_Blocks := Positive (Piece / Block_Bytes);
      --  Files are only for tests, and may be too small for a journal.
      S.Journal_Blocks :=
        Natural
          (Size ("--journal", (if On_Devices then Journal_Bytes else 0))
           / Block_Bytes);
      S.Slack := Number ("--slack", 2);
      S.Pieces := Natural'Last;
      for D in 0 .. Disks - 1 loop
         Check_Unclaimed (Arg (D + 2));
         declare
            Fit : constant Natural :=
              Pieces_In (Arg (D + 2), S.Piece_Blocks, S.Journal_Blocks);
         begin
            S.Pieces := Natural'Min (S.Pieces, Fit);
            Largest := Natural'Max (Largest, Fit);
         end;
         S.Disks (D) := (Working, False, New_Uid);
      end loop;
      if S.Journal_Blocks > 4096 then
         raise Refused with "the journal takes at most 256M";
      elsif S.Journal_Blocks in 1 .. 15 then
         raise Refused with "the journal needs at least 1M";
      end if;
      if S.Pieces > Max_Pieces then
         raise Refused with "the disks hold " & Image (S.Pieces)
           & " pieces, more than" & Max_Pieces'Image
           & "; use a larger --piece";
      elsif S.Pieces <= S.Slack then
         raise Refused with "the smallest disk is too small";
      end if;
      S.Current.Kind := Kind;
      S.Current.Spares := Spares;
      S.Current.Cap := Cap;
      S.Current.Width := Raid.Layout.Array_Width (Kind, Disks, Spares, Cap);
      S.Current.Slices := Raid.Layout.Capacity
        (Kind, Disks, Spares, S.Pieces - S.Slack, S.Current.Width);
      if Has ("--size") then
         S.Current.Slices := Natural
           (Disk_Offset'Min
              (Disk_Offset (S.Current.Slices),
               (Size ("--size", 0) + Slice_Bytes (S) - 1)
               / Slice_Bytes (S)));
      end if;
      S.Target := S.Current;
      Allocate_All (S, Ok);
      if not Ok or else S.Current.Slices = 0 then
         raise Refused with "the disks are too small for this array";
      end if;

      Line ("Array", Arg (1));
      Line ("Type", Kind_Image (Kind) & " (survives "
            & Image (Raid.Layout.Parities (Kind)) & " failure"
            & (if Kind = Raid6 then "s)" else ")"));
      Line ("Disks", Image (Disks) & " x "
            & Size_Image (Disk_Offset (S.Pieces) * Piece));
      Line ("Spares", Spares_Image (Spares, Disks));
      Line ("Width", Width_Image (Kind, S.Current.Width));
      Line ("Capacity", Volume_Image (S.Current.Slices));
      if Largest > S.Pieces then
         Line ("Note", "larger disks leave up to "
               & Volume_Image (Largest - S.Pieces) & " unused");
      end if;
      Check_Spares (Spares, Disks);
      Line ("Warning", "all data on these disks will be lost");
      Confirm;

      for D in 0 .. Disks - 1 loop
         Join (D, Arg (D + 2));
      end loop;
      Raid.Data.Commit (S, Ok);
      Check_IO (Ok);
      Put_Line ("Array " & Arg (1) & " created.");
   end Create;

   procedure Status is
   begin
      Parse ("");
      Expect (1, "an array name");
      if In_Module.Load (Arg (1)) then
         Show.Status (S, Attached => True);
      else
         Load (Arg (1), Write => False);
         Show.Status (S);
      end if;
   end Status;

   procedure Map is
      First : Slot := 0;
      Last  : Slot := Slot'Last;
   begin
      Parse (" --zone --disks ");
      Expect (1, "an array name");
      if Has ("--disks") then
         declare
            Value : constant String := Text ("--disks");
            Dash  : constant Natural := Index (Value, "-");
         begin
            First := Slot'Value
              (Value (Value'First
                      .. (if Dash = 0 then Value'Last else Dash - 1)));
            Last := (if Dash = 0 then First
                     else Slot'Value (Value (Dash + 1 .. Value'Last)));
         exception
            when Constraint_Error =>
               raise Usage_Error with "--disks takes a range such as 0-11";
         end;
      end if;
      if not In_Module.Load (Arg (1)) then
         Load (Arg (1), Write => False);
      end if;
      if Has ("--zone") then
         Show.Zone_Map (S, Number ("--zone", 0), First, Last);
      else
         Show.Map (S, First, Last);
      end if;
   end Map;

   procedure Wipe is
   begin
      Parse (" --yes ");
      Expect (1, "one disk");
      if not Has_Metadata (Arg (1)) then
         Put_Line (Arg (1) & " holds no array; nothing to do.");
         return;
      end if;
      Line ("Wipe", Arg (1));
      Line ("Warning", "its array will no longer recognize this disk");
      Confirm;
      Store.Wipe (Arg (1));
      Put_Line (Arg (1) & " is free to use.");
   end Wipe;

   --  Shared by write and check; too large for the stack.
   Buffer : Raid.Data.Stripe;

   --  Mark the zone about to be written and release the previous one, so that
   --  after a power loss only marked zones need their parity recomputed.
   procedure Mark_Dirty (Id, Previous : Any_Zone; Ok : in out Boolean) is
   begin
      if Previous /= None then
         S.Zones (Previous).Dirty := False;
      end if;
      if Id /= None then
         Raid.Data.Open_Zone (S, Id, Ok);
      end if;
      --  Written without the journal.
      S.Journaled := False;
      Raid.Data.Commit (S, Ok);
   end Mark_Dirty;

   procedure Write is
      Volume  : Disk_Offset;
      First   : Disk_Offset;
      Length  : Disk_Offset;
      Ok      : Boolean := True;
      Active  : Any_Zone := None;
      Changed : Raid.Parity.Flag_List := (others => False);
      Where   : Raid.Data.Place := (None, 0, 0);
      Next    : Raid.Data.Place;
      Matches : Boolean;

      function Place_Of (Block : Disk_Offset) return Raid.Data.Place is
        (Raid.Data.Locate
           (S, Slice_Id (Block / Disk_Offset (S.Piece_Blocks)),
            Natural (Block mod Disk_Offset (S.Piece_Blocks))));

      procedure Finish_Stripe is
      begin
         if Where.Zone /= None then
            Raid.Data.Write_Stripe
              (S, Where.Zone, Where.Stripe, Buffer, Changed, Ok);
            Changed := (others => False);
         end if;
      end Finish_Stripe;

   begin
      Parse (" --all --offset --length --crash-after --sync ");
      Expect (1, "an array name");
      if Has ("--all") = (Has ("--offset") or else Has ("--length")) then
         raise Usage_Error with "use --all, or --offset and --length";
      elsif not Has ("--all") and then not Has ("--length") then
         raise Usage_Error with "--length is required";
      end if;
      Load (Arg (1), Write => True);
      if Serving then
         raise Refused with "write would destroy the file system; stop the "
           & "server first";
      end if;
      Volume := Disk_Offset (S.Current.Slices) * Slice_Bytes (S);
      First := Size ("--offset", 0);
      Length := Size ("--length", Volume);
      if First mod Block_Bytes /= 0 or else Length mod Block_Bytes /= 0 then
         raise Refused with "offset and length must be multiples of 64K";
      elsif First > Volume or else Length > Volume - First then
         raise Refused with "beyond the end of the volume ("
           & Size_Image (Volume) & ")";
      elsif Any_Dead (S) then
         raise Refused with "the array has lost data";
      end if;
      Arm_Crash;

      for B in First / Block_Bytes .. (First + Length) / Block_Bytes - 1 loop
         Next := Place_Of (B);
         if Next.Zone /= Where.Zone or else Next.Stripe /= Where.Stripe then
            Finish_Stripe;
            if Next.Zone /= Active then
               Mark_Dirty (Next.Zone, Active, Ok);
               Active := Next.Zone;
            end if;
            Raid.Data.Read_Stripe
              (S, Next.Zone, Next.Stripe, Buffer, Matches, Ok);
         end if;
         Where := Next;
         Tags.Fill (Buffer.Data (Next.Index), B);
         Changed (Next.Index) := True;
         Check_IO (Ok);
      end loop;
      Finish_Stripe;
      if Active /= None then
         Mark_Dirty (None, Active, Ok);
      end if;
      Check_IO (Ok);
      Put_Line ("Wrote " & Size_Image (Length) & ".");
   end Write;

   procedure Check is
      --  Large arrays have more than fit in a Natural.
      Written, Empty, Wrong, Lost : Disk_Offset := 0;
      Good, Bad : Disk_Offset := 0;
      Stored    : Boolean;
      Slice     : Any_Slice;
      Position  : Natural;
      --  Blocks are in two zones while a new one is written.
      Building  : Boolean;
      First     : Natural;
      Ok        : Boolean := True;
      Matches   : Boolean;
      --  Only the write command leaves tags to compare with.
      Has_Tags    : Boolean;
   begin
      Parse (" --parity ");
      Expect (1, "an array name");
      Load (Arg (1), Write => False);
      Has_Tags := not Has ("--parity") and then not Serving;
      Building := S.Job.Active and then S.Job.Kind = Build_Job;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use and then Dead (S.Zones (Id)) then
            Lost := Lost + Disk_Offset (Slice_Total (S.Zones (Id)))
                           * Disk_Offset (S.Piece_Blocks);
         elsif S.Zones (Id).In_Use and then S.Zones (Id).Blank
           and then not Building
         then
            Good := Good + Disk_Offset (S.Piece_Blocks);
            for Slice of S.Zones (Id).Slices loop
               if Slice /= None and then Slice < S.Current.Slices then
                  Empty := Empty + Disk_Offset (S.Piece_Blocks);
               end if;
            end loop;
         elsif S.Zones (Id).In_Use then
            First := S.Piece_Blocks;
            if Building and then S.Job.Zone = Id then
               First := S.Job.Saved;
            end if;
            for Number in 0 .. First - 1 loop
               Raid.Map.Get (S, Id, Number, Stored, Ok);
               if Stored then
                  Raid.Data.Read_Stripe (S, Id, Number, Buffer, Matches, Ok);
               else
                  Matches := True;
               end if;
               if Matches then
                  Good := Good + 1;
               else
                  Bad := Bad + 1;
               end if;
               for I in 0 .. Raid.Layout.Data_Columns
                                (S.Zones (Id).Kind, S.Zones (Id).Width) - 1
               loop
                  declare
                     Block : constant Natural :=
                       Number * Raid.Layout.Data_Columns
                         (S.Zones (Id).Kind, S.Zones (Id).Width) + I;
                     Logical : Disk_Offset;
                  begin
                     Position := Block / S.Piece_Blocks;
                     Slice :=
                       (if Building and then S.Job.Zone = Id
                        then S.Job.Slices (Position)
                        else S.Zones (Id).Slices (Position));
                     --  Ignore space the volume does not use yet, and blocks
                     --  that were copied to another zone.
                     if Has_Tags and then Slice /= None
                       and then Slice < S.Current.Slices
                       and then Raid.Data.Locate
                                  (S, Slice, Block mod S.Piece_Blocks).Zone = Id
                     then
                        Logical :=
                          Disk_Offset (Slice) * Disk_Offset (S.Piece_Blocks)
                          + Disk_Offset (Block mod S.Piece_Blocks);
                        case (if Stored
                              then Tags.Classify (Buffer.Data (I), Logical)
                              else Tags.Empty) is
                           when Tags.Right => Written := Written + 1;
                           when Tags.Empty => Empty := Empty + 1;
                           when Tags.Wrong =>
                              Wrong := Wrong + 1;
                              if Wrong <= 10 then
                                 Put_Line
                                   ("wrong data in volume block"
                                    & Logical'Image & ", zone " & Image (Id)
                                    & ", stripe " & Image (Number));
                              end if;
                        end case;
                     end if;
                  end;
               end loop;
            end loop;
         end if;
      end loop;
      Check_IO (Ok);
      if Has_Tags then
         Line ("Blocks", Image (Written) & " written, " & Image (Empty)
               & " empty, " & Image (Wrong) & " wrong, " & Image (Lost)
               & " lost");
      end if;
      Line ("Parity", Image (Good) & " stripes ok, " & Image (Bad) & " bad");
      if Wrong + Lost + Bad > 0 then
         raise Refused with "the check found errors";
      elsif Has_Tags and then Written + Empty
        /= Disk_Offset (S.Current.Slices) * Disk_Offset (S.Piece_Blocks)
      then
         raise Refused with "part of the volume has no place on the disks";
      end if;
   end Check;

   function Plural (Count : Natural; What : String) return String is
     (Image (Count) & " " & What & (if Count = 1 then "" else "s"));

   --  Save the tables and do the work they call for, until it ends or the
   --  number of steps the user asked for is reached.
   procedure Do_Work is
      A       : Action;
      Ok      : Boolean := True;
      Left    : Natural := Number ("--steps", Natural'Last);
      Done    : array (Data_Action) of Natural := (others => 0);
      Synced  : Natural := 0;
      Stopped : Boolean := False;
   begin
      Arm_Crash;
      Raid.Data.Commit (S, Ok);
      Check_IO (Ok);
      Erase_Released;
      if Serving then
         Put_Line ("Any work left goes on in the background; see: raid status "
                   & S.Name (1 .. S.Name_Last));
         return;
      end if;
      loop
         Next (S, A);
         exit when A.Kind in Nothing | Blocked;
         if A.Kind in Data_Action then
            if Left = 0 then
               Stopped := True;
               exit;
            end if;
            Left := Left - 1;
            Done (A.Kind) := Done (A.Kind) + 1;
         elsif A.Kind = Resync then
            Synced := Synced + 1;
         end if;
         Work.Perform;
      end loop;

      if Synced > 0 then
         Put_Line ("Recomputed the parity of " & Plural (Synced, "zone")
                   & " after a power loss.");
      end if;
      if Done (Rebuild) > 0 then
         Put_Line ("Rebuilt " & Plural (Done (Rebuild), "piece") & ".");
      end if;
      if Done (Move) > 0 then
         Put_Line ("Moved " & Plural (Done (Move), "piece") & ".");
      end if;
      if Done (Build) > 0 then
         Put_Line ("Wrote " & Plural (Done (Build), "new zone") & ".");
      end if;
      if Stopped then
         Put_Line ("Stopped early. Continue with: raid resume "
                   & S.Name (1 .. S.Name_Last));
      elsif A.Kind = Blocked then
         Put_Line ("The work is paused until the failed disk is replaced.");
      elsif Protection (S) < 0 then
         Put_Line ("Data was lost: too many disks failed.");
      elsif Protection (S) < Raid.Layout.Parities (S.Current.Kind) then
         Put_Line ("No spare space left: degraded until the failed disk is "
                   & "replaced.");
      else
         Put_Line ("Done.");
      end if;
   end Do_Work;

   procedure Fail is
      D    : Slot;
      Dies : Boolean := False;
   begin
      Parse (Work_Options);
      Expect (2, "an array name and a disk");
      if In_Module.Load (Arg (1)) then
         D := Find_Disk (Arg (2));
         In_Module.Fail (Arg (1), D);
         Put_Line ("Disk " & Image (D) & " left the array.");
         return;
      end if;
      Load (Arg (1), Write => True);
      D := Find_Disk (Arg (2));
      if S.Disks (D).State = Failed then
         raise Refused with Arg (2) & " has already failed";
      end if;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use and then Holds (S.Zones (Id), D)
           and then Lost_Count (S.Zones (Id))
                    = Raid.Layout.Parities (S.Zones (Id).Kind)
         then
            Dies := True;
         end if;
      end loop;
      if Dies then
         Line ("Warning", "the array does not survive this failure; data "
               & "will be lost");
         Confirm;
      end if;
      if not S.Reorganizing then
         S.Steps_Done := 0;
      end if;
      --  The file of a failed disk is never read or written again.
      if D = S.Swap_From then
         Disk_Files.Detach (D);
         Promote (D, S.Swap_To);
      else
         Disk_Files.Detach (D);
      end if;
      Lose_Disk (S, D);
      Put_Line ("Disk " & Image (D) & " failed.");
      Do_Work;
   end Fail;

   procedure Check_New_Disk (Path : String) is
      Needed : constant Natural := S.Pieces;
   begin
      Check_Unclaimed (Path);
      if Pieces_In (Path, S.Piece_Blocks, S.Journal_Blocks) < Needed then
         raise Refused with Path & " is too small: it holds "
           & Plural (Pieces_In (Path, S.Piece_Blocks, S.Journal_Blocks), "piece")
           & " and the array uses " & Image (Needed);
      end if;
   end Check_New_Disk;

   procedure Replace is
      Old    : Slot;
      Broken : Boolean;
      Attached : Boolean;
      Uid    : constant U64 := New_Uid;
      Result : Summary;
   begin
      Parse (Work_Options);
      Expect (3, "an array name, the old disk and the new disk");
      Attached := In_Module.Load (Arg (1));
      if not Attached then
         Load (Arg (1), Write => True);
      end if;
      Old := Find_Disk (Arg (2));
      Broken := S.Disks (Old).State = Failed;
      Check_New_Disk (Arg (3));
      if Any_Dead (S) then
         raise Refused with "the array has lost data";
      elsif S.Swap_From /= None then
         raise Refused with "another disk is being replaced; run: raid resume "
           & Arg (1);
      elsif S.Disks (Old).Leaving then
         raise Refused with Arg (2) & " is leaving the array";
      elsif S.Reorganizing and then not Broken then
         raise Refused with "a reorganization is in progress; run: raid "
           & "resume " & Arg (1);
      end if;
      if Broken then
         S.Disks (Old) := (Working, False, Uid);
         S.Rebalance := True;
      else
         for D in Slot loop
            if S.Disks (D).State = Unused then
               S.Swap_To := D;
            end if;
         end loop;
         S.Swap_From := Old;
         S.Disks (S.Swap_To) := (Working, False, Uid);
      end if;
      if not S.Reorganizing then
         S.Steps_Done := 0;
      end if;
      Plan (S, Result);
      Line ("Replace", "disk " & Image (Old) & ", "
            & Ada.Strings.Unbounded.To_String (Paths (Old)) & " -> "
            & Arg (3));
      Line ("Work", "rebuild " & Plural (Result.Rebuilds, "piece")
            & ", copy " & Plural (Result.Moves, "piece"));
      Confirm;
      if Attached then
         In_Module.Replace (Arg (1), Old, Arg (3), Uid);
         Put_Line ("The work goes on in the background; see: raid status "
                   & Arg (1));
         return;
      end if;
      Join ((if Broken then Old else S.Swap_To), Arg (3));
      Do_Work;
   end Replace;

   procedure Resume is
   begin
      Parse (Work_Options);
      Expect (1, "an array name");
      Load (Arg (1), Write => True);
      Do_Work;
   end Resume;

   function Capacity_Now return Natural is
     (Raid.Layout.Capacity
        (S.Current.Kind, Disk_Count (S), S.Current.Spares,
         S.Pieces - S.Slack, S.Current.Width));

   --  The array is in the kernel module, which does the work. Joining has the
   --  new disks.
   Attached : Boolean := False;
   Joining  : Path_List;

   procedure Load_To_Change is
   begin
      Joining := (others => Ada.Strings.Unbounded.Null_Unbounded_String);
      Attached := In_Module.Load (Arg (1));
      if not Attached then
         Load (Arg (1), Write => not Previewing);
      end if;
   end Load_To_Change;

   procedure Start_Work (Shrink : Boolean := False) is
   begin
      if not Attached then
         Do_Work;
         return;
      end if;
      if Has ("--steps") or else Has ("--crash-after") then
         raise Refused with "--steps and --crash-after do not work while the "
           & "array is attached";
      end if;
      In_Module.Change (Arg (1), Joining, Shrink);
      Put_Line (if Shrink then "Done."
                else "The work goes on in the background; see: raid status "
                     & Arg (1));
   end Start_Work;

   --  Conditions to start any change of shape.
   procedure Check_Ready is
   begin
      if Any_Dead (S) then
         raise Refused with "the array has lost data";
      elsif Failed_Count (S) > 0 then
         raise Refused with "a disk has failed; replace it first";
      elsif S.Reorganizing or else S.Swap_From /= None or else S.Rebalance
      then
         raise Refused with "other work is in progress; "
           & (if Attached then "see: raid status " else "run: raid resume ")
           & Arg (1);
      end if;
   end Check_Ready;

   --  Move the array to new settings. The disks in S already include the new
   --  ones and mark those that leave. Old_* describe the array before that.
   procedure Reorganize
     (Kind : Raid_Kind; Spares, Cap : Natural;
      Old_Disks, Old_Capacity : Natural)
   is
      Disks  : constant Natural := Disk_Count (S);
      Old    : constant Settings := S.Current;
      T      : Settings := (Kind, 2, Spares, Cap, Old.Slices);
      Room   : Natural;
      Result : Summary;

      function Change (Before, After : String) return String is
        (if Before = After then Before else Before & " -> " & After);
   begin
      Check_Shape (Kind, Disks, Spares, Cap);
      T.Width := Raid.Layout.Array_Width (Kind, Disks, Spares, Cap);
      Room := Raid.Layout.Capacity
        (Kind, Disks, Spares, S.Pieces - S.Slack, T.Width);
      if Old.Slices > Room then
         declare
            Bytes : constant Disk_Offset :=
              Disk_Offset (Room) * Slice_Bytes (S);
         begin
            Line ("Volume now", Volume_Image (Old.Slices));
            Line ("Size left", Exact_Image (Bytes));
            New_Line;
            Put_Line ("The volume must be made smaller first:");
            Put_Line ("  1. unmount it, and shrink the file system. For FFSv1:");
            Put_Line ("     resize_ffs -y -s" & Disk_Offset'Image (Bytes / 512)
                      & " /dev/rflex-" & S.Name (1 .. S.Name_Last));
            Put_Line ("     fsck_ffs -f /dev/rflex-"
                      & S.Name (1 .. S.Name_Last));
            Put_Line ("  2. raid resize " & Arg (1) & " --size"
                      & Disk_Offset'Image (Bytes / 1024) & "K");
            Put_Line ("  3. repeat this command"
                      & (if Previewing then " without --preview" else ""));
         end;
         if Previewing then
            raise Previewed;
         end if;
         raise Refused with "the volume has " & Volume_Image (Old.Slices)
           & " and the result holds " & Volume_Image (Room)
           & "; shrink the file system first";
      end if;
      --  A volume that used all the space keeps using all of it.
      if Old.Slices = Old_Capacity then
         T.Slices := Room;
      end if;
      S.Target := T;
      S.Reorganizing := True;
      S.Steps_Done := 0;
      Plan (S, Result);
      if not Result.Feasible then
         raise Refused with "there is not enough free space to move the data;"
           & " use a smaller volume or more slack";
      end if;

      if Kind /= Old.Kind then
         Line ("Type", Kind_Image (Old.Kind) & " -> " & Kind_Image (Kind));
      end if;
      Line ("Disks", Change (Image (Old_Disks), Image (Disks)));
      Line ("Spares", Change (Image (Old.Spares), Image (Spares))
            & " (recommended: "
            & Image (Raid.Layout.Recommended_Spares (Disks)) & ")");
      Line ("Width", Change (Width_Image (Old.Kind, Old.Width),
                             Width_Image (Kind, T.Width)));
      Line ("Capacity", Change (Volume_Image (Old.Slices),
                                Volume_Image (T.Slices))
            & (if T.Slices = Old.Slices then "" else " when finished"));
      if Previewing then
         Line ("Exactly", Exact_Image (Disk_Offset (T.Slices)
                                       * Slice_Bytes (S)));
      end if;
      Line ("Work",
            (if Steps (Result) = 0 then "none"
             elsif Result.Copied >= Old.Slices then "rewrite all data"
             else "move " & Plural (Result.Moves, "piece") & ", write "
                  & Plural (Result.Builds, "zone")));
      Check_Spares (Spares, Disks);
      if Raid.Layout.Parities (Kind) < Raid.Layout.Parities (Old.Kind) then
         Line ("Warning", "protection drops from "
               & Plural (Raid.Layout.Parities (Old.Kind), "failure") & " to "
               & Image (Raid.Layout.Parities (Kind)));
      end if;
      Confirm;
   end Reorganize;

   procedure Add is
      Before, Room : Natural;
      Target       : Any_Slot;
   begin
      Parse (Change_Options & "--spares ");
      if Natural (Arguments.Length) < 2 then
         raise Usage_Error with "expected an array name and its new disks";
      end if;
      Check_Repeated (2);
      Load_To_Change;
      Check_Ready;
      Before := Disk_Count (S);
      Room := Capacity_Now;
      if Before + Arguments.Last_Index - 1 > Max_Disks then
         raise Refused with "at most" & Max_Disks'Image & " disks";
      end if;
      for I in 2 .. Arguments.Last_Index loop
         Check_New_Disk (Arg (I));
         Target := None;
         for D in reverse Slot loop
            if S.Disks (D).State = Unused then
               Target := D;
            end if;
         end loop;
         S.Disks (Target) := (Working, False, New_Uid);
         if Attached then
            Joining (Target) :=
              Ada.Strings.Unbounded.To_Unbounded_String (Arg (I));
         else
            Join (Target, Arg (I));
         end if;
      end loop;
      Reorganize (S.Current.Kind, Number ("--spares", S.Current.Spares),
                  S.Current.Cap, Before, Room);
      Start_Work;
   end Add;

   procedure Remove is
      Before, Room : Natural;
      D            : Slot;
   begin
      Parse (Change_Options);
      if Natural (Arguments.Length) < 2 then
         raise Usage_Error with "expected an array name and the disks to "
           & "remove";
      end if;
      Load_To_Change;
      Check_Ready;
      Before := Disk_Count (S);
      Room := Capacity_Now;
      for I in 2 .. Arguments.Last_Index loop
         D := Find_Disk (Arg (I));
         if S.Disks (D).Leaving then
            raise Refused with Arg (I) & " is repeated";
         end if;
         S.Disks (D).Leaving := True;
      end loop;
      Reorganize (S.Current.Kind, S.Current.Spares, S.Current.Cap, Before,
                  Room);
      Start_Work;
   end Remove;

   procedure Convert is
   begin
      Parse (Change_Options & "--type ");
      Expect (1, "an array name");
      if not Has ("--type") then
         raise Usage_Error with "--type is required: mirror, raid5 or raid6";
      end if;
      Load_To_Change;
      Check_Ready;
      if Options.Kind ("--type") = S.Current.Kind then
         raise Refused with "the array is already "
           & Kind_Image (S.Current.Kind);
      end if;
      Reorganize (Options.Kind ("--type"), S.Current.Spares, S.Current.Cap,
                  Disk_Count (S), Capacity_Now);
      Start_Work;
   end Convert;

   procedure Set is
   begin
      Parse (Change_Options & "--spares --max-width ");
      Expect (1, "an array name");
      if not Has ("--spares") and then not Has ("--max-width") then
         raise Usage_Error with "use --spares or --max-width";
      end if;
      Load_To_Change;
      Check_Ready;
      Reorganize
        (S.Current.Kind, Number ("--spares", S.Current.Spares),
         Number ("--max-width", S.Current.Cap), Disk_Count (S), Capacity_Now);
      Start_Work;
   end Set;

   procedure Resize is
      Slices : Disk_Offset;
      Result : Summary;
   begin
      Parse (Change_Options & "--size ");
      Expect (1, "an array name");
      if not Has ("--size") then
         raise Usage_Error with "--size is required";
      end if;
      Load_To_Change;
      Check_Ready;
      --  Round up, so that a file system of this size always fits.
      Slices := (Size ("--size", 0) + Slice_Bytes (S) - 1) / Slice_Bytes (S);
      if Slices = 0 then
         raise Refused with "the size must be greater than zero";
      elsif Slices > Disk_Offset (Capacity_Now) then
         raise Refused with "the array holds at most "
           & Volume_Image (Capacity_Now);
      elsif Slices = Disk_Offset (S.Current.Slices) then
         Put_Line ("The volume already has this size.");
         return;
      end if;
      Line ("Volume", Volume_Image (S.Current.Slices) & " -> "
            & Volume_Image (Natural (Slices)));
      Line ("New size", Exact_Image (Slices * Slice_Bytes (S)));
      if Slices < Disk_Offset (S.Current.Slices) then
         if (if Attached then In_Module.Is_Open else Device_In_Use)
           and then not Previewing then
            raise Refused with "the device is in use; unmount it first";
         end if;
         Line ("Warning", "shrink the file system first; everything beyond "
               & "the new size will be lost");
         Confirm;
         for I in Natural (Slices) .. S.Current.Slices - 1 loop
            Drop_Slice (S, I);
         end loop;
         S.Current.Slices := Natural (Slices);
         S.Target := S.Current;
         Start_Work (Shrink => True);
         return;
      else
         S.Target := S.Current;
         S.Target.Slices := Natural (Slices);
         S.Reorganizing := True;
         S.Steps_Done := 0;
         Plan (S, Result);
         if not Result.Feasible then
            raise Refused with "there is not enough free space";
         end if;
         Confirm;
      end if;
      Start_Work;
   end Resize;

   procedure Serve is
   begin
      if Serving then
         raise Refused with "the array is already being served";
      end if;
      Parse (" --major --sync --cuts --cut-every ");
      Expect (1, "an array name");
      Load (Arg (1), Write => True);
      if Any_Dead (S) then
         raise Refused with "the array has lost data";
      end if;
      if Has ("--cuts") then
         Disk_Files.Save_Power_Losses
           (Text ("--cuts"), Positive'Max (1, Number ("--cut-every", 100)));
      end if;
      --  Majors 144 to 159 are for local use.
      Server.Run (Arg (1), Number ("--major", 144));
   end Serve;

   procedure Finish (Status : Interfaces.C.int; Message : String) is
      use type Interfaces.C.int;
   begin
      if Status /= 0 then
         raise Refused with Message;
      end if;
      Put_Line (Message);
   end Finish;

   --  Hand the array over to the kernel module, which checks it again.
   procedure Attach is
      use Interfaces.C;

      function Module_Attach
        (Disks : char_array; Length : int; Message : out char_array;
         Size  : int) return int
        with Import, Convention => C, External_Name => "module_attach";

      Names   : Ada.Strings.Unbounded.Unbounded_String;
      Message : char_array (0 .. 255) := (others => nul);
      Status  : int;
   begin
      Parse ("");
      Expect (1, "an array name");
      if Index (Arg (1), "/") > 0 then
         raise Refused with "the name cannot be used for a device";
      end if;
      Load (Arg (1), Write => False);
      if not On_Devices then
         raise Refused with "the module only takes whole disks, not files";
      end if;
      for D in Slot loop
         if S.Disks (D).State = Working and then Disk_Files.Attached (D) then
            Ada.Strings.Unbounded.Append (Names, Paths (D));
            Ada.Strings.Unbounded.Append (Names, ASCII.NUL);
         end if;
      end loop;
      Status := Module_Attach
        (To_C (Ada.Strings.Unbounded.To_String (Names), Append_Nul => False),
         int (Ada.Strings.Unbounded.Length (Names)), Message,
         Message'Length);
      Finish (Status, To_Ada (Message));
   end Attach;

   --  Speed of the background work of an attached array.
   procedure Rate is

      --  In units of 10**6 bytes/s, as disks are sold.
      function Speed (Name : String; Now : Disk_Offset) return Disk_Offset is
        (if Has (Name) then Disk_Offset (Number (Name, 0)) * 1_000_000
         else Now);

      function Rate_Image (Value : Disk_Offset) return String is
        (Trim (Disk_Offset'Image (Value / 1_000_000), Ada.Strings.Left)
         & " MB/s on each disk");
   begin
      Parse (" --min --max ");
      Expect (1, "an array name");
      if not In_Module.Load (Arg (1)) then
         raise Refused with "the array is not attached";
      end if;
      if Has ("--min") or else Has ("--max") then
         In_Module.Set_Rate (Arg (1), Speed ("--min", In_Module.Least),
                             Speed ("--max", In_Module.Most));
         if not In_Module.Load (Arg (1)) then
            return;
         end if;
      end if;
      Line ("Minimum", Rate_Image (In_Module.Least));
      Line ("Maximum", (if In_Module.Most = 0 then "no limit"
                        else Rate_Image (In_Module.Most)));
   end Rate;

   procedure Detach is
      use Interfaces.C;

      function Module_Detach
        (Name : char_array; Message : out char_array; Size : int) return int
        with Import, Convention => C, External_Name => "module_detach";

      Message : char_array (0 .. 255) := (others => nul);
      Status  : int;
   begin
      Parse ("");
      Expect (1, "an array name");
      Status := Module_Detach (To_C (Arg (1)), Message, Message'Length);
      Finish (Status, To_Ada (Message));
   end Detach;

   procedure Stop is
   begin
      Parse ("");
      Expect (1, "an array name");
      Load (Arg (1), Write => False);
      if not Serving then
         raise Refused with "the array is not being served";
      elsif Device_In_Use then
         raise Refused with "the device is in use; unmount it first";
      end if;
      Stop_Serving := True;
      Put_Line ("Stopping.");
   end Stop;

   procedure Run (Name : String) is
   begin
      if Name = "create" then
         Create;
      elsif Name = "status" then
         Status;
      elsif Name = "map" then
         Map;
      elsif Name = "write" then
         Write;
      elsif Name = "check" then
         Check;
      elsif Name = "fail" then
         Fail;
      elsif Name = "replace" then
         Replace;
      elsif Name = "resume" then
         Resume;
      elsif Name = "add" then
         Add;
      elsif Name = "remove" then
         Remove;
      elsif Name = "convert" then
         Convert;
      elsif Name = "set" then
         Set;
      elsif Name = "resize" then
         Resize;
      elsif Name = "wipe" then
         Wipe;
      elsif Name = "serve" then
         Serve;
      elsif Name = "attach" then
         Attach;
      elsif Name = "detach" then
         Detach;
      elsif Name = "rate" then
         Rate;
      elsif Name = "stop" then
         Stop;
      else
         raise Usage_Error with "unknown command " & Name;
      end if;
   end Run;

   --  Options that only make sense when the command does the work itself.
   procedure Check_Served_Options is
   begin
      if Serving
        and then (for some Item of Options.Command_Line =>
                    Item = "--steps" or else Item = "--crash-after")
      then
         raise Refused with "--steps and --crash-after do not work while the "
           & "array is being served";
      end if;
   end Check_Served_Options;

   function Execute return Natural is

      procedure Report (Message : String) is
      begin
         Put_Line (Standard_Error, "raid: " & Message);
      end Report;
   begin
      Check_Served_Options;
      Run (Options.Command_Line.First_Element);
      return 0;
   exception
      when E : Usage_Error =>
         Report (Exception_Message (E));
         return 2;
      when E : Refused =>
         Report (Exception_Message (E));
         return 1;
      when Cancelled =>
         Report ("cancelled; nothing was changed");
         return 1;
      when Previewed =>
         New_Line;
         Put_Line ("Preview only: nothing was changed.");
         return 0;
      when Served_Elsewhere =>
         return Server.Forward;
   end Execute;

end Commands;
