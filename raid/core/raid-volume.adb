with Raid.Data;   use Raid.Data;
with Raid.IO;
with Raid.Journal;
with Raid.Layout;
with Raid.Map;
with Raid.Memory; use Raid.Memory;
with Raid.Parity;

package body Raid.Volume is
   use Raid.Tables;

   --  Part of a block, starting at byte From.
   procedure Get_Bytes (Item : Block; From : Natural; Data : out Byte_List) is
      Bytes : Block_As_Bytes with Import, Address => Item'Address;
   begin
      Data := Bytes (From .. From + Data'Length - 1);
   end Get_Bytes;

   procedure Set_Bytes
     (Item : in out Block; From : Natural; Data : Byte_List)
   is
      Bytes : Block_As_Bytes with Import, Address => Item'Address;
   begin
      Bytes (From .. From + Data'Length - 1) := Data;
   end Set_Bytes;

   --  The stripe in Area.Held, and which of its blocks are there.
   Held_Zone   : Any_Zone := None;
   Held_Stripe : Natural := 0;
   Known       : Parity.Flag_List := (others => False);
   Known_P     : Boolean := False;
   Known_Q     : Boolean := False;

   --  The block in Area.Single.
   Single_Slice  : Any_Slice := None;
   Single_Number : Natural := 0;

   --  The tables on the disks say which disks are missing.
   Recorded : Boolean := False;

   procedure Forget is
   begin
      Held_Zone := None;
      Single_Slice := None;
   end Forget;

   procedure Start is
   begin
      Forget;
      Map.Forget;
      Recorded := False;
      Journal.Start;
   end Start;

   procedure Find
     (S : State; Offset : Disk_Offset; Slice : out Any_Slice;
      Number : out Natural; Where : out Raid.Data.Place)
   is
      Block : constant Disk_Offset := Offset / Block_Bytes;
   begin
      Slice := None;
      Number := 0;
      Where := (None, 0, 0);
      if Offset < Size (S) then
         Slice := Slice_Id (Block / Disk_Offset (S.Piece_Blocks));
         Number := Natural (Block mod Disk_Offset (S.Piece_Blocks));
         if S.Slice_Zone (Slice) /= None then
            Where := Locate (S, Slice, Number);
            if Dead (S.Zones (Where.Zone)) then
               Where.Zone := None;
            end if;
         end if;
      end if;
   end Find;

   function Is_Held (Where : Raid.Data.Place) return Boolean is
     (Held_Zone /= None and then Held_Zone = Where.Zone
      and then Held_Stripe = Where.Stripe);

   procedure Read
     (S      : State;
      Offset : Disk_Offset;
      Data   : in out Byte_List;
      Ok     : in out Boolean)
   is
      Length : constant Natural := Data'Length;
      First  : Disk_Offset := Offset;
      Done   : Natural := 0;
      Inside : Natural;
      Count  : Natural;
      Slice  : Any_Slice;
      Number : Natural;
      Where  : Raid.Data.Place;
   begin
      while Done < Length and then Ok loop
         Inside := Natural (First mod Block_Bytes);
         Count := Natural'Min (Length - Done, Block_Bytes - Inside);
         Find (S, First, Slice, Number, Where);
         if Where.Zone = None then
            Ok := False;
            return;
         end if;
         if Is_Held (Where) and then Known (Where.Index) then
            Get_Bytes (Area.Held.Data (Where.Index), Inside,
                       Data (Done .. Done + Count - 1));
         else
            if Single_Slice /= Slice or else Single_Number /= Number then
               Single_Slice := None;
               Make_Right (S, Where.Zone, Where.Stripe, Ok);
               Read_Logical (S, Slice, Number, Area.Single, Ok);
               if not Ok then
                  return;
               end if;
               Single_Slice := Slice;
               Single_Number := Number;
            end if;
            Get_Bytes (Area.Single, Inside, Data (Done .. Done + Count - 1));
         end if;
         Done := Done + Count;
         First := First + Disk_Offset (Count);
      end loop;
   end Read;

   --  The part of a request that falls in one block.
   type Part is record
      Change  : Natural;
      Index   : Column;
      Request : Natural;
      --  First byte in the request and in the block.
      Start   : Natural;
      Inside  : Natural;
      Count   : Natural;
   end record;
   Most_Parts : constant := Journal.Max_Changes;

   --  The batch being written. It is too large for the stack.
   Parts    : array (0 .. Most_Parts - 1) of Part;
   Changes  : Journal.Change_List;
   Part_Count, Change_Count, Pool_Count : Natural := 0;

   function Batch_Limit (S : State) return Positive is
     (if S.Journal_Blocks = 0 then Most_Parts / 2
      else Integer'Max (1, Journal.Batch_Blocks (S) / 2));

   --  Read what is needed, apply the parts of change N, compute P and Q, and
   --  leave the new blocks in the pool.
   procedure Prepare (S : State; N : Natural; List : Request_List;
                      Ok : in out Boolean)
   is
      C      : Journal.Change renames Changes (N);
      Z      : Zone renames S.Zones (C.Zone);
      Count  : constant Positive := Layout.Data_Columns (Z.Kind, Z.Width);

      function At_Column (Col : Column) return Member is
        (Member_At (S, C.Zone, Col, C.Stripe));

      P_Lost : constant Boolean := At_Column
        (Layout.P_Column (Z.Kind, Z.Width, C.Stripe)).Lost;
      Q_Lost : constant Boolean := Z.Kind /= Raid6
        or else At_Column (Layout.Q_Column (Z.Width, C.Stripe)).Lost;

      function Member_Of (I : Column) return Column is
        (Layout.Data_Column (Z.Kind, Z.Width, C.Stripe, I));

      procedure Get (Col : Column; Item : out Block) is
      begin
         IO.Start_Read
           (At_Column (Col).Disk,
            Block_Offset (S, At_Column (Col), C.Stripe), Item, Ok);
      end Get;

      procedure Keep (Item : Block; Number : out Natural) is
      begin
         Number := Pool_Count;
         Area.Pool (Number) := Item;
         Pool_Count := Pool_Count + 1;
      end Keep;

      --  The parts write the whole block, so its old contents do not matter.
      Covered : Parity.Flag_List := (others => False);

      procedure Find_Covered is
         Done : Natural;
      begin
         for I in 0 .. Count - 1 loop
            Done := 0;
            if C.Touched (I) then
               for K in 0 .. Part_Count - 1 loop
                  if Parts (K).Change = N and then Parts (K).Index = I
                    and then Parts (K).Inside <= Done
                  then
                     Done := Integer'Max
                       (Done, Parts (K).Inside + Parts (K).Count);
                  end if;
               end loop;
            end if;
            Covered (I) := Done = Block_Bytes;
         end loop;
      end Find_Covered;

      --  Reads needed to update P and Q, and to compute them again. Each
      --  way is impossible when it needs a block that was lost.
      Update_Reads  : Natural := 0;
      Compute_Reads : Natural := 0;
      Can_Update    : Boolean := True;
      Can_Compute   : Boolean := True;
      Update        : Boolean;
      Matches       : Boolean;
      Written       : Boolean;
   begin
      Map.Get (S, C.Zone, C.Stripe, Written, Ok);
      if not Ok then
         return;
      end if;
      C.Fresh := not Written;
      if not Is_Held ((C.Zone, C.Stripe, 0)) then
         Held_Zone := C.Zone;
         Held_Stripe := C.Stripe;
         Known := (others => False);
         Known_P := False;
         Known_Q := False;
         if C.Fresh then
            for I in 0 .. Count - 1 loop
               Area.Held.Data (I) := (others => 0);
            end loop;
            Known := (others => True);
         end if;
      end if;
      Find_Covered;
      for I in 0 .. Count - 1 loop
         if not Known (I) then
            if C.Touched (I) then
               Update_Reads := Update_Reads + 1;
               if At_Column (Member_Of (I)).Lost then
                  Can_Update := False;
               end if;
            end if;
            if not Covered (I) then
               Compute_Reads := Compute_Reads + 1;
               if At_Column (Member_Of (I)).Lost then
                  Can_Compute := False;
               end if;
            end if;
         end if;
      end loop;
      if not P_Lost and then not Known_P then
         Update_Reads := Update_Reads + 1;
      end if;
      if not Q_Lost and then not Known_Q then
         Update_Reads := Update_Reads + 1;
      end if;

      if not Can_Update and then not Can_Compute then
         Read_Stripe (S, C.Zone, C.Stripe, Area.Held, Matches, Ok);
         Known := (others => True);
         Update := False;
      else
         Update := Can_Update
           and then (not Can_Compute or else Update_Reads < Compute_Reads);
         for I in 0 .. Count - 1 loop
            if not Known (I)
              and then (if Update then C.Touched (I) else not Covered (I))
            then
               Get (Member_Of (I), Area.Held.Data (I));
               Known (I) := True;
            end if;
         end loop;
         if Update and then not P_Lost and then not Known_P then
            Get (Layout.P_Column (Z.Kind, Z.Width, C.Stripe), Area.Held.P);
         end if;
         if Update and then not Q_Lost and then not Known_Q then
            Get (Layout.Q_Column (Z.Width, C.Stripe), Area.Held.Q);
         end if;
         IO.Wait (Ok);
      end if;
      if not Ok then
         return;
      end if;

      for I in 0 .. Count - 1 loop
         if C.Touched (I) then
            if Update then
               Area.Delta_Block := Area.Held.Data (I);
            end if;
            for K in 0 .. Part_Count - 1 loop
               if Parts (K).Change = N and then Parts (K).Index = I then
                  declare
                     R     : Request renames List (Parts (K).Request);
                     Bytes : Byte_List (0 .. R.Length - 1)
                       with Import, Address => R.Data;
                  begin
                     Set_Bytes
                       (Area.Held.Data (I), Parts (K).Inside,
                        Bytes (Parts (K).Start
                               .. Parts (K).Start + Parts (K).Count - 1));
                  end;
               end if;
            end loop;
            Known (I) := True;
            if Update then
               for W in Block'Range loop
                  Area.Delta_Block (W) :=
                    Area.Delta_Block (W) xor Area.Held.Data (I) (W);
               end loop;
               Parity.Update
                 (Area.Delta_Block, I, Area.Held.P, Area.Held.Q,
                  With_Q => not Q_Lost);
            end if;
            Keep (Area.Held.Data (I), C.Data (I));
         end if;
      end loop;
      if Update then
         Known_P := not P_Lost;
         Known_Q := not Q_Lost;
      else
         Parity.Compute (Area.Held.Data, Count, Area.Held.P, Area.Held.Q);
         Known_P := True;
         Known_Q := True;
      end if;
      if not P_Lost then
         Keep (Area.Held.P, C.P);
      end if;
      if not Q_Lost then
         Keep (Area.Held.Q, C.Q);
      end if;
   end Prepare;

   --  Write change N to its place.
   procedure Store (S : State; N : Natural; Ok : in out Boolean) is
      C : Journal.Change renames Changes (N);
      Z : Zone renames S.Zones (C.Zone);

      procedure Put (Col : Column; Item : Block) is
         M     : constant Member := Member_At (S, C.Zone, Col, C.Stripe);
         Bytes : Block_As_Bytes with Import, Address => Item'Address;
      begin
         if not M.Lost then
            IO.Start_Write
              (M.Disk, Block_Offset (S, M, C.Stripe), Bytes, Ok);
         end if;
      end Put;
   begin
      for I in 0 .. Layout.Data_Columns (Z.Kind, Z.Width) - 1 loop
         if C.Touched (I) then
            Put (Layout.Data_Column (Z.Kind, Z.Width, C.Stripe, I),
                 Area.Pool (C.Data (I)));
         elsif C.Fresh then
            Put (Layout.Data_Column (Z.Kind, Z.Width, C.Stripe, I),
                 Area.Zero);
         end if;
      end loop;
      Put (Layout.P_Column (Z.Kind, Z.Width, C.Stripe), Area.Pool (C.P));
      if Z.Kind = Raid6 then
         Put (Layout.Q_Column (Z.Width, C.Stripe), Area.Pool (C.Q));
      end if;
   end Store;

   --  Split a request into parts, and group them by stripe.
   procedure Split
     (S : in out State; List : Request_List; Number : Natural;
      Ok : in out Boolean)
   is
      First  : Disk_Offset := List (Number).Offset;
      Done   : Natural := 0;
      Inside : Natural;
      Count  : Natural;
      Slice  : Any_Slice;
      Block  : Natural;
      Where  : Raid.Data.Place;
      Target : Natural;
   begin
      while Done < List (Number).Length and then Ok loop
         Find (S, First, Slice, Block, Where);
         if Where.Zone = None or else Part_Count = Most_Parts then
            Ok := False;
            return;
         end if;
         Touch (S, Slice, Block, Where);
         if Slice = Single_Slice and then Block = Single_Number then
            Single_Slice := None;
         end if;
         Inside := Natural (First mod Block_Bytes);
         Count := Natural'Min
           (List (Number).Length - Done, Block_Bytes - Inside);

         Target := Change_Count;
         for N in 0 .. Change_Count - 1 loop
            if Changes (N).Zone = Where.Zone
              and then Changes (N).Stripe = Where.Stripe
            then
               Target := N;
            end if;
         end loop;
         if Target = Change_Count then
            Changes (Target) :=
              (Where.Zone, Where.Stripe, (others => False), Inside,
               Inside + Count, (others => 0), 0, 0, False);
            Change_Count := Change_Count + 1;
         end if;
         Changes (Target).Touched (Where.Index) := True;
         Changes (Target).From :=
           Natural'Min (Changes (Target).From, Inside);
         Changes (Target).To :=
           Natural'Max (Changes (Target).To, Inside + Count);
         Parts (Part_Count) :=
           (Target, Where.Index, Number, Done, Inside, Count);
         Part_Count := Part_Count + 1;
         Done := Done + Count;
         First := First + Disk_Offset (Count);
      end loop;
   end Split;

   procedure Write_Batch
     (S : in out State; List : Request_List; Ok : in out Boolean)
   is
      Mark : Boolean := not Recorded;
   begin
      Part_Count := 0;
      Change_Count := 0;
      Pool_Count := 0;
      for Number in List'Range loop
         Split (S, List, Number, Ok);
      end loop;
      if not Ok then
         return;
      end if;

      for N in 0 .. Change_Count - 1 loop
         if not S.Zones (Changes (N).Zone).Dirty then
            Open_Zone (S, Changes (N).Zone, Ok);
            Mark := True;
         end if;
      end loop;
      if Mark then
         S.Journaled := Journal.Batch_Blocks (S) > 0;
         Commit (S, Ok);
         Recorded := Ok;
      end if;
      for N in 0 .. Change_Count - 1 loop
         if Ok then
            Make_Right (S, Changes (N).Zone, Changes (N).Stripe, Ok);
            Prepare (S, N, List, Ok);
         end if;
      end loop;
      if Ok and then S.Journaled then
         Journal.Write (S, Changes, Change_Count, Ok);
      end if;
      if Ok then
         for N in 0 .. Change_Count - 1 loop
            Store (S, N, Ok);
         end loop;
         IO.Wait (Ok);
         for N in 0 .. Change_Count - 1 loop
            if Changes (N).Fresh and then Ok then
               Map.Mark (S, Changes (N).Zone, Changes (N).Stripe, Ok);
            end if;
         end loop;
      end if;
      if not Ok then
         Forget;
      end if;
   end Write_Batch;

   procedure Write
     (S      : in out State;
      Offset : Disk_Offset;
      Data   : Byte_List;
      Ok     : in out Boolean)
   is
      Done  : Natural := 0;
      Count : Natural;
      List  : Request_List (0 .. 0);
   begin
      while Done < Data'Length and then Ok loop
         Count := Natural'Min (Data'Length - Done, Block_Bytes);
         List (0) :=
           (Offset + Disk_Offset (Done), Count, Data (Done)'Address);
         Write_Batch (S, List, Ok);
         Done := Done + Count;
      end loop;
   end Write;

   procedure Recover
     (S : in out State; Changed : out Boolean; Ok : in out Boolean) is
   begin
      Changed := False;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use
           and then (S.Zones (Id).Dirty
                     or else (S.Job.Active and then S.Job.Zone = Id))
         then
            Map.Reconcile (S, Id, Ok);
         end if;
         Changed := Changed or else S.Zones (Id).Dirty;
      end loop;
      if not Changed or else not Ok then
         return;
      end if;
      if S.Journaled then
         Journal.Recover (S, Ok);
      end if;
      if not Ok then
         return;
      end if;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).Dirty then
            S.Zones (Id).Dirty := False;
            if not S.Journaled or else S.Zones (Id).Kind = Mirror then
               S.Zones (Id).Stale := True;
               --  Stripes that were right may be wrong again.
               if S.Job.Active and then S.Job.Kind = Resync_Job
                 and then S.Job.Zone = Id
               then
                  S.Job.Active := False;
               end if;
            end if;
         end if;
      end loop;
      S.Journaled := False;
   end Recover;

   procedure Clear_Marks (S : in out State; Changed : out Boolean) is
   begin
      Changed := False;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).Dirty then
            S.Zones (Id).Dirty := False;
            Changed := True;
         end if;
      end loop;
   end Clear_Marks;

   procedure Clean (S : in out State; Ok : in out Boolean) is
      Changed : Boolean;
   begin
      Clear_Marks (S, Changed);
      if Changed then
         Commit (S, Ok);
      end if;
   end Clean;

end Raid.Volume;
