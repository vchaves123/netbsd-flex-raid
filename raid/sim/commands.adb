with Ada.Strings.Fixed; use Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;       use Ada.Text_IO;
with Interfaces.C;
with Disk_Files;
with Options;           use Options;
with Raid;              use Raid;
with Raid.Data;
with Raid.Engine;       use Raid.Engine;
with Raid.Layout;
with Raid.Parity;
with Raid.Tables;       use Raid.Tables;
with Show;              use Show;
with Store;             use Store;
with Tags;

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
   procedure Confirm is
      function Isatty (Fd : Interfaces.C.int) return Interfaces.C.int
        with Import, Convention => C, External_Name => "isatty";
      use type Interfaces.C.int;
   begin
      if Has ("--yes") then
         return;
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

   function Spares_Image (Spares, Disks : Natural) return String is
     (Image (Spares) & " (recommended: "
      & Image (Raid.Layout.Recommended_Spares (Disks)) & ")");

   procedure Check_Spares (Spares, Disks : Natural) is
   begin
      if Spares > 3 then
         raise Refused with "at most 3 spares";
      elsif Spares < Raid.Layout.Recommended_Spares (Disks) then
         Line ("Warning", "fewer spares than the recommended 1 per 12 disks");
      end if;
   end Check_Spares;

   --  Refuse settings that cannot hold one zone.
   procedure Check_Shape (Kind : Raid_Kind; Disks, Spares, Cap : Natural) is
      Least : constant Positive := Raid.Layout.Min_Width (Kind);
   begin
      if Disks > Max_Disks then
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

   procedure Create is
      Disks   : Natural;
      Kind    : Raid_Kind;
      Spares  : Natural;
      Cap     : Natural;
      Piece   : Disk_Offset;
      Largest : Natural := 0;
      Ok      : Boolean := True;
   begin
      Parse (" --type --spares --max-width --slack --piece --yes --sync ");
      if Arguments.Is_Empty then
         raise Usage_Error with "expected an array name and its disks";
      elsif not Has ("--type") then
         raise Usage_Error with "--type is required: mirror, raid5 or raid6";
      end if;
      Kind := Options.Kind ("--type");
      Disks := Natural (Arguments.Length) - 1;
      Spares := Number ("--spares", Raid.Layout.Recommended_Spares (Disks));
      Cap := Number ("--max-width", 12);
      Piece := Size ("--piece", 2 ** 20);
      if Spares > 3 then
         raise Refused with "at most 3 spares";
      elsif Arg (1)'Length not in 1 .. 32 then
         raise Refused with "the array name must have 1 to 32 characters";
      elsif Piece not in Block_Bytes .. 2 ** 30
        or else Piece mod Block_Bytes /= 0
      then
         raise Refused with "--piece must be a multiple of 64K, up to 1G";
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
      S.Slack := Number ("--slack", 2);
      S.Pieces := Natural'Last;
      for D in 0 .. Disks - 1 loop
         Check_Unclaimed (Arg (D + 2));
         declare
            Fit : constant Natural :=
              Pieces_In (Arg (D + 2), S.Piece_Blocks);
         begin
            S.Pieces := Natural'Min (S.Pieces, Fit);
            Largest := Natural'Max (Largest, Fit);
         end;
         S.Disks (D) := (Working, False, New_Uid);
      end loop;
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
      for Id in 0 .. S.Zone_Limit - 1 loop
         Raid.Data.Zero_Zone (S, Id, Ok);
      end loop;
      Raid.Data.Commit (S, Ok);
      Check_IO (Ok);
      Put_Line ("Array " & Arg (1) & " created.");
   end Create;

   procedure Status is
   begin
      Parse ("");
      Expect (1, "an array name");
      Load (Arg (1), Write => False);
      Show.Status (S);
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
      Load (Arg (1), Write => False);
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
         S.Zones (Id).Dirty := True;
      end if;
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
      Parse (" --all --offset --length --sync ");
      Expect (1, "an array name");
      if Has ("--all") = (Has ("--offset") or else Has ("--length")) then
         raise Usage_Error with "use --all, or --offset and --length";
      elsif not Has ("--all") and then not Has ("--length") then
         raise Usage_Error with "--length is required";
      end if;
      Load (Arg (1), Write => True);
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
      Written, Empty, Wrong, Lost : Natural := 0;
      Good, Bad : Natural := 0;
      Ok        : Boolean := True;
      Matches   : Boolean;
   begin
      Parse ("");
      Expect (1, "an array name");
      Load (Arg (1), Write => False);
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use and then Dead (S.Zones (Id)) then
            Lost := Lost + Slice_Total (S.Zones (Id)) * S.Piece_Blocks;
         elsif S.Zones (Id).In_Use then
            for Number in 0 .. S.Piece_Blocks - 1 loop
               Raid.Data.Read_Stripe (S, Id, Number, Buffer, Matches, Ok);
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
                     Slice : constant Any_Slice :=
                       S.Zones (Id).Slices (Block / S.Piece_Blocks);
                     Logical : Disk_Offset;
                  begin
                     --  Ignore space the volume does not use yet.
                     if Slice /= None and then Slice < S.Current.Slices then
                        Logical :=
                          Disk_Offset (Slice) * Disk_Offset (S.Piece_Blocks)
                          + Disk_Offset (Block mod S.Piece_Blocks);
                        case Tags.Classify (Buffer.Data (I), Logical) is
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
      Line ("Blocks", Image (Written) & " written, " & Image (Empty)
            & " empty, " & Image (Wrong) & " wrong, " & Image (Lost)
            & " lost");
      Line ("Parity", Image (Good) & " stripes ok, " & Image (Bad) & " bad");
      if Wrong + Lost + Bad > 0 then
         raise Refused with "the check found errors";
      elsif Written + Empty /= S.Current.Slices * S.Piece_Blocks then
         raise Refused with "part of the volume has no place on the disks";
      end if;
   end Check;

   Work_Options : constant String := " --yes --steps --sync ";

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
      Raid.Data.Commit (S, Ok);
      Check_IO (Ok);
      Erase_Released;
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
         Execute (S, A, Ok);
         Check_IO (Ok);
         if A.Kind = End_Swap then
            Promote (S.Swap_From, S.Swap_To);
         elsif A.Kind = Finish and then S.Reorganizing then
            for D in Slot loop
               if S.Disks (D).Leaving then
                  Release (D);
               end if;
            end loop;
         end if;
         Apply (S, A);
         Raid.Data.Commit (S, Ok);
         Check_IO (Ok);
         Erase_Released;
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
      if Pieces_In (Path, S.Piece_Blocks) < Needed then
         raise Refused with Path & " is too small: it holds "
           & Plural (Pieces_In (Path, S.Piece_Blocks), "piece")
           & " and the array uses " & Image (Needed);
      end if;
   end Check_New_Disk;

   procedure Replace is
      Old    : Slot;
      Broken : Boolean;
      Result : Summary;
   begin
      Parse (Work_Options);
      Expect (3, "an array name, the old disk and the new disk");
      Load (Arg (1), Write => True);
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
         S.Disks (Old) := (Working, False, New_Uid);
         S.Rebalance := True;
      else
         for D in Slot loop
            if S.Disks (D).State = Unused then
               S.Swap_To := D;
            end if;
         end loop;
         S.Swap_From := Old;
         S.Disks (S.Swap_To) := (Working, False, New_Uid);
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
      elsif Name = "wipe" then
         Wipe;
      else
         raise Usage_Error with "unknown command " & Name;
      end if;
   end Run;

end Commands;
