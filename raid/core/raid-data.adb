with Raid.IO;
with Raid.Layout;
with Raid.Memory;   use Raid.Memory;
with Raid.Metadata;

package body Raid.Data is
   use Raid.Tables;

   Length : Natural;
   Zero   : constant Block := (others => 0);

   function Locate
     (S : State; Slice : Slice_Id; Offset : Natural) return Place
   is
      Id     : constant Zone_Id := S.Slice_Zone (Slice);
      Data   : constant Positive :=
        Layout.Data_Columns (S.Zones (Id).Kind, S.Zones (Id).Width);
      Block  : Natural := Offset;
   begin
      for Position in Column loop
         exit when S.Zones (Id).Slices (Position) = Slice;
         Block := Block + S.Piece_Blocks;
      end loop;
      return (Id, Block / Data, Block mod Data);
   end Locate;

   procedure Commit (S : in out State; Ok : in out Boolean) is
   begin
      IO.Flush (Ok);
      if not Ok then
         return;
      end if;
      S.Generation := S.Generation + 1;
      Metadata.Encode (S, Area.Meta, Length);
      for D in Slot loop
         if S.Disks (D).State = Working then
            Metadata.Set_Disk (Area.Meta, S.Disks (D).Uid);
            IO.Write_Meta
              (D, Meta_Copy (S.Generation mod 2), Area.Meta, Length, Ok);
         end if;
      end loop;
      IO.Flush (Ok);
   end Commit;

   procedure Refresh (S : State; Disk : Slot; Ok : in out Boolean) is
   begin
      Metadata.Encode (S, Area.Meta, Length);
      Metadata.Set_Disk (Area.Meta, S.Disks (Disk).Uid);
      IO.Write_Meta
        (Disk, Meta_Copy (S.Generation mod 2), Area.Meta, Length, Ok);
      IO.Flush (Ok);
   end Refresh;

   procedure Zero_Zone (S : State; Id : Zone_Id; Ok : in out Boolean) is
   begin
      for C in 0 .. S.Zones (Id).Width - 1 loop
         for Stripe in 0 .. S.Piece_Blocks - 1 loop
            IO.Write_Block
              (S.Zones (Id).Members (C).Disk,
               Block_Offset (S, S.Zones (Id).Members (C), Stripe), Zero, Ok);
         end loop;
      end loop;
   end Zero_Zone;

   procedure Read_Stripe
     (S       : State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Matches : out Boolean;
      Ok      : in out Boolean)
   is
      Z     : Zone renames S.Zones (Id);
      Count : constant Positive := Layout.Data_Columns (Z.Kind, Z.Width);
      P_Col : constant Column := Layout.P_Column (Z.Kind, Z.Width, Number);
      Q_Col : constant Column := Layout.Q_Column (Z.Width, Number);
      Has_P : constant Boolean := not Z.Members (P_Col).Lost;
      Has_Q : constant Boolean :=
        Z.Kind = Raid6 and then not Z.Members (Q_Col).Lost;
      First  : Any_Slot := None;
      Second : Any_Slot := None;
      Col    : Column;
   begin
      for I in 0 .. Count - 1 loop
         Col := Layout.Data_Column (Z.Kind, Z.Width, Number, I);
         if not Z.Members (Col).Lost then
            IO.Read_Block
              (Z.Members (Col).Disk, Block_Offset (S, Z.Members (Col), Number),
               Buffer.Data (I), Ok);
         elsif First = None then
            First := I;
         else
            Second := I;
         end if;
      end loop;
      if Has_P then
         IO.Read_Block
           (Z.Members (P_Col).Disk,
            Block_Offset (S, Z.Members (P_Col), Number), Area.Disk_P, Ok);
      end if;
      if Has_Q then
         IO.Read_Block
           (Z.Members (Q_Col).Disk,
            Block_Offset (S, Z.Members (Q_Col), Number), Area.Disk_Q, Ok);
      end if;

      if Second /= None then
         Parity.Recover_Two
           (Buffer.Data, Count, First, Second, Area.Disk_P, Area.Disk_Q);
      elsif First /= None and then Has_P then
         Parity.Recover_With_P (Buffer.Data, Count, First, Area.Disk_P);
      elsif First /= None then
         Parity.Recover_With_Q (Buffer.Data, Count, First, Area.Disk_Q);
      end if;

      Parity.Compute (Buffer.Data, Count, Buffer.P, Buffer.Q);
      Matches := True;
      for W in Block'Range loop
         if (Has_P and then Buffer.P (W) /= Area.Disk_P (W))
           or else (Has_Q and then Buffer.Q (W) /= Area.Disk_Q (W))
         then
            Matches := False;
         end if;
      end loop;
   end Read_Stripe;

   --  Write a stripe to these members, which need not be in the tables.
   procedure Write_Columns
     (S       : State;
      Kind    : Raid_Kind;
      Width   : Zone_Width;
      Members : Member_List;
      Number  : Natural;
      Buffer  : Stripe;
      Changed : Parity.Flag_List;
      Ok      : in out Boolean)
   is
      Count : constant Positive := Layout.Data_Columns (Kind, Width);

      procedure Put (Col : Column; Item : Block) is
      begin
         if not Members (Col).Lost then
            IO.Write_Block
              (Members (Col).Disk, Block_Offset (S, Members (Col), Number),
               Item, Ok);
         end if;
      end Put;
   begin
      for I in 0 .. Count - 1 loop
         if Changed (I) then
            Put (Layout.Data_Column (Kind, Width, Number, I),
                 Buffer.Data (I));
         end if;
      end loop;
      Put (Layout.P_Column (Kind, Width, Number), Buffer.P);
      if Kind = Raid6 then
         Put (Layout.Q_Column (Width, Number), Buffer.Q);
      end if;
   end Write_Columns;

   procedure Write_Stripe
     (S       : State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Changed : Parity.Flag_List;
      Ok      : in out Boolean) is
   begin
      Parity.Compute
        (Buffer.Data,
         Layout.Data_Columns (S.Zones (Id).Kind, S.Zones (Id).Width),
         Buffer.P, Buffer.Q);
      Write_Blocks (S, Id, Number, Buffer, Changed, Ok);
   end Write_Stripe;

   procedure Write_Blocks
     (S       : State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : Stripe;
      Changed : Parity.Flag_List;
      Ok      : in out Boolean) is
   begin
      Write_Columns
        (S, S.Zones (Id).Kind, S.Zones (Id).Width, S.Zones (Id).Members,
         Number, Buffer, Changed, Ok);
   end Write_Blocks;

   procedure Resync_Zone (S : State; Id : Zone_Id; Ok : in out Boolean) is
      Z       : Zone renames S.Zones (Id);
      Matches : Boolean;
      No_Data : constant Parity.Flag_List := (others => False);
   begin
      if Lost_Count (Z) > 0 then
         return;
      end if;
      for Number in 0 .. S.Piece_Blocks - 1 loop
         Read_Stripe (S, Id, Number, Area.Source, Matches, Ok);
         if not Matches then
            Write_Stripe (S, Id, Number, Area.Source, No_Data, Ok);
         end if;
      end loop;
   end Resync_Zone;

   procedure Copy_Piece
     (S : State; Id : Zone_Id; Col : Column; To : Slot; Piece : Piece_Id;
      Ok : in out Boolean)
   is
      Target : constant Member := (To, Piece, False, None);
   begin
      for Number in 0 .. S.Piece_Blocks - 1 loop
         IO.Read_Block
           (S.Zones (Id).Members (Col).Disk,
            Block_Offset (S, S.Zones (Id).Members (Col), Number),
            Area.Transfer, Ok);
         IO.Write_Block
           (To, Block_Offset (S, Target, Number), Area.Transfer, Ok);
      end loop;
   end Copy_Piece;

   procedure Rebuild_Piece
     (S : State; Id : Zone_Id; Col : Column; To : Slot; Piece : Piece_Id;
      Ok : in out Boolean)
   is
      Z       : Zone renames S.Zones (Id);
      Target  : constant Member := (To, Piece, False, None);
      Matches : Boolean;
   begin
      for Number in 0 .. S.Piece_Blocks - 1 loop
         Read_Stripe (S, Id, Number, Area.Source, Matches, Ok);
         if Col = Layout.P_Column (Z.Kind, Z.Width, Number) then
            IO.Write_Block
              (To, Block_Offset (S, Target, Number), Area.Source.P, Ok);
         elsif Z.Kind = Raid6
           and then Col = Layout.Q_Column (Z.Width, Number)
         then
            IO.Write_Block
              (To, Block_Offset (S, Target, Number), Area.Source.Q, Ok);
         else
            for I in 0 .. Layout.Data_Columns (Z.Kind, Z.Width) - 1 loop
               if Layout.Data_Column (Z.Kind, Z.Width, Number, I) = Col then
                  IO.Write_Block
                    (To, Block_Offset (S, Target, Number),
                     Area.Source.Data (I),
                     Ok);
               end if;
            end loop;
         end if;
      end loop;
   end Rebuild_Piece;

   procedure Read_Logical
     (S : State; Slice : Slice_Id; Offset : Natural; Item : out Block;
      Ok : in out Boolean)
   is
      Where   : constant Place := Locate (S, Slice, Offset);
      Z       : Zone renames S.Zones (Where.Zone);
      M       : Member renames Z.Members
        (Layout.Data_Column (Z.Kind, Z.Width, Where.Stripe, Where.Index));
      Matches : Boolean;
   begin
      if M.Lost then
         Read_Stripe (S, Where.Zone, Where.Stripe, Area.Source, Matches, Ok);
         Item := Area.Source.Data (Where.Index);
      else
         IO.Read_Block
           (M.Disk, Block_Offset (S, M, Where.Stripe), Item, Ok);
      end if;
   end Read_Logical;

   procedure Build_Zone
     (S       : State;
      Kind    : Raid_Kind;
      Width   : Zone_Width;
      Members : Member_List;
      Slices  : Slice_List;
      Ok      : in out Boolean)
   is
      Count : constant Positive := Layout.Data_Columns (Kind, Width);
      Index : Natural;
      Slice : Any_Slice;
      Everything : constant Parity.Flag_List := (others => True);
   begin
      for Number in 0 .. S.Piece_Blocks - 1 loop
         for I in 0 .. Count - 1 loop
            Index := Number * Count + I;
            Slice := Slices (Index / S.Piece_Blocks);
            if Slice = None or else S.Slice_Zone (Slice) = None then
               Area.Output.Data (I) := Zero;
            else
               Read_Logical (S, Slice, Index mod S.Piece_Blocks,
                             Area.Output.Data (I), Ok);
            end if;
         end loop;
         Parity.Compute
           (Area.Output.Data, Count, Area.Output.P, Area.Output.Q);
         Write_Columns
           (S, Kind, Width, Members, Number, Area.Output, Everything, Ok);
      end loop;
   end Build_Zone;

end Raid.Data;
