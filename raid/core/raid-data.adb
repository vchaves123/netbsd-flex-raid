with Raid.IO;
with Raid.Layout;
with Raid.Metadata;

package body Raid.Data is
   use Raid.Tables;

   Meta   : Meta_Buffer;
   Length : Natural;
   Zero   : constant Block := (others => 0);

   Disk_P : Block;
   Disk_Q : Block;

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
      Metadata.Encode (S, Meta, Length);
      for D in Slot loop
         if S.Disks (D).State = Working then
            Metadata.Set_Disk (Meta, S.Disks (D).Uid);
            IO.Write_Meta
              (D, Meta_Copy (S.Generation mod 2), Meta, Length, Ok);
         end if;
      end loop;
      IO.Flush (Ok);
   end Commit;

   procedure Refresh (S : State; Disk : Slot; Ok : in out Boolean) is
   begin
      Metadata.Encode (S, Meta, Length);
      Metadata.Set_Disk (Meta, S.Disks (Disk).Uid);
      IO.Write_Meta
        (Disk, Meta_Copy (S.Generation mod 2), Meta, Length, Ok);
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
            Block_Offset (S, Z.Members (P_Col), Number), Disk_P, Ok);
      end if;
      if Has_Q then
         IO.Read_Block
           (Z.Members (Q_Col).Disk,
            Block_Offset (S, Z.Members (Q_Col), Number), Disk_Q, Ok);
      end if;

      if Second /= None then
         Parity.Recover_Two
           (Buffer.Data, Count, First, Second, Disk_P, Disk_Q);
      elsif First /= None and then Has_P then
         Parity.Recover_With_P (Buffer.Data, Count, First, Disk_P);
      elsif First /= None then
         Parity.Recover_With_Q (Buffer.Data, Count, First, Disk_Q);
      end if;

      Parity.Compute (Buffer.Data, Count, Buffer.P, Buffer.Q);
      Matches := True;
      for W in Block'Range loop
         if (Has_P and then Buffer.P (W) /= Disk_P (W))
           or else (Has_Q and then Buffer.Q (W) /= Disk_Q (W))
         then
            Matches := False;
         end if;
      end loop;
   end Read_Stripe;

   procedure Write_Stripe
     (S       : State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Changed : Parity.Lost_List;
      Ok      : in out Boolean)
   is
      Z     : Zone renames S.Zones (Id);
      Count : constant Positive := Layout.Data_Columns (Z.Kind, Z.Width);

      procedure Put (Col : Column; Item : Block) is
      begin
         if not Z.Members (Col).Lost then
            IO.Write_Block
              (Z.Members (Col).Disk, Block_Offset (S, Z.Members (Col), Number),
               Item, Ok);
         end if;
      end Put;
   begin
      Parity.Compute (Buffer.Data, Count, Buffer.P, Buffer.Q);
      for I in 0 .. Count - 1 loop
         if Changed (I) then
            Put (Layout.Data_Column (Z.Kind, Z.Width, Number, I),
                 Buffer.Data (I));
         end if;
      end loop;
      Put (Layout.P_Column (Z.Kind, Z.Width, Number), Buffer.P);
      if Z.Kind = Raid6 then
         Put (Layout.Q_Column (Z.Width, Number), Buffer.Q);
      end if;
   end Write_Stripe;

end Raid.Data;
