with Raid.Data;   use Raid.Data;
with Raid.IO;
with Raid.Layout;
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
      Recorded := False;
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
         if S.Slice_Zone (Slice) /= None
           and then not Dead (S.Zones (S.Slice_Zone (Slice)))
         then
            Where := Locate (S, Slice, Number);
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

   --  Write to blocks First .. Last of the stripe that is held. The first
   --  one starts at byte Inside. Data is what goes there.
   procedure Write_Held
     (S           : State;
      First, Last : Column;
      Inside      : Natural;
      Data        : Byte_List;
      Ok          : in out Boolean)
   is
      Z      : Zone renames S.Zones (Held_Zone);
      Count  : constant Positive := Layout.Data_Columns (Z.Kind, Z.Width);
      P_Lost : constant Boolean := Z.Members
        (Layout.P_Column (Z.Kind, Z.Width, Held_Stripe)).Lost;
      Q_Lost : constant Boolean := Z.Kind /= Raid6
        or else Z.Members (Layout.Q_Column (Z.Width, Held_Stripe)).Lost;

      function Member_Of (I : Column) return Column is
        (Layout.Data_Column (Z.Kind, Z.Width, Held_Stripe, I));

      procedure Get (Col : Column; Item : out Block) is
      begin
         IO.Read_Block
           (Z.Members (Col).Disk,
            Block_Offset (S, Z.Members (Col), Held_Stripe), Item, Ok);
      end Get;

      --  Part of block I that is written.
      procedure Extent (I : Column; From, Bytes : out Natural) is
      begin
         From := (if I = First then Inside else 0);
         Bytes := Natural'Min
           (Block_Bytes - From,
            Inside + Data'Length - (I - First) * Block_Bytes - From);
      end Extent;

      --  Reads needed to update P and Q, and to compute them again. Each
      --  way is impossible when it needs a block that was lost.
      Update_Reads  : Natural := 0;
      Compute_Reads : Natural := 0;
      Can_Update    : Boolean := True;
      Can_Compute   : Boolean := True;
      Update        : Boolean;
      From, Bytes   : Natural;
      Start         : Natural;
      Matches       : Boolean;
      Changed       : Parity.Flag_List := (others => False);
   begin
      for I in 0 .. Count - 1 loop
         if not Known (I) then
            Bytes := 0;
            if I in First .. Last then
               Extent (I, From, Bytes);
               Update_Reads := Update_Reads + 1;
               if Z.Members (Member_Of (I)).Lost then
                  Can_Update := False;
               end if;
            end if;
            if Bytes < Block_Bytes then
               Compute_Reads := Compute_Reads + 1;
               if Z.Members (Member_Of (I)).Lost then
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
         Read_Stripe (S, Held_Zone, Held_Stripe, Area.Held, Matches, Ok);
         Known := (others => True);
         Update := False;
      else
         Update := Can_Update
           and then (not Can_Compute or else Update_Reads < Compute_Reads);
         for I in 0 .. Count - 1 loop
            if not Known (I) then
               Bytes := 0;
               if I in First .. Last then
                  Extent (I, From, Bytes);
               end if;
               if (if Update then Bytes > 0 else Bytes < Block_Bytes) then
                  Get (Member_Of (I), Area.Held.Data (I));
                  Known (I) := True;
               end if;
            end if;
         end loop;
         if Update and then not P_Lost and then not Known_P then
            Get (Layout.P_Column (Z.Kind, Z.Width, Held_Stripe),
                 Area.Held.P);
         end if;
         if Update and then not Q_Lost and then not Known_Q then
            Get (Layout.Q_Column (Z.Width, Held_Stripe), Area.Held.Q);
         end if;
      end if;
      if not Ok then
         return;
      end if;

      for I in First .. Last loop
         if Update then
            Area.Delta_Block := Area.Held.Data (I);
         end if;
         Extent (I, From, Bytes);
         Start := Data'First + (I - First) * Block_Bytes + From - Inside;
         Set_Bytes (Area.Held.Data (I), From,
                    Data (Start .. Start + Bytes - 1));
         Known (I) := True;
         Changed (I) := True;
         if Update then
            for W in Block'Range loop
               Area.Delta_Block (W) :=
                 Area.Delta_Block (W) xor Area.Held.Data (I) (W);
            end loop;
            Parity.Update
              (Area.Delta_Block, I, Area.Held.P, Area.Held.Q);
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
      Write_Blocks
        (S, Held_Zone, Held_Stripe, Area.Held, Changed, Ok);
   end Write_Held;

   procedure Write
     (S      : in out State;
      Offset : Disk_Offset;
      Data   : Byte_List;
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
      Blocks : Positive;
   begin
      while Done < Length and then Ok loop
         Find (S, First, Slice, Number, Where);
         if Where.Zone = None then
            Ok := False;
            return;
         end if;
         --  As much as fits in this stripe and slice. The blocks of a slice
         --  follow each other in the zone.
         Inside := Natural (First mod Block_Bytes);
         Blocks := Natural'Min
           (Layout.Data_Columns
              (S.Zones (Where.Zone).Kind, S.Zones (Where.Zone).Width)
              - Where.Index,
            S.Piece_Blocks - Number);
         Count := Natural'Min
           (Length - Done, Blocks * Block_Bytes - Inside);

         if not Recorded or else not S.Zones (Where.Zone).Dirty then
            S.Zones (Where.Zone).Dirty := True;
            Commit (S, Ok);
            Recorded := Ok;
         end if;
         if Ok then
            if not Is_Held (Where) then
               Held_Zone := Where.Zone;
               Held_Stripe := Where.Stripe;
               Known := (others => False);
               Known_P := False;
               Known_Q := False;
            end if;
            Single_Slice := None;
            Write_Held
              (S, Where.Index,
               Where.Index + (Inside + Count - 1) / Block_Bytes, Inside,
               Data (Done .. Done + Count - 1), Ok);
         end if;
         if not Ok then
            Forget;
         end if;
         Done := Done + Count;
         First := First + Disk_Offset (Count);
      end loop;
   end Write;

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
