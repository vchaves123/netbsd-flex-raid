--  Tests of the core that need no disks.
with Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Fixtures;    use Fixtures;
with Raid;        use Raid;
with Raid.Layout; use Raid.Layout;
with Raid.Engine; use Raid.Engine;
with Raid.Parity;
with Raid.Tables; use Raid.Tables;

procedure Test_Core is
   Checks, Failures : Natural := 0;

   procedure Check (Ok : Boolean; Name : String) is
   begin
      Checks := Checks + 1;
      if not Ok then
         Failures := Failures + 1;
         if Failures <= 20 then
            Put_Line ("FAIL: " & Name);
         end if;
      end if;
   end Check;

   --  Every column of every stripe has exactly one role, and each disk gets
   --  the same share of parity.
   procedure Test_Layout (Kind : Raid_Kind; Width : Zone_Width) is
      P_Total, Q_Total : array (Column) of Natural := (others => 0);
   begin
      for Stripe in 0 .. 2 * Width - 1 loop
         declare
            Used : array (Column) of Natural := (others => 0);
            P    : constant Column := P_Column (Kind, Width, Stripe);
         begin
            Used (P) := 1;
            P_Total (P) := P_Total (P) + 1;
            if Kind = Raid6 then
               Used (Q_Column (Width, Stripe)) :=
                 Used (Q_Column (Width, Stripe)) + 1;
               Q_Total (Q_Column (Width, Stripe)) :=
                 Q_Total (Q_Column (Width, Stripe)) + 1;
            end if;
            for I in 0 .. Data_Columns (Kind, Width) - 1 loop
               Used (Data_Column (Kind, Width, Stripe, I)) :=
                 Used (Data_Column (Kind, Width, Stripe, I)) + 1;
            end loop;
            Check ((for all C in 0 .. Width - 1 => Used (C) = 1),
                   "roles " & Kind'Image & Width'Image & Stripe'Image);
         end;
      end loop;
      if Kind /= Mirror then
         Check ((for all C in 0 .. Width - 1 => P_Total (C) = 2),
                "even P " & Kind'Image & Width'Image);
      end if;
      if Kind = Raid6 then
         Check ((for all C in 0 .. Width - 1 => Q_Total (C) = 2),
                "even Q" & Width'Image);
      end if;
   end Test_Layout;

   P, Q       : Block;
   Seed       : U64 := 1;

   procedure Test_Recovery (Count : Positive) is
   begin
      for I in 0 .. Count - 1 loop
         for W in Block'Range loop
            Seed := Seed * 6_364_136_223_846_793_005 + 1;
            Data (I) (W) := Seed xor (Seed / 2 ** 31);
         end loop;
      end loop;
      Raid.Parity.Compute (Data, Count, P, Q);
      for A in 0 .. Count - 1 loop
         Copy := Data;
         Copy (A) := (others => 16#BAD#);
         Raid.Parity.Recover_With_P (Copy, Count, A, P);
         Check (Copy (A) = Data (A), "P recovery" & Count'Image & A'Image);
         Copy (A) := (others => 16#BAD#);
         Raid.Parity.Recover_With_Q (Copy, Count, A, Q);
         Check (Copy (A) = Data (A), "Q recovery" & Count'Image & A'Image);
         for B in A + 1 .. Count - 1 loop
            Copy (A) := (others => 16#BAD#);
            Copy (B) := (others => 16#BAD#);
            Raid.Parity.Recover_Two (Copy, Count, A, B, P, Q);
            Check (Copy (A) = Data (A) and then Copy (B) = Data (B),
                   "double recovery" & Count'Image & A'Image & B'Image);
         end loop;
      end loop;
   end Test_Recovery;

   --  Changing one block in P and Q gives the same as computing them again.
   procedure Test_Update (Count : Positive) is
      New_P, New_Q : Block;
      Difference   : Block;
   begin
      for I in 0 .. Count - 1 loop
         for W in Block'Range loop
            Seed := Seed * 6_364_136_223_846_793_005 + 1;
            Difference (W) := Seed xor (Seed / 2 ** 31);
            Data (I) (W) := Data (I) (W) xor Difference (W);
         end loop;
         Raid.Parity.Update (Difference, I, P, Q);
         Raid.Parity.Compute (Data, Count, New_P, New_Q);
         Check (P = New_P and then Q = New_Q,
                "parity update" & Count'Image & I'Image);
      end loop;
   end Test_Update;

   --  A full new array.
   procedure Setup
     (Kind : Raid_Kind; Disks, Spares, Per_Disk, Slack : Natural)
   is
      Ok : Boolean;
   begin
      Clear (S);
      S.Pieces := Per_Disk;
      S.Slack := Slack;
      for D in 0 .. Disks - 1 loop
         S.Disks (D) := (Working, False, U64 (D) + 1);
      end loop;
      S.Current.Kind := Kind;
      S.Current.Spares := Spares;
      S.Current.Cap := 12;
      S.Current.Width := Array_Width (Kind, Disks, Spares, 12);
      S.Current.Slices := Capacity
        (Kind, Disks, Spares, Per_Disk - Slack, S.Current.Width);
      Allocate_All (S, Ok);
      Check (Ok, "allocate " & Kind'Image & Disks'Image & Spares'Image);
   end Setup;

   --  Do all the work on the tables. Every step must use free space and keep
   --  the pieces of a zone on different disks. Done is False when blocked.
   procedure Run (Name : String; Done : out Boolean) is
      A     : Action;
      Valid : Boolean;
      Count : Natural := 0;
   begin
      loop
         Next (S, A);
         exit when A.Kind in Nothing | Blocked;
         Count := Count + 1;
         if Count > 20_000 then
            Check (False, "endless work: " & Name);
            exit;
         end if;
         if A.Kind in Rebuild | Move then
            Valid := S.Owner (A.To, A.Piece) = None
              and then not Holds (S.Zones (A.Zone), A.To);
         elsif A.Kind = Build then
            Valid := (for all C in 0 .. S.Target.Width - 1 =>
                        S.Owner (A.Members (C).Disk, A.Members (C).Piece)
                          = None
                        and then (for all E in 0 .. C - 1 =>
                                    A.Members (E).Disk /= A.Members (C).Disk));
         else
            Valid := True;
         end if;
         if not Valid then
            Check (False, "unsafe step: " & Name);
            exit;
         end if;
         Apply (S, A);
      end loop;
      Done := A.Kind = Nothing;
      Derive (S, Valid);
      Check (Valid, "consistent tables: " & Name);
   end Run;

   procedure Check_Result (Name : String) is
      Low  : Natural := Natural'Last;
      High : Natural := 0;
   begin
      Check (Protection (S) = Parities (S.Current.Kind),
             "full protection: " & Name);
      Check ((for all I in 0 .. S.Current.Slices - 1 =>
                S.Slice_Zone (I) /= None), "all slices placed: " & Name);
      for D in Slot loop
         if Usable (S, D) then
            Low := Natural'Min (Low, S.Load (D));
            High := Natural'Max (High, S.Load (D));
         end if;
      end loop;
      Check (High - Low <= 1, "balanced: " & Name);
   end Check_Result;

   --  Every change of a full array, with several amounts of slack. Count the
   --  ones that run out of room.
   procedure Test_Slack (Slack : Natural) is
      Total, Stuck : Natural := 0;
      Room         : constant := 9;

      procedure Try
        (From, To : Raid_Kind;
         Disks, Spares, New_Disks, New_Spares : Natural)
      is
         Name  : constant String :=
           From'Image & Disks'Image & "+" & Spares'Image & " to " & To'Image
           & New_Disks'Image & "+" & New_Spares'Image & " slack" & Slack'Image;
         Width : Zone_Width;
         Space : Natural;
         Done  : Boolean;
      begin
         if Disks - Spares < Min_Width (From)
           or else New_Disks - New_Spares < Min_Width (To)
         then
            return;
         end if;
         Setup (From, Disks, Spares, Room + Slack, Slack);
         Width := Array_Width (To, New_Disks, New_Spares, 12);
         Space := Capacity (To, New_Disks, New_Spares, Room, Width);
         --  When the result is smaller, the user shrank the volume to fit.
         for I in Space .. S.Current.Slices - 1 loop
            Drop_Slice (S, I);
         end loop;
         for D in Disks .. New_Disks - 1 loop
            S.Disks (D) := (Working, False, U64 (D) + 1);
         end loop;
         --  Leaving disks are spread, not just the last ones.
         for I in 1 .. Disks - New_Disks loop
            S.Disks ((I * 3) mod Disks).Leaving := True;
         end loop;
         S.Target := (To, Width, New_Spares, 12, Space);
         S.Reorganizing := True;
         if Disk_Count (S) /= New_Disks then
            return;
         end if;
         Total := Total + 1;
         Run (Name, Done);
         if Done then
            Check_Result (Name);
         else
            Stuck := Stuck + 1;
            if Slack >= 2 and then Stuck <= 10 then
               Put_Line ("no room: " & Name);
            end if;
         end if;
      end Try;
   begin
      for From in Raid_Kind loop
         for Disks in 2 .. 20 loop
            for Spares in 0 .. 3 loop
               if Disks - Spares >= 2 then
                  for To in Raid_Kind loop
                     for New_Disks in Integer'Max (2, Disks - 3) .. Disks + 4
                     loop
                        for New_Spares in 0 .. Integer'Min (3, New_Disks - 2)
                        loop
                           Try (From, To, Disks, Spares, New_Disks,
                                New_Spares);
                        end loop;
                     end loop;
                  end loop;
               end if;
            end loop;
         end loop;
      end loop;
      for Disks in 33 .. 36 loop
         Try (Raid6, Raid6, Disks, 2, 36, 3);
         Try (Raid6, Raid5, 36, 3, Disks, 3);
      end loop;
      Put_Line ("slack" & Slack'Image & ":" & Total'Image & " changes,"
                & Stuck'Image & " without enough room");
   end Test_Slack;

   --  Fail as many disks as there are spares, one after the other. A full
   --  array must recover all its protection each time.
   procedure Test_Failures (Kind : Raid_Kind; Disks, Spares : Natural) is
      Name : constant String :=
        "failures " & Kind'Image & Disks'Image & Spares'Image;
      Done : Boolean;
      D    : Slot;
   begin
      if Disks - Spares < Min_Width (Kind) then
         return;
      end if;
      Setup (Kind, Disks, Spares, 13, 2);
      for I in 1 .. Spares loop
         D := (I * 5) mod Disks;
         while S.Disks (D).State /= Working loop
            D := (D + 1) mod Disks;
         end loop;
         Lose_Disk (S, D);
         Run (Name, Done);
         Check (Done and then Protection (S) = Parities (Kind),
                "recovered " & Name & I'Image);
      end loop;
      for E in 0 .. Disks - 1 loop
         if S.Disks (E).State = Failed then
            S.Disks (E).State := Working;
            S.Rebalance := True;
            Run (Name, Done);
         end if;
      end loop;
      Check (Done, "replaced " & Name);
      Check_Result (Name);
   end Test_Failures;

begin
   for Kind in Raid_Kind loop
      for Width in Min_Width (Kind) .. (if Kind = Mirror then 2 else Max_Disks)
      loop
         Test_Layout (Kind, Width);
      end loop;
   end loop;
   for Count in 1 .. 12 loop
      Test_Recovery (Count);
      Test_Update (Count);
   end loop;
   Test_Recovery (Max_Disks - 2);
   for Kind in Raid_Kind loop
      for Disks in 3 .. Max_Disks loop
         for Spares in 1 .. Integer'Min (3, Disks - 2) loop
            Test_Failures (Kind, Disks, Spares);
         end loop;
      end loop;
   end loop;
   for Slack in 1 .. 4 loop
      Test_Slack (Slack);
   end loop;
   Put_Line ("core:" & Checks'Image & " checks," & Failures'Image
             & " failures");
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Test_Core;
