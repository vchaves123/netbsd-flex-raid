--  Random writes with power losses at any sector, which may take a disk with
--  them, while zones are copied, disks die or are replaced, and blocks become
--  unreadable. Every sector must then hold what was last made safe or something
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
with Raid.Service;
with Raid.Tables;      use Raid.Tables;
with Raid.Volume;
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
   Died, Unreadable, Replaced, Completed : Natural := 0;
   Next_Value : U64 := 0;

   function Volume_Sectors return Natural is
     (Natural (Raid.Volume.Size (S.all) / Sector));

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
         Insert (D);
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
      Raid.Service.Start;
   end Make;

   --  Begin to change the type, the disks, the spares or the largest width,
   --  so that zones of two kinds or widths live together for a while. Fresh:
   --  nothing was written yet, so the volume may become smaller.
   procedure Change (Fresh : Boolean) is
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
         for D in Slot range 0 .. 7 loop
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
            for D in Slot range 0 .. 7 loop
               if S.Disks (D).State = Working and then Where (D) = None then
                  Insert (D);
               end if;
            end loop;
            Raid.Data.Commit (S.all, Ok);
            Raid.Volume.Forget;
            Changes_Made := Changes_Made + 1;
            return;
         end if;
      end loop;
      S.all := Saved.all;
   end Change;

   --  Candidates are disk places, in an order that is not the original.
   Shift : Natural := 0;
   function Place (Item : Candidate) return Ram_Slot is
     ((Item + Shift) mod 10);

   procedure Read_Meta
     (Item : Candidate; Copy : Meta_Copy; Data : out Meta_Buffer;
      Ok   : out Boolean)
   is
      Bytes : Byte_List (0 .. Meta_Bytes - 1)
        with Import, Address => Data'Address;
   begin
      Ok := True;
      Get_Place
        (Place (Item), (if Copy = 0 then 0 else Disk_Bytes - Meta_Bytes),
         Bytes, Ok);
   end Read_Meta;

   procedure Bind (Item : Candidate; Disk : Slot) is
   begin
      Where (Disk) := Place (Item);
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
         Raid.Service.Read (S.all, Disk_Offset (B) * Block_Bytes, Data, Ok);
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
         --  Background work makes stale zones right, and nobody uses the rest
         --  of a new one yet.
         if S.Zones (Id).In_Use and then not S.Zones (Id).Stale then
            for Stripe in 0 .. (if S.Job.Active and then S.Job.Zone = Id
                                  and then S.Job.Kind = Build_Job
                                then S.Job.Saved else S.Piece_Blocks) - 1
            loop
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
        Random (Integer'Min (16, Raid.Volume.Batch_Limit (S.all))) + 1;
      List  : Raid.Volume.Request_List (0 .. Count - 1);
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
                  Raid.Service.Flush (S.all, Ok);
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
         Raid.Service.Write_Batch (S.all, List (0 .. Number - 1), Ok);
         if not Ok then
            Failed ("a write failed");
         end if;
      end if;
   end Write_Some;

   --  Everything written so far is safe.
   procedure Sync is
      Ok : Boolean := True;
   begin
      Raid.Service.Flush (S.all, Ok);
      if not Ok then
         Failed ("a flush failed");
      end if;
      for M of Model (0 .. Volume_Sectors - 1) loop
         M.Value (1) := M.Value (M.Count);
         M.Count := 1;
      end loop;
   end Sync;

   --  Part of the background work, between two writes.
   procedure Step (Left : out Raid.Service.Progress) is
   begin
      Raid.Service.Work (S.all, Random (3) + 1, Left);
      Steps_Done := Steps_Done + 1;
      if Raid.Service.Broken then
         Failed ("a background step failed");
      end if;
   end Step;

   function Is_Mixed return Boolean is
     (for some A of S.Zones => A.In_Use
        and then (for some B of S.Zones => B.In_Use
                    and then (B.Kind /= A.Kind or else B.Width /= A.Width)));

   --  Zones that may still lose a disk, before and after the last operation.
   Survives : Integer := 0;

   --  A disk of the array that is there, when losing it does no harm.
   function Victim return Any_Slot is
      Result : Any_Slot := None;
      Seen   : Natural := 0;
   begin
      if Integer'Min (Survives, Protection (S.all)) < 1
        or else Bad_Place /= None
      then
         return None;
      end if;
      for D in Slot loop
         if Where (D) /= None then
            if not Present (Where (D)) then
               return None;      --  one died, and nobody noticed yet
            end if;
            Seen := Seen + 1;
            if Random (Seen) = 0 then
               Result := D;
            end if;
         end if;
      end loop;
      return Result;
   end Victim;

   --  A new disk takes the place of a dead one or of one that works.
   procedure Replace is
      Old      : constant Slot := Random (8);
      New_Slot : Slot;
      Answer   : Raid.Service.Replace_Answer;
      Ok       : Boolean := True;
      use type Raid.Service.Replace_Answer;
   begin
      if (for some D in Slot =>
            Where (D) /= None and then not Present (Where (D)))
        or else Bad_Place /= None
      then
         return;
      end if;
      Raid.Service.Plan_Replace (S.all, Old, New_Slot, Answer);
      if Answer = Raid.Service.Accepted then
         Insert (New_Slot);
         Raid.Service.Begin_Replace
           (S.all, Old, New_Slot, U64 (Random (2 ** 30)) + 10_000, Ok);
         Replaced := Replaced + 1;
         if not Ok then
            Failed ("cannot replace a disk");
         end if;
      end if;
   end Replace;

   --  With time and disks, all work ends.
   procedure Complete (Name : String) is
      Left : Raid.Service.Progress;
      use type Raid.Service.Progress;
   begin
      for Count in 1 .. 20_000 loop
         Step (Left);
         if Left = Raid.Service.Idle then
            Completed := Completed + 1;
            if S.Job.Active or else S.Reorganizing
              or else S.Swap_From /= None
              or else (for some Z of S.Zones => Z.Stale)
            then
               Failed (Name & ": work left behind");
            end if;
            return;
         elsif Left = Raid.Service.Waiting then
            if Failed_Count (S.all) = 0 then
               Failed (Name & ": the work is stuck");
            end if;
            return;
         end if;
      end loop;
      Failed (Name & ": the work never ends");
   end Complete;

   procedure Restart (Name : String) is
      Missing : Natural;
      Late    : Disk_Flags;
      Result  : Outcome;
      Changed : Boolean;
      Ok      : Boolean := True;
   begin
      Shift := Random (10);
      Where := (others => None);
      Assemble_All (10, S.all, Missing, Late, Result);
      if Result /= Assembled then
         Failed (Name & ": " & Result'Image);
         return;
      end if;
      for D in Slot loop
         if S.Disks (D).State = Working and then Where (D) = None then
            Lose_Disk (S.all, D);
         end if;
      end loop;
      Raid.Service.Start;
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
         Changed := (for some Z of S.Zones => Z.Dirty);
         Raid.Service.Recover (S.all, Late, Ok);
      end if;
      if Changed then
         Replayed := Replayed + 1;
         if Weaken then
            Raid.Data.Commit (S.all, Ok);
         end if;
      end if;
      Countdown := 0;
      if not Ok then
         Failed (Name & ": cannot recover");
      end if;
   end Restart;

   Kind     : Raid_Kind;
   Disks    : Natural;
   Spares   : Natural;
   Changing : Boolean;
   Gone     : Any_Slot;
   Todo     : Action;
   Left     : Raid.Service.Progress;
   Ok       : Boolean;
begin
   Raid.Engine.Save_Every := 2;
   for Number in 0 .. Arrays - 1 loop
      Seed (U64 (First_Seed + Number));
      Kind := Raid_Kind'Val (Integer'Min (2, Random (8) / 2));
      Disks := Min_Width (Kind) + Random (8 - Min_Width (Kind) + 1);
      Spares := (if Disks > Min_Width (Kind) then Random (2) else 0);
      Changing := Number mod 2 = 1;
      Make (Kind, Disks, Spares, Changing);
      for Cycle in 1 .. 12 loop
         declare
            Name : constant String :=
              "seed" & Natural'Image (First_Seed + Number) & " cycle"
              & Cycle'Image & " " & Kind'Image & Disks'Image & " disks";
            Before : constant Natural := Bad;
         begin
            Next (S.all, Todo);
            if Changing and then Todo.Kind = Nothing
              and then Failed_Count (S.all) = 0
            then
               Change (Fresh => Cycle = 1);
            end if;
            Countdown := Random (if Changing then 30_000 else 4000) + 1;
            begin
               loop
                  Survives := Protection (S.all);
                  Write_Some;
                  if Random (3) = 0 then
                     Step (Left);
                  end if;
                  case Random (160) is
                     when 100 =>
                        Gone := Victim;
                        if Gone /= None then
                           Present (Where (Gone)) := False;
                           Died := Died + 1;
                        end if;
                     when 101 .. 106 =>
                        Gone := Victim;
                        if Gone /= None then
                           Bad_Place := Where (Gone);
                           Bad_Block :=
                             Raid.Data.Block_Offset
                               (S.all, (Gone, 0, False, None), 0)
                             + Disk_Offset (Random (S.Pieces * S.Piece_Blocks))
                               * Block_Bytes;
                           Unreadable := Unreadable + 1;
                        end if;
                     when 107 .. 108 => Replace;
                     when 0 .. 12 => Sync;
                     when 13 .. 25 =>
                        Ok := True;
                        Raid.Service.Clean (S.all, Ok);
                        Sync;
                     when others => null;
                  end case;
               end loop;
            exception
               when Power_Loss => Losses := Losses + 1;
            end;
            Lose_Power;
            --  Some disks that died work again after a power loss.
            for D in Ram_Slot loop
               if not Present (D) and then Random (2) = 0 then
                  Present (D) := True;
               end if;
            end loop;
            if Random (4) = 0 then
               Gone := Victim;
               if Gone /= None then
                  Present (Where (Gone)) := False;
                  Lost_Disks := Lost_Disks + 1;
               end if;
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
            if Random (4) = 0 then
               Complete (Name);
               Sync;
               Verify (Name & " complete");
               exit when Bad > Before;
            end if;
         end;
      end loop;
   end loop;
   Put_Line ("journal:" & Losses'Image & " power losses," & Cut_Writes'Image
             & " more while recovering," & Lost_Disks'Image
             & " disks lost," & Changes_Made'Image & " changes,"
             & Steps_Done'Image & " steps," & Mixed'Image
             & " losses with mixed zones," & Died'Image & " disks died,"
             & Unreadable'Image & " unreadable blocks," & Replaced'Image
             & " replaced," & Completed'Image & " times all done," & Replayed'Image & " recoveries,"
             & Bad'Image & " failures");
   if Bad > 0 then
      Set_Exit_Status (Failure);
   end if;
end Test_Journal;
