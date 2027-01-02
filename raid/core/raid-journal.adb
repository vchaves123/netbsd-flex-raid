with Raid.Data;   use Raid.Data;
with Raid.IO;
with Raid.Layout;
with Raid.Map;
with Raid.Memory; use Raid.Memory;

package body Raid.Journal is
   use Raid.Tables;

   type Word_List is array (Natural range <>) of U64;
   subtype Log_Words is Word_List (0 .. Log_Blocks * Block_Words - 1);

   Magic : constant U64 := 16#31_4C_4E_52_4A_58_4C_46#;

   --  A record is what one disk holds of a batch: a header, its entries, and
   --  then the blocks of each entry in order.
   Magic_At    : constant := 0;
   Sum_At      : constant := 1;
   Array_At    : constant := 2;
   Generation_At : constant := 3;
   Batch_At    : constant := 4;
   Length_At   : constant := 5;      --  in words
   Disks_At    : constant := 6;      --  how many disks hold this batch
   Entries_At  : constant := 7;
   Uids_At     : constant := 8;
   First_Entry : constant := Uids_At + Max_Slots;
   Entry_Words : constant := 4;      --  place, blocks, range, flags
   Header_Words : constant := 256;
   pragma Compile_Time_Error
     (First_Entry + Max_Changes * Entry_Words > Header_Words,
      "the header is too small");

   Sector_Words : constant := 64;

   Batch : U64 := 0;

   type Entry_Info is record
      Zone     : Zone_Id;
      Stripe   : Natural;
      Touched  : Parity.Flag_List;
      --  Words of each block.
      From, To : Natural;
      --  P or Q is there. Otherwise all data is, which gives it.
      Has_Parity : Boolean;
   end record;

   procedure Start is
   begin
      Batch := 0;
   end Start;

   --  Blocks the record of one disk may need, besides the header: two for
   --  each block of the batch.
   function Batch_Blocks (S : State) return Natural is
     (if S.Journal_Blocks < 8 then 0
      else Integer'Min
             (Max_Changes, (S.Journal_Blocks / 2 - 1) / 2));

   function Record_Offset (S : State; Half : U64) return Disk_Offset is
     (Journal_Offset (S)
      + Disk_Offset (Half) * Disk_Offset (S.Journal_Blocks / 2)
        * Block_Bytes);

   --  Of Length words from First on, without the sum itself.
   function Checksum (Log : Word_List; First, Length : Natural) return U64 is
      Sum : U64 := 16#CBF2_9CE4_8422_2325#;
   begin
      for I in First .. First + Length - 1 loop
         if I /= First + Sum_At then
            Sum := (Sum xor Log (I)) * 16#9E37_79B9_7F4A_7C15#;
            Sum := Sum xor Sum / 2 ** 29;
         end if;
      end loop;
      return Sum;
   end Checksum;

   function P_Member (S : State; Id : Zone_Id; Stripe : Natural) return Member
   is
     (Member_At
        (S, Id, Layout.P_Column (S.Zones (Id).Kind, S.Zones (Id).Width, Stripe),
         Stripe));

   function Q_Member (S : State; Id : Zone_Id; Stripe : Natural) return Member
   is
     (Member_At (S, Id, Layout.Q_Column (S.Zones (Id).Width, Stripe), Stripe));

   function On (M : Member; D : Slot) return Boolean is
     (not M.Lost and then M.Disk = D);

   function On_P
     (S : State; Id : Zone_Id; Stripe : Natural; D : Slot) return Boolean is
     (S.Zones (Id).Kind /= Mirror and then On (P_Member (S, Id, Stripe), D));

   function On_Q
     (S : State; Id : Zone_Id; Stripe : Natural; D : Slot) return Boolean is
     (S.Zones (Id).Kind = Raid6 and then On (Q_Member (S, Id, Stripe), D));

   function Data_Member
     (S : State; Id : Zone_Id; Stripe : Natural; I : Column) return Member is
     (Member_At
        (S, Id,
         Layout.Data_Column
           (S.Zones (Id).Kind, S.Zones (Id).Width, Stripe, I), Stripe));

   procedure Describe (Z : Zone; C : Change; Info : out Entry_Info) is
   begin
      Info :=
        (Zone       => C.Zone,
         Stripe     => C.Stripe,
         Touched    => C.Touched,
         From       => C.From / 512 * Sector_Words,
         To         => (C.To + 511) / 512 * Sector_Words,
         Has_Parity =>
           (for some I in 0 .. Layout.Data_Columns (Z.Kind, Z.Width) - 1 =>
              not C.Touched (I)));
   end Describe;

   procedure Write
     (S : State; Changes : Change_List; Count : Natural;
      Ok : in out Boolean)
   is
      Log    : Log_Words with Import, Address => Area.Log'Address;
      Holds  : array (Slot) of Boolean := (others => False);
      Disks  : Natural := 0;
      Cursor : Natural := 0;       --  next free word
      Start  : Natural;
      Number : Natural;
      At_Word : Natural;
      Mask   : U64;
      Info   : Entry_Info;

      procedure Append (Item : Block) is
      begin
         for W in Info.From .. Info.To - 1 loop
            Log (Cursor) := Item (W);
            Cursor := Cursor + 1;
         end loop;
      end Append;
   begin
      for N in 0 .. Count - 1 loop
         for D in Slot loop
            if not Holds (D)
              and then
                (On_P (S, Changes (N).Zone, Changes (N).Stripe, D)
                 or else
                 On_Q (S, Changes (N).Zone, Changes (N).Stripe, D))
            then
               Holds (D) := True;
               Disks := Disks + 1;
            end if;
         end loop;
      end loop;
      if Disks = 0 then
         return;
      end if;
      Batch := Batch + 1;

      for D in Slot loop
         if Holds (D) then
            Start := Cursor;
            Cursor := Start + Header_Words;
            for W in Start .. Cursor - 1 loop
               Log (W) := 0;
            end loop;
            Number := 0;
            for E in Slot loop
               if Holds (E) then
                  Log (Start + Uids_At + Number) := S.Disks (E).Uid;
                  Number := Number + 1;
               end if;
            end loop;

            Number := 0;
            for N in 0 .. Count - 1 loop
               declare
                  C : Change renames Changes (N);
                  Z : Zone renames S.Zones (C.Zone);
                  Is_P : constant Boolean := On_P (S, C.Zone, C.Stripe, D);
               begin
                  if Is_P or else On_Q (S, C.Zone, C.Stripe, D) then
                     Describe (Z, C, Info);
                     Mask := 0;
                     for I in Column loop
                        if C.Touched (I) then
                           Mask := Mask or 2 ** I;
                        end if;
                     end loop;
                     At_Word := Start + First_Entry + Number * Entry_Words;
                     Log (At_Word) :=
                       U64 (C.Zone) * 2 ** 32 + U64 (C.Stripe);
                     Log (At_Word + 1) := Mask;
                     Log (At_Word + 2) :=
                       U64 (Info.From) * 2 ** 32 + U64 (Info.To);
                     Log (At_Word + 3) :=
                       (if Info.Has_Parity then 1 else 0);
                     Number := Number + 1;
                     if Info.Has_Parity then
                        Append (Area.Pool (if Is_P then C.P else C.Q));
                     end if;
                     for I in Column loop
                        if C.Touched (I) then
                           Append (Area.Pool (C.Data (I)));
                        end if;
                     end loop;
                  end if;
               end;
            end loop;

            Log (Start + Magic_At) := Magic;
            Log (Start + Array_At) := S.Array_Id;
            Log (Start + Generation_At) := S.Generation;
            Log (Start + Batch_At) := Batch;
            Log (Start + Length_At) := U64 (Cursor - Start);
            Log (Start + Disks_At) := U64 (Disks);
            Log (Start + Entries_At) := U64 (Number);
            Log (Start + Sum_At) := Checksum (Log, Start, Cursor - Start);
            declare
               Bytes : Byte_List (0 .. (Cursor - Start) * 8 - 1)
                 with Import, Address => Log (Start)'Address;
            begin
               IO.Start_Write
                 (D, Record_Offset (S, Batch mod 2), Bytes, Ok);
            end;
         end if;
      end loop;
      IO.Wait (Ok);
      if Ok then
         IO.Flush (Ok);
      end if;
   end Write;

   --  Read the record of a disk into Area.Log. Good is False when it is not
   --  a whole record of this generation.
   procedure Get_Record
     (S : State; D : Slot; Half : U64; Good : out Boolean)
   is
      Log    : Log_Words with Import, Address => Area.Log'Address;
      Ok     : Boolean := True;
      Blocks : Natural;
   begin
      IO.Read_Block (D, Record_Offset (S, Half), Area.Log (0), Ok);
      Good := Ok
        and then Log (Magic_At) = Magic
        and then Log (Array_At) = S.Array_Id
        and then Log (Generation_At) = S.Generation
        and then Log (Length_At) >= Header_Words
        and then Log (Length_At) <= Log'Length
        and then Log (Length_At)
                 <= U64 (S.Journal_Blocks / 2) * Block_Words
        and then Log (Disks_At) in 1 .. Max_Slots
        and then Log (Entries_At) <= Max_Changes;
      if not Good then
         return;
      end if;
      Blocks := (Natural (Log (Length_At)) + Block_Words - 1) / Block_Words;
      for B in 1 .. Blocks - 1 loop
         IO.Read_Block
           (D, Record_Offset (S, Half) + Disk_Offset (B) * Block_Bytes,
            Area.Log (B), Ok);
      end loop;
      Good := Ok
        and then Log (Sum_At)
                 = Checksum (Log, 0, Natural (Log (Length_At)));
   end Get_Record;

   --  Replace some words of a block on a disk.
   procedure Patch
     (S : State; M : Member; Stripe : Natural; From, To : Natural;
      Item : Block; Ok : in out Boolean) is
   begin
      IO.Read_Block (M.Disk, Block_Offset (S, M, Stripe), Area.Transfer, Ok);
      if Ok then
         Area.Transfer (From .. To - 1) := Item (From .. To - 1);
         IO.Write_Block
           (M.Disk, Block_Offset (S, M, Stripe), Area.Transfer, Ok);
      end if;
   end Patch;

   --  Carry out the entries of the record in Area.Log, which came from D.
   procedure Replay (S : State; D : Slot; Ok : in out Boolean) is
      Log    : Log_Words with Import, Address => Area.Log'Address;
      Cursor : Natural := Header_Words;
      Info   : Entry_Info;
      At_Word : Natural;
      Written : Boolean;

      --  The next words of the record, in a block that is otherwise zero.
      procedure Take (Item : out Block) is
      begin
         Item := (others => 0);
         for W in Info.From .. Info.To - 1 loop
            if Cursor < Log'Length then
               Item (W) := Log (Cursor);
               Cursor := Cursor + 1;
            else
               Ok := False;
            end if;
         end loop;
      end Take;
   begin
      for N in 0 .. Natural (Log (Entries_At)) - 1 loop
         At_Word := First_Entry + N * Entry_Words;
         --  Made by this program and covered by a checksum, but a wrong
         --  value must not reach a run-time check.
         if Log (At_Word) / 2 ** 32 >= U64 (S.Zone_Limit)
           or else Log (At_Word) mod 2 ** 32 >= U64 (S.Piece_Blocks)
           or else Log (At_Word + 2) / 2 ** 32
                   >= Log (At_Word + 2) mod 2 ** 32
           or else Log (At_Word + 2) mod 2 ** 32 > Block_Words
         then
            Ok := False;
            return;
         end if;
         Info.Zone := Zone_Id (Log (At_Word) / 2 ** 32);
         Info.Stripe := Natural (Log (At_Word) mod 2 ** 32);
         Info.From := Natural (Log (At_Word + 2) / 2 ** 32);
         Info.To := Natural (Log (At_Word + 2) mod 2 ** 32);
         Info.Has_Parity := (Log (At_Word + 3) and 1) /= 0;
         for I in Column loop
            Info.Touched (I) := (Log (At_Word + 1) and 2 ** I) /= 0;
         end loop;

         declare
            Z     : Zone renames S.Zones (Info.Zone);
            Count : constant Natural :=
              (if Z.In_Use then Layout.Data_Columns (Z.Kind, Z.Width)
               else 0);
         begin
            if Count = 0 then
               Ok := False;
               return;
            end if;
            Map.Get (S, Info.Zone, Info.Stripe, Written, Ok);
            --  The block that came with the entry may be lost by now.
            Written := Written
              and then (On_P (S, Info.Zone, Info.Stripe, D)
                        or else On_Q (S, Info.Zone, Info.Stripe, D));
            Area.Disk_P := (others => 0);
            Area.Disk_Q := (others => 0);
            if Info.Has_Parity then
               if On_P (S, Info.Zone, Info.Stripe, D) then
                  Take (Area.Disk_P);
               else
                  Take (Area.Disk_Q);
               end if;
            end if;
            for I in 0 .. Count - 1 loop
               if Info.Touched (I) then
                  Take (Area.Delta_Block);
                  if Written
                    and then not Data_Member (S, Info.Zone, Info.Stripe, I).Lost
                  then
                     Patch (S, Data_Member (S, Info.Zone, Info.Stripe, I), Info.Stripe,
                            Info.From, Info.To, Area.Delta_Block, Ok);
                  end if;
                  if not Info.Has_Parity then
                     Parity.Update
                       (Area.Delta_Block, I, Area.Disk_P, Area.Disk_Q,
                        With_Q => Z.Kind = Raid6);
                  end if;
               end if;
            end loop;
            if not Written then
               null;
            elsif On_P (S, Info.Zone, Info.Stripe, D) then
               Patch (S, P_Member (S, Info.Zone, Info.Stripe), Info.Stripe,
                      Info.From, Info.To, Area.Disk_P, Ok);
            else
               Patch
                 (S, Q_Member (S, Info.Zone, Info.Stripe),
                  Info.Stripe, Info.From, Info.To, Area.Disk_Q, Ok);
            end if;
         end;
         exit when not Ok;
      end loop;
   end Replay;

   procedure Recover (S : State; Ok : in out Boolean) is
      Log    : Log_Words with Import, Address => Area.Log'Address;
      --  Batch in each half of each disk. 0: none.
      Found  : array (Slot, U64 range 0 .. 1) of U64 :=
        (others => (others => 0));
      Limit  : U64 := U64'Last;    --  look only at batches before this one
      Newest : U64;
      Good   : Boolean;
      Whole  : Boolean;
   begin
      if Batch_Blocks (S) = 0 then
         return;
      end if;
      for D in Slot loop
         if S.Disks (D).State = Working then
            for Half in U64 range 0 .. 1 loop
               Get_Record (S, D, Half, Good);
               if Good then
                  Found (D, Half) := Log (Batch_At);
               end if;
            end loop;
         end if;
      end loop;

      --  The stripes of a batch are only written when its records are safe
      --  on all its disks. Without one of them it never began, and the
      --  batch before it is the one to finish.
      loop
         Newest := 0;
         for D in Slot loop
            for Half in U64 range 0 .. 1 loop
               if Found (D, Half) < Limit and then Found (D, Half) > Newest
               then
                  Newest := Found (D, Half);
               end if;
            end loop;
         end loop;
         if Newest = 0 then
            return;
         end if;
         Whole := True;
         for D in Slot loop
            if Found (D, Newest mod 2) = Newest then
               Get_Record (S, D, Newest mod 2, Good);
               if not Good then
                  Ok := False;
                  return;
               end if;
               for N in 0 .. Natural (Log (Disks_At)) - 1 loop
                  for E in Slot loop
                     --  A missing disk does not count.
                     if S.Disks (E).State = Working
                       and then S.Disks (E).Uid = Log (Uids_At + N)
                       and then Found (E, Newest mod 2) /= Newest
                     then
                        Whole := False;
                     end if;
                  end loop;
               end loop;
               exit;
            end if;
         end loop;
         exit when Whole;
         Limit := Newest;
      end loop;

      for Number in Newest - 1 .. Newest loop
         for D in Slot loop
            if Number > 0 and then Found (D, Number mod 2) = Number then
               Get_Record (S, D, Number mod 2, Good);
               Ok := Ok and then Good;
               if Ok then
                  Replay (S, D, Ok);
               end if;
            end if;
         end loop;
         --  A power loss now must not leave the second without the first.
         IO.Flush (Ok);
      end loop;
   end Recover;

end Raid.Journal;
