with Ada.Strings.Fixed; use Ada.Strings.Fixed;
with Ada.Text_IO;       use Ada.Text_IO;
with Interfaces.C;
with Options;           use Options;
with Raid;              use Raid;
with Raid.Data;
with Raid.Layout;
with Raid.Tables;       use Raid.Tables;
with Show;              use Show;
with Store;             use Store;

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

   procedure Run (Name : String) is
   begin
      if Name = "create" then
         Create;
      elsif Name = "status" then
         Status;
      elsif Name = "map" then
         Map;
      elsif Name = "wipe" then
         Wipe;
      else
         raise Usage_Error with "unknown command " & Name;
      end if;
   end Run;

end Commands;
