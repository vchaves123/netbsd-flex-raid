--  Tests of the core that need no disks.
with Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Fixtures;    use Fixtures;
with Raid;        use Raid;
with Raid.Layout; use Raid.Layout;
with Raid.Parity;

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

begin
   for Kind in Raid_Kind loop
      for Width in Min_Width (Kind) .. (if Kind = Mirror then 2 else Max_Disks)
      loop
         Test_Layout (Kind, Width);
      end loop;
   end loop;
   for Count in 1 .. 12 loop
      Test_Recovery (Count);
   end loop;
   Test_Recovery (Max_Disks - 2);
   Put_Line ("core:" & Checks'Image & " checks," & Failures'Image
             & " failures");
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Test_Core;
