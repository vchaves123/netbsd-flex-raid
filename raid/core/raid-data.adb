with Raid.IO;
with Raid.Layout;
with Raid.Memory;   use Raid.Memory;
with Raid.Metadata;

package body Raid.Data is
   use Raid.Tables;

   Length : Natural;

   function Locate
     (S : State; Slice : Slice_Id; Offset : Natural) return Place
   is
      Id     : constant Zone_Id := S.Slice_Zone (Slice);
      Data   : constant Positive :=
        Layout.Data_Columns (S.Zones (Id).Kind, S.Zones (Id).Width);
      Block  : Natural := Offset;
   begin
      if S.Job.Active and then S.Job.Kind = Build_Job then
         for Position in Column loop
            if S.Job.Slices (Position) = Slice then
               declare
                  New_Data : constant Positive := Layout.Data_Columns
                    (S.Zones (S.Job.Zone).Kind, S.Zones (S.Job.Zone).Width);
                  New_Block : constant Natural :=
                    Offset + Position * S.Piece_Blocks;
               begin
                  if New_Block / New_Data < S.Job.Saved then
                     return (S.Job.Zone, New_Block / New_Data,
                             New_Block mod New_Data);
                  end if;
               end;
            end if;
         end loop;
      end if;
      for Position in Column loop
         exit when S.Zones (Id).Slices (Position) = Slice;
         Block := Block + S.Piece_Blocks;
      end loop;
      return (Id, Block / Data, Block mod Data);
   end Locate;

   procedure Flush (S : State; Ok : in out Boolean) is
   begin
      Map.Save (S, Ok);
      IO.Flush (Ok);
   end Flush;

   procedure Commit (S : in out State; Ok : in out Boolean) is
   begin
      Flush (S, Ok);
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
      --  The zones may have changed.
      Map.Forget;
   end Commit;

   procedure Refresh (S : State; Disk : Slot; Ok : in out Boolean) is
   begin
      Metadata.Encode (S, Area.Meta, Length);
      Metadata.Set_Disk (Area.Meta, S.Disks (Disk).Uid);
      IO.Write_Meta
        (Disk, Meta_Copy (S.Generation mod 2), Area.Meta, Length, Ok);
      IO.Flush (Ok);
   end Refresh;

   procedure Open_Zone
     (S : in out State; Id : Zone_Id; Ok : in out Boolean) is
   begin
      if S.Zones (Id).Blank then
         Map.Clear (S, Id, Ok);
         S.Zones (Id).Blank := False;
      end if;
      S.Zones (Id).Dirty := True;
   end Open_Zone;

   --  A disk to leave out when reading a stripe.
   Avoid : Any_Slot := None;

   --  Where each block of a stripe is now.
   function Members_At
     (S : State; Id : Zone_Id; Stripe : Natural) return Member_List
   is
      Result : Member_List := S.Zones (Id).Members;
   begin
      if Copying (S, Id) then
         Result (S.Job.Col) := Member_At (S, Id, S.Job.Col, Stripe);
      end if;
      if Avoid /= None then
         for C in 0 .. S.Zones (Id).Width - 1 loop
            if Result (C).Disk = Avoid then
               Result (C).Lost := True;
            end if;
         end loop;
      end if;
      return Result;
   end Members_At;

   function Lost_At (M : Member_List; Width : Zone_Width) return Natural is
      Count : Natural := 0;
   begin
      for C in 0 .. Width - 1 loop
         if M (C).Lost then
            Count := Count + 1;
         end if;
      end loop;
      return Count;
   end Lost_At;

   procedure Read_Stripe
     (S       : State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Matches : out Boolean;
      Ok      : in out Boolean)
   is
      Z     : Zone renames S.Zones (Id);
      M     : constant Member_List := Members_At (S, Id, Number);
      Count : constant Positive := Layout.Data_Columns (Z.Kind, Z.Width);
      P_Col : constant Column := Layout.P_Column (Z.Kind, Z.Width, Number);
      Q_Col : constant Column := Layout.Q_Column (Z.Width, Number);
      Has_P : constant Boolean := not M (P_Col).Lost;
      Has_Q : constant Boolean := Z.Kind = Raid6 and then not M (Q_Col).Lost;
      First  : Any_Slot := None;
      Second : Any_Slot := None;
      Col    : Column;
      Written : Boolean;

      procedure Get (C : Column; Item : out Block) is
      begin
         IO.Start_Read
           (M (C).Disk, Block_Offset (S, M (C), Number), Item, Ok);
      end Get;
   begin
      Matches := True;
      Map.Get (S, Id, Number, Written, Ok);
      if not Written then
         for I in 0 .. Count - 1 loop
            Buffer.Data (I) := (others => 0);
         end loop;
         Buffer.P := (others => 0);
         Buffer.Q := (others => 0);
         return;
      elsif Lost_At (M, Z.Width) > Layout.Parities (Z.Kind) then
         Ok := False;
         return;
      end if;
      for I in 0 .. Count - 1 loop
         Col := Layout.Data_Column (Z.Kind, Z.Width, Number, I);
         if not M (Col).Lost then
            Get (Col, Buffer.Data (I));
         elsif First = None then
            First := I;
         else
            Second := I;
         end if;
      end loop;
      if Has_P then
         Get (P_Col, Area.Disk_P);
      end if;
      if Has_Q then
         Get (Q_Col, Area.Disk_Q);
      end if;
      IO.Wait (Ok);
      if not Ok then
         return;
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
         Bytes : Block_As_Bytes with Import, Address => Item'Address;
      begin
         if not Members (Col).Lost then
            IO.Start_Write
              (Members (Col).Disk, Block_Offset (S, Members (Col), Number),
               Bytes, Ok);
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
      IO.Wait (Ok);
   end Write_Columns;

   procedure Write_Stripe
     (S       : State;
      Id      : Zone_Id;
      Number  : Natural;
      Buffer  : in out Stripe;
      Changed : Parity.Flag_List;
      Ok      : in out Boolean)
   is
      Z       : Zone renames S.Zones (Id);
      Written : Boolean;
   begin
      Parity.Compute
        (Buffer.Data, Layout.Data_Columns (Z.Kind, Z.Width),
         Buffer.P, Buffer.Q);
      Map.Get (S, Id, Number, Written, Ok);
      Write_Columns
        (S, Z.Kind, Z.Width, Members_At (S, Id, Number), Number, Buffer,
         (if Written then Changed else (others => True)), Ok);
      if not Written then
         Map.Mark (S, Id, Number, Ok);
      end if;
   end Write_Stripe;

   procedure Read_Logical
     (S : State; Slice : Slice_Id; Offset : Natural; Item : out Block;
      Ok : in out Boolean)
   is
      Where   : constant Place := Locate (S, Slice, Offset);
      Z       : Zone renames S.Zones (Where.Zone);
      M       : constant Member := Member_At
        (S, Where.Zone,
         Layout.Data_Column (Z.Kind, Z.Width, Where.Stripe, Where.Index),
         Where.Stripe);
      Matches : Boolean;
      Written : Boolean;
   begin
      Map.Get (S, Where.Zone, Where.Stripe, Written, Ok);
      if not Written then
         Item := (others => 0);
      elsif M.Lost then
         Read_Stripe (S, Where.Zone, Where.Stripe, Area.Source, Matches, Ok);
         Item := Area.Source.Data (Where.Index);
      else
         IO.Read_Block
           (M.Disk, Block_Offset (S, M, Where.Stripe), Item, Ok);
      end if;
   end Read_Logical;

   function Blank_Slices (S : State; Slices : Slice_List) return Boolean is
     (for all Slice of Slices =>
        Slice = None or else S.Slice_Zone (Slice) = None
        or else S.Zones (S.Slice_Zone (Slice)).Blank);

   procedure Touch
     (S : in out State; Slice : Slice_Id; Offset : Natural; Where : Place)
   is
      J     : Job_Record renames S.Job;
      Block : Natural;
      Stripe : Natural;
   begin
      if not J.Active or else J.Kind = Resync_Job then
         return;
      end if;
      if J.Kind /= Build_Job then
         if Where.Zone = J.Zone and then Where.Stripe >= J.Saved then
            J.Copied := Natural'Min (J.Copied, Where.Stripe);
         end if;
         return;
      end if;
      for Position in Column loop
         if J.Slices (Position) = Slice then
            Block := Offset + Position * S.Piece_Blocks;
            Stripe := Block / Layout.Data_Columns
              (S.Zones (J.Zone).Kind, S.Zones (J.Zone).Width);
            if Stripe >= J.Saved then
               J.Copied := Natural'Min (J.Copied, Stripe);
            end if;
         end if;
      end loop;
   end Touch;

   --  The block of a stripe in Area.Source that is in a column.
   procedure Take_Column
     (Z : Zone; Number : Natural; Col : Column; Item : out Block) is
   begin
      if Col = Layout.P_Column (Z.Kind, Z.Width, Number) then
         Item := Area.Source.P;
      elsif Z.Kind = Raid6 and then Col = Layout.Q_Column (Z.Width, Number)
      then
         Item := Area.Source.Q;
      else
         for I in 0 .. Layout.Data_Columns (Z.Kind, Z.Width) - 1 loop
            if Layout.Data_Column (Z.Kind, Z.Width, Number, I) = Col then
               Item := Area.Source.Data (I);
            end if;
         end loop;
      end if;
   end Take_Column;

   --  Fixed: something was written.
   procedure Resync_Stripe
     (S : State; Id : Zone_Id; Number : Natural; Fixed : out Boolean;
      Ok : in out Boolean)
   is
      No_Data : constant Parity.Flag_List := (others => False);
      Matches : Boolean;
   begin
      Fixed := False;
      --  Without a block nothing tells which of the others is right.
      if Lost_At (Members_At (S, Id, Number), S.Zones (Id).Width) = 0 then
         Read_Stripe (S, Id, Number, Area.Source, Matches, Ok);
         if Ok and then not Matches then
            Write_Stripe (S, Id, Number, Area.Source, No_Data, Ok);
            Fixed := True;
         end if;
      end if;
   end Resync_Stripe;

   procedure Make_Right
     (S : State; Id : Zone_Id; Number : Natural; Ok : in out Boolean)
   is
      Fixed : Boolean;
   begin
      if S.Zones (Id).Stale
        and then not (S.Job.Active and then S.Job.Kind = Resync_Job
                      and then S.Job.Zone = Id
                      and then Number < S.Job.Copied)
      then
         Resync_Stripe (S, Id, Number, Fixed, Ok);
         if Fixed then
            IO.Flush (Ok);
         end if;
      end if;
   end Make_Right;

   --  Look at no more of the map than this at once.
   Most_Seen : constant := 16 * Map.Sector_Stripes;

   procedure Advance_Resync
     (S : in out State; Count : Positive; Ok : in out Boolean)
   is
      J       : Job_Record renames S.Job;
      Limit   : constant Natural :=
        Natural'Min (S.Piece_Blocks, J.Copied + Most_Seen);
      Number  : Natural := J.Copied;
      Fixed   : Boolean;
   begin
      for Done in 1 .. Count loop
         Map.Next_Written (S, J.Zone, Number, Limit, Number, Ok);
         exit when Number = Limit or else not Ok;
         Resync_Stripe (S, J.Zone, Number, Fixed, Ok);
         exit when not Ok;
         Number := Number + 1;
      end loop;
      if Ok then
         J.Copied := Number;
      end if;
   end Advance_Resync;

   procedure Advance_Piece
     (S : in out State; Count : Positive; Ok : in out Boolean)
   is
      J       : Job_Record renames S.Job;
      Z       : Zone renames S.Zones (J.Zone);
      Target  : constant Member := (J.To, J.Piece, False, None);
      Limit   : constant Natural :=
        Natural'Min (S.Piece_Blocks, J.Copied + Most_Seen);
      Number  : Natural := J.Copied;
      Held    : array (0 .. Most_Copied - 1) of Natural;
      Total   : Natural := 0;
      Matches : Boolean;
   begin
      while Total < Count loop
         Map.Next_Written (S, J.Zone, Number, Limit, Number, Ok);
         exit when Number = Limit or else not Ok;
         Held (Total) := Number;
         Total := Total + 1;
         Number := Number + 1;
      end loop;
      for N in 0 .. Total - 1 loop
         exit when not Ok;
         if J.Kind = Move_Job then
            IO.Start_Read
              (Z.Members (J.Col).Disk,
               Block_Offset (S, Z.Members (J.Col), Held (N)),
               Area.Pool (N), Ok);
         else
            Read_Stripe (S, J.Zone, Held (N), Area.Source, Matches, Ok);
            Take_Column (Z, Held (N), J.Col, Area.Pool (N));
         end if;
      end loop;
      IO.Wait (Ok);
      if not Ok then
         return;
      end if;
      for N in 0 .. Total - 1 loop
         declare
            Bytes : Block_As_Bytes with Import, Address => Area.Pool (N)'Address;
         begin
            IO.Start_Write
              (J.To, Block_Offset (S, Target, Held (N)), Bytes, Ok);
         end;
      end loop;
      IO.Wait (Ok);
      if Ok then
         J.Copied := Number;
      end if;
   end Advance_Piece;

   procedure Advance_Build
     (S : in out State; Count : Positive; Ok : in out Boolean)
   is
      J          : Job_Record renames S.Job;
      Z          : Zone renames S.Zones (J.Zone);
      Data       : constant Positive := Layout.Data_Columns (Z.Kind, Z.Width);
      Number     : Natural := J.Copied;
      Done       : Natural := 0;
      Index      : Natural;
      Slice      : Any_Slice;
      Where      : Place;
      Written    : Boolean;
      Any        : Boolean;
      Everything : constant Parity.Flag_List := (others => True);
   begin
      for Seen in 1 .. Map.Sector_Stripes loop
         exit when Number = S.Piece_Blocks or else Done = Count;
         Any := False;
         for I in 0 .. Data - 1 loop
            Index := Number * Data + I;
            Slice := J.Slices (Index / S.Piece_Blocks);
            if Slice /= None and then S.Slice_Zone (Slice) /= None
              and then not Any
            then
               Where := Locate (S, Slice, Index mod S.Piece_Blocks);
               Map.Get (S, Where.Zone, Where.Stripe, Written, Ok);
               Any := Written;
            end if;
         end loop;
         Map.Get (S, J.Zone, Number, Written, Ok);
         --  Written but without data: a copy before a power loss, which also
         --  took the data that it came from.
         if Any or else Written then
            for I in 0 .. Data - 1 loop
               Index := Number * Data + I;
               Slice := J.Slices (Index / S.Piece_Blocks);
               if Slice = None or else S.Slice_Zone (Slice) = None then
                  Area.Output.Data (I) := (others => 0);
               else
                  Read_Logical (S, Slice, Index mod S.Piece_Blocks,
                                Area.Output.Data (I), Ok);
               end if;
            end loop;
            exit when not Ok;
            Parity.Compute
              (Area.Output.Data, Data, Area.Output.P, Area.Output.Q);
            Write_Columns
              (S, Z.Kind, Z.Width, Z.Members, Number, Area.Output, Everything,
               Ok);
            if Ok and then not Written then
               Map.Mark (S, J.Zone, Number, Ok);
            end if;
            Done := Done + 1;
         end if;
         exit when not Ok;
         Number := Number + 1;
      end loop;
      if Ok then
         J.Copied := Number;
      end if;
   end Advance_Build;

   procedure Advance
     (S : in out State; Count : Positive; Ok : in out Boolean) is
   begin
      case S.Job.Kind is
         when Resync_Job =>
            Advance_Resync (S, Count, Ok);
         when Rebuild_Job | Move_Job =>
            Advance_Piece (S, Count, Ok);
         when Build_Job =>
            Advance_Build (S, Count, Ok);
      end case;
   end Advance;

   procedure Repair
     (S : State; Disk : Slot; Offset : Disk_Offset;
      Fixed, Useless : out Boolean)
   is
      Base    : constant Disk_Offset :=
        Block_Offset (S, (Disk, 0, False, None), 0);
      Number  : Disk_Offset;
      Piece   : Disk_Offset;
      Stripe  : Natural;
      Id      : Any_Zone;
      Matches : Boolean;
      Start   : Disk_Offset;
      Ok      : Boolean := True;
   begin
      Fixed := False;
      Useless := False;
      if Offset < Base then
         return;
      end if;
      Number := (Offset - Base) / Block_Bytes;
      Start := Base + Number * Block_Bytes;
      Piece := Number / Disk_Offset (S.Piece_Blocks);
      Stripe := Natural (Number mod Disk_Offset (S.Piece_Blocks));
      if Piece >= Disk_Offset (S.Pieces) then
         return;
      end if;
      Id := S.Owner (Disk, Piece_Id (Piece));
      if Id = None and then Copying (S, S.Job.Zone) and then S.Job.To = Disk
        and then S.Job.Piece = Piece_Id (Piece)
      then
         Id := S.Job.Zone;
      end if;
      if Id = None then
         return;
      end if;
      Avoid := Disk;
      Useless := Lost_At (Members_At (S, Id, Stripe), S.Zones (Id).Width)
        > Layout.Parities (S.Zones (Id).Kind);
      if not Useless then
         Read_Stripe (S, Id, Stripe, Area.Source, Matches, Ok);
      end if;
      Avoid := None;
      if Useless or else not Ok then
         return;
      end if;
      for C in 0 .. S.Zones (Id).Width - 1 loop
         if Member_At (S, Id, C, Stripe).Disk = Disk
           and then not Member_At (S, Id, C, Stripe).Lost
         then
            Take_Column (S.Zones (Id), Stripe, C, Area.Transfer);
            IO.Write_Block (Disk, Start, Area.Transfer, Ok);
            IO.Read_Block (Disk, Start, Area.Transfer, Ok);
            Fixed := Ok;
         end if;
      end loop;
   end Repair;

end Raid.Data;
