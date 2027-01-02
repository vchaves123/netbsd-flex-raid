--  Random writes with power losses at any sector, which may take a disk with
--  them. Every sector must then hold what was last made safe or something
--  written after it, and never anything else.
--     test_journal [ARRAYS [SEED [weaken]]]
--  weaken: do not use the journal after a power loss, to see the test fail.
with Ada.Command_Line; use Ada.Command_Line;
with Ada.Text_IO;      use Ada.Text_IO;
with Raid;             use Raid;
with Raid.Assembly;    use Raid.Assembly;
with Raid.Data;
with Raid.Engine;     use Raid.Engine;
with Raid.Layout;      use Raid.Layout;
with Raid.Memory;
with Raid.Tables;      use Raid.Tables;
with Raid.Volume;      use Raid.Volume;
with Ram_Disks;        use Ram_Disks;

procedure Test_Journal is

   type State_Access is access State;
   S     : constant State_Access := new State;
   Saved : constant State_Access := new State;

   Arrays : constant Natural :=
     (if Argument_Count > 0 then Natural'Value (Argument (1)) else 200);
   First_Seed : constant Natural :=
     (if Argument_Count > 1 then Natural'Value (Argument (2)) else 1);
   Weaken : constant Boolean := Argument_Count > 2;

   Sector      : constant := 512;
   Most        : constant := 128 * 128;    --  sectors in the largest volume
   Most_Values : constant := 10;

   --  Contents that each sector may have, as the number in all its words.
   --  The first one is safe. The others were written after it.
   type Value_List is array (1 .. Most_Values) of U64;
   type Allowed is record
      Count : Positive;
      Value : Value_List;
   end record;
   type Model_List is array (0 .. Most - 1) of Allowed;
   type Model_Access is access Model_List;
   Model : constant Model_Access := new Model_List;

   type Buffer_List is array (0 .. 15) of Block_As_Bytes;
   type Buffer_Access is access Buffer_List;
   Buffers : constant Buffer_Access := new Buffer_List;

   Losses, Cut_Writes, Lost_Disks, Bad, Replayed : Natural := 0;
   Changes_Made, Steps_Done, Mixed : Natural := 0;
   Next_Value : U64 := 0;

   function Volume_Sectors return Natural is
     (Natural (Size (S.all) / Sector));

   procedure Failed (What : String) is
   begin
      Bad := Bad + 1;
      if Bad <= 10 then
         Put_Line ("FAIL: " & What);
      end if;
   end Failed;

   procedure Make
     (Kind : Raid_Kind; Disks, Spares : Natural; Changing : Boolean) is
      Ok : Boolean;
   begin
      Erase;
      Clear (S.all);
      S.Array_Id := U64 (Random (2 ** 30)) + 1;
      S.Name_Last := 1;
      S.Piece_Blocks := 4;
      S.Journal_Blocks := (if Random (2) = 0 then 16 else 64);
      S.Pieces := (if Changing then 6 else 4);
      S.Slack := (if Changing then 2 else 1);
      for D in 0 .. Disks - 1 loop
         S.Disks (D) := (Working, False, U64 (D) * 1000 + 7);
         Present (D) := True;
      end loop;
      S.Current.Kind := Kind;
      S.Current.Spares := Spares;
      S.Current.Cap := 12;
      S.Current.Width := Array_Width (Kind, Disks, Spares, 12);
      S.Current.Slices := Capacity
        (Kind, Disks, Spares, S.Pieces - S.Slack, S.Current.Width);
      S.Target := S.Current;
      Allocate_All (S.all, Ok);
      --  Zeros everywhere, with P and Q that match.
      Raid.Data.Commit (S.all, Ok);
      if not Ok then
         raise Program_Error;
      end if;
      Model.all := (others => (1, (others => 0)));
      Start;
   end Make;

   --  Begin to change the type, the disks, the spares or the largest width,
   --  so that zones of two kinds or widths live together for a while. Fresh:
   --  nothing was written yet, so the volume may become smaller.
   procedure Change (Fresh : Boolean; Can_Lose : in out Natural) is
      To       : Raid_Kind;
      Disks    : Natural;
      Spares   : Natural;
      Cap      : Zone_Width;
      Width    : Zone_Width;
      Space    : Natural;
      Todo     : Summary;
      Ok       : Boolean := True;
   begin
      Saved.all := S.all;
      for Attempt in 1 .. 20 loop
         S.all := Saved.all;
         To := Raid_Kind'Val (Integer'Min (2, Random (8) / 2));
         Disks := Min_Width (To) + Random (8 - Min_Width (To) + 1);
         Spares := (if Disks > Min_Width (To) then Random (2) else 0);
         Cap := Min_Width (To) + Random (9 - Min_Width (To));
         Width := Array_Width (To, Disks, Spares, Cap);
         Space := Capacity
           (To, Disks, Spares, S.Pieces - S.Slack, Width);
         if Space < S.Current.Slices and then Fresh then
            for I in Space .. S.Current.Slices - 1 loop
               Drop_Slice (S.all, I);
            end loop;
            S.Current.Slices := Space;
         end if;
         for D in Ram_Slot loop
            if Disk_Count (S.all) < Disks and then S.Disks (D).State = Unused
            then
               S.Disks (D) := (Working, False, U64 (Random (2 ** 30)) + 10_000);
            end if;
         end loop;
         for Number in 1 .. Disk_Count (S.all) - Disks loop
            declare
               D : Slot := Random (8);
            begin
               while S.Disks (D).State /= Working or else S.Disks (D).Leaving
               loop
                  D := (D + 1) mod 8;
               end loop;
               S.Disks (D).Leaving := True;
            end;
         end loop;
         S.Target := (To, Width, Spares, Cap, Space);
         S.Reorganizing := True;
         Plan (S.all, Todo);
         if Space >= S.Current.Slices and then Todo.Feasible
           and then Steps (Todo) > 0
         then
            for D in Ram_Slot loop
               Present (D) := S.Disks (D).State = Working;
            end loop;
            Raid.Data.Commit (S.all, Ok);
            Forget;
            Can_Lose := Natural'Min (Can_Lose, Parities (To));
            Changes_Made := Changes_Made + 1;
            return;
         end if;
      end loop;
      S.all := Saved.all;
   end Change;

   --  Candidates are disk places, in an order that is not the original.
   Shift : Natural := 0;
   function Place (Item : Candidate) return Slot is
     ((Item + Shift) mod 8);

   procedure Read_Meta
     (Item : Candidate; Copy : Meta_Copy; Data : out Meta_Buffer;
      Ok   : out Boolean)
   is
      Bytes : Byte_List (0 .. Meta_Bytes - 1)
        with Import, Address => Data'Address;
   begin
      Ok := True;
      Get (Place (Item), (if Copy = 0 then 0 else Disk_Bytes - Meta_Bytes),
           Bytes, Ok);
   end Read_Meta;

   Right_Places : Boolean;
   procedure Bind (Item : Candidate; Disk : Slot) is
   begin
      if Place (Item) /= Disk then
         Right_Places := False;
      end if;
   end Bind;

   procedure Assemble_All is new Assemble (Read_Meta, Bind);

   --  What may be on the disks is now what is there.
   procedure Verify (Name : String) is
      Ok      : Boolean := True;
      Data    : Block_As_Bytes;
      Words   : Block with Import, Address => Data'Address;
      Matches : Boolean;
      Found   : Boolean;
   begin
      for B in 0 .. Volume_Sectors / 128 - 1 loop
         Read (S.all, Disk_Offset (B) * Block_Bytes, Data, Ok);
         if not Ok then
            Failed (Name & ": cannot read block" & B'Image);
            return;
         end if;
         for N in 0 .. 127 loop
            Found := False;
            for V in 1 .. Model (B * 128 + N).Count loop
               if (for all W in N * 64 .. N * 64 + 63 =>
                     Words (W) = Model (B * 128 + N).Value (V))
               then
                  Found := True;
               end if;
            end loop;
            if not Found then
               Failed (Name & ": block" & B'Image & " sector" & N'Image);
               return;
            end if;
            Model (B * 128 + N) := (1, (others => Words (N * 64)));
         end loop;
      end loop;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use then
            for Stripe in 0 .. S.Piece_Blocks - 1 loop
               Raid.Data.Read_Stripe
                 (S.all, Id, Stripe, Raid.Memory.Area.Source, Matches, Ok);
               if not Matches or else not Ok then
                  Failed (Name & ": parity of zone" & Id'Image
                          & " stripe" & Stripe'Image);
                  return;
               end if;
            end loop;
         end if;
      end loop;
   end Verify;

   procedure Write_Some is
      Count : constant Positive :=
        Random (Integer'Min (16, Batch_Limit (S.all))) + 1;
      List  : Request_List (0 .. Count - 1);
      First, Length : Natural;
      Where : Natural := Random (Volume_Sectors);
      Ok    : Boolean := True;
      Used  : array (0 .. Volume_Sectors - 1) of Boolean :=
        (others => False);
      Number : Natural := 0;
   begin
      for R in List'Range loop
         Length := (case Random (4) is
                       when 0      => 128,
                       when 1      => Random (128) + 1,
                       when others => Random (16) + 1);
         if Random (3) = 0 then
            Where := Random (Volume_Sectors);
         end if;
         if Length = 128 and then Random (2) = 0 then
            Where := Where / 128 * 128;
         end if;
         First := Integer'Min (Where, Volume_Sectors - Length);
         Where := (First + Length) mod Volume_Sectors;
         --  The system never has two writes to one place at a time.
         exit when (for some I in First .. First + Length - 1 => Used (I));
         for I in First .. First + Length - 1 loop
            Used (I) := True;
            Next_Value := Next_Value + 1;
            declare
               Words : Block with Import, Address => Buffers (R)'Address;
            begin
               for W in (I - First) * 64 .. (I - First) * 64 + 63 loop
                  Words (W) := Next_Value * 16#1_0000_0001#;
               end loop;
               if Model (I).Count = Most_Values then
                  --  Too many to remember: make the last one safe.
                  Raid.Data.Flush (S.all, Ok);
                  for M of Model (0 .. Volume_Sectors - 1) loop
                     M.Value (1) := M.Value (M.Count);
                     M.Count := 1;
                  end loop;
               end if;
               Model (I).Count := Model (I).Count + 1;
               Model (I).Value (Model (I).Count) := Words ((I - First) * 64);
            end;
         end loop;
         List (R) := (Disk_Offset (First) * Sector, Length * Sector,
                      Buffers (R)'Address);
         Number := Number + 1;
      end loop;
      if Number > 0 then
         Write_Batch (S.all, List (0 .. Number - 1), Ok);
         if not Ok then
            Failed ("a write failed");
         end if;
      end if;
   end Write_Some;

   --  Everything written so far is safe.
   procedure Sync is
      Ok : Boolean := True;
   begin
      Raid.Data.Flush (S.all, Ok);
      for M of Model (0 .. Volume_Sectors - 1) loop
         M.Value (1) := M.Value (M.Count);
         M.Count := 1;
      end loop;
   end Sync;

   --  One step of background work between two writes, as the server does.
   procedure Step is
      A       : Action;
      Changed : Boolean;
      Ok      : Boolean := True;
   begin
      Clear_Marks (S.all, Changed);
      Next (S.all, A);
      if A.Kind in Nothing | Blocked then
         if Changed then
            Raid.Data.Commit (S.all, Ok);
         end if;
      else
         Forget;
         Execute (S.all, A, Ok);
         Apply (S.all, A);
         Raid.Data.Commit (S.all, Ok);
         for D in Ram_Slot loop
            if S.Disks (D).State /= Working then
               Present (D) := False;
            end if;
         end loop;
         Steps_Done := Steps_Done + 1;
      end if;
      if not Ok then
         Failed ("a background step failed");
      end if;
      Sync;
   end Step;

   function Is_Mixed return Boolean is
     (for some A of S.Zones => A.In_Use
        and then (for some B of S.Zones => B.In_Use
                    and then (B.Kind /= A.Kind or else B.Width /= A.Width)));

   procedure Lose_Disk_Now is
      D : Slot;
   begin
      loop
         D := Random (8);
         exit when Present (D);
      end loop;
      Present (D) := False;
      Lost_Disks := Lost_Disks + 1;
   end Lose_Disk_Now;

   procedure Restart (Name : String) is
      Missing : Natural;
      Late    : Disk_Flags;
      Result  : Outcome;
      Changed : Boolean;
      Ok      : Boolean := True;
   begin
      Shift := Random (8);
      Right_Places := True;
      Assemble_All (8, S.all, Missing, Late, Result);
      if Result /= Assembled or else not Right_Places then
         Failed (Name & ": " & Result'Image);
         return;
      end if;
      Start;
      if Weaken then
         Changed := True;
         for Z of S.Zones loop
            Z.Dirty := False;
         end loop;
      else
         --  A power loss while recovering does no harm.
         if Random (4) = 0 then
            Countdown := Random (600) + 1;
         end if;
         for D in Slot loop
            if Late (D) then
               Raid.Data.Refresh (S.all, D, Ok);
            end if;
         end loop;
         Recover (S.all, Changed, Ok);
      end if;
      if Changed then
         Replayed := Replayed + 1;
         --  Mirrors have no journal.
         for Id in 0 .. S.Zone_Limit - 1 loop
            if S.Zones (Id).In_Use and then S.Zones (Id).Dirty then
               Raid.Data.Resync_Zone (S.all, Id, Ok);
               S.Zones (Id).Dirty := False;
            end if;
         end loop;
         Raid.Data.Commit (S.all, Ok);
      end if;
      Countdown := 0;
      if not Ok then
         Failed (Name & ": cannot recover");
      end if;
   end Restart;

   Kind     : Raid_Kind;
   Disks    : Natural;
   Spares   : Natural;
   Can_Lose : Natural;
   Changing : Boolean;
   Healthy  : Boolean;
   Ok       : Boolean;
begin
   for Number in 0 .. Arrays - 1 loop
      Seed (U64 (First_Seed + Number));
      Kind := Raid_Kind'Val (Integer'Min (2, Random (8) / 2));
      Disks := Min_Width (Kind) + Random (8 - Min_Width (Kind) + 1);
      Spares := (if Disks > Min_Width (Kind) then Random (2) else 0);
      Changing := Number mod 2 = 1;
      Make (Kind, Disks, Spares, Changing);
      Can_Lose := Parities (Kind);
      Healthy := True;
      for Cycle in 1 .. 12 loop
         declare
            Name : constant String :=
              "seed" & Natural'Image (First_Seed + Number) & " cycle"
              & Cycle'Image & " " & Kind'Image & Disks'Image & " disks";
            Before : constant Natural := Bad;
         begin
            if Changing and then Healthy and then not S.Reorganizing then
               Change (Fresh => Cycle = 1, Can_Lose => Can_Lose);
            end if;
            Countdown := Random (if Changing then 30_000 else 4000) + 1;
            begin
               loop
                  Write_Some;
                  if Changing and then Random (5) = 0 then
                     Step;
                  end if;
                  case Random (12) is
                     when 0 => Sync;
                     when 1 =>
                        Ok := True;
                        Clean (S.all, Ok);
                        Sync;
                     when others => null;
                  end case;
               end loop;
            exception
               when Power_Loss => Losses := Losses + 1;
            end;
            Lose_Power;
            if Can_Lose > 0 and then Random (3) = 0 then
               Lose_Disk_Now;
               Can_Lose := Can_Lose - 1;
               Healthy := False;
            end if;
            loop
               begin
                  Restart (Name);
                  exit;
               exception
                  when Power_Loss =>
                     Cut_Writes := Cut_Writes + 1;
                     Lose_Power;
               end;
            end loop;
            exit when Bad > Before;
            if Is_Mixed then
               Mixed := Mixed + 1;
            end if;
            Verify (Name);
            exit when Bad > Before;
         end;
      end loop;
   end loop;
   Put_Line ("journal:" & Losses'Image & " power losses," & Cut_Writes'Image
             & " more while recovering," & Lost_Disks'Image
             & " disks lost," & Changes_Made'Image & " changes,"
             & Steps_Done'Image & " steps," & Mixed'Image
             & " losses with mixed zones," & Replayed'Image & " recoveries,"
             & Bad'Image & " failures");
   if Bad > 0 then
      Set_Exit_Status (Failure);
   end if;
end Test_Journal;
