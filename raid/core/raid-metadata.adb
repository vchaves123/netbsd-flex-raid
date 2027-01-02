with Raid.Layout;

package body Raid.Metadata is
   use Raid.Tables;

   Magic : constant U64 := 16#35_58_45_4C_46_44_49_52#;

   --  Label: magic, length, disk identity, checksum of the tables, and
   --  checksum of the label itself.
   Length_At     : constant := 8;
   Uid_At        : constant := 16;
   Body_Sum_At   : constant := 24;
   Label_Sum_At  : constant := 32;
   Body_At       : constant := 40;

   function Checksum
     (Buffer : Meta_Buffer; First, Last : Natural) return U64
   is
      Sum : U64 := 16#CBF2_9CE4_8422_2325#;
   begin
      for I in First .. Last loop
         Sum := (Sum xor U64 (Buffer (I))) * 16#100_0000_01B3#;
      end loop;
      return Sum;
   end Checksum;

   procedure Store
     (Buffer : in out Meta_Buffer; At_Byte : Natural; Bytes : Positive;
      Value  : U64)
   is
      Rest : U64 := Value;
   begin
      for I in 0 .. Bytes - 1 loop
         Buffer (At_Byte + I) := Byte (Rest mod 256);
         Rest := Rest / 256;
      end loop;
   end Store;

   function Fetch
     (Buffer : Meta_Buffer; At_Byte : Natural; Bytes : Positive) return U64
   is
      Value : U64 := 0;
   begin
      for I in reverse 0 .. Bytes - 1 loop
         Value := Value * 256 + U64 (Buffer (At_Byte + I));
      end loop;
      return Value;
   end Fetch;

   procedure Encode
     (S : State; Buffer : in out Meta_Buffer; Length : out Natural)
   is
      Pos : Natural := Body_At;

      procedure Put (Bytes : Positive; Value : U64) is
      begin
         Store (Buffer, Pos, Bytes, Value);
         Pos := Pos + Bytes;
      end Put;

      --  Values that may be None are stored plus one.
      procedure Put_Int (Value : Integer) is
      begin
         Put (4, U64 (Value + 1));
      end Put_Int;

      procedure Put_Flag (Value : Boolean) is
      begin
         Put (1, (if Value then 1 else 0));
      end Put_Flag;

      procedure Put_Settings (Item : Settings) is
      begin
         Put (1, U64 (Raid_Kind'Pos (Item.Kind)));
         Put_Int (Item.Width);
         Put_Int (Item.Spares);
         Put_Int (Item.Cap);
         Put_Int (Item.Slices);
      end Put_Settings;

   begin
      Put (8, S.Array_Id);
      Put (8, S.Generation);
      Put_Int (S.Name_Last);
      for I in S.Name'Range loop
         Put (1, U64 (Character'Pos (S.Name (I))));
      end loop;
      Put_Int (S.Piece_Blocks);
      Put_Int (S.Journal_Blocks);
      Put_Flag (S.Journaled);
      Put_Int (S.Pieces);
      Put_Int (S.Slack);
      Put_Settings (S.Current);
      Put_Flag (S.Reorganizing);
      Put_Settings (S.Target);
      Put_Flag (S.Rebalance);
      Put_Int (S.Swap_From);
      Put_Int (S.Swap_To);
      Put_Int (S.Steps_Done);
      Put_Flag (S.Job.Active);
      if S.Job.Active then
         Put (1, U64 (Job_Kind'Pos (S.Job.Kind)));
         Put_Int (S.Job.Zone);
         Put_Int (S.Job.Col);
         Put_Int (S.Job.To);
         Put_Int (S.Job.Piece);
         Put_Int (S.Job.Saved);
         for Slice of S.Job.Slices loop
            Put_Int (Slice);
         end loop;
      end if;
      for D in Slot loop
         Put (1, U64 (Disk_State'Pos (S.Disks (D).State)));
         Put_Flag (S.Disks (D).Leaving);
         Put (8, S.Disks (D).Uid);
      end loop;
      Put_Int (S.Zone_Limit);
      for Id in 0 .. S.Zone_Limit - 1 loop
         Put_Flag (S.Zones (Id).In_Use);
         if S.Zones (Id).In_Use then
            Put_Flag (S.Zones (Id).Dirty);
            Put_Flag (S.Zones (Id).Blank);
            Put_Flag (S.Zones (Id).Stale);
            Put (1, U64 (Raid_Kind'Pos (S.Zones (Id).Kind)));
            Put (1, U64 (S.Zones (Id).Width));
            for C in 0 .. S.Zones (Id).Width - 1 loop
               Put (1, U64 (S.Zones (Id).Members (C).Disk + 1));
               Put (2, U64 (S.Zones (Id).Members (C).Piece));
               Put_Flag (S.Zones (Id).Members (C).Lost);
               Put (1, U64 (S.Zones (Id).Members (C).Origin + 1));
               Put (3, U64 (S.Zones (Id).Slices (C) + 1));
            end loop;
         end if;
      end loop;
      Length := Pos;
      Store (Buffer, 0, 8, Magic);
      Store (Buffer, Length_At, 8, U64 (Length));
      Store (Buffer, Body_Sum_At, 8, Checksum (Buffer, Body_At, Length - 1));
      Set_Disk (Buffer, 0);
   end Encode;

   procedure Set_Disk (Buffer : in out Meta_Buffer; Uid : U64) is
   begin
      Store (Buffer, Uid_At, 8, Uid);
      Store (Buffer, Label_Sum_At, 8, Checksum (Buffer, 0, Label_Sum_At - 1));
   end Set_Disk;

   procedure Decode
     (Buffer : Meta_Buffer;
      S      : in out State;
      Uid    : out U64;
      Ok     : out Boolean)
   is
      Pos    : Natural := Body_At;
      Length : U64;

      function Get (Bytes : Positive) return U64 is
         Value : U64 := 0;
      begin
         if Pos + Bytes <= Meta_Bytes then
            Value := Fetch (Buffer, Pos, Bytes);
            Pos := Pos + Bytes;
         else
            Ok := False;
         end if;
         return Value;
      end Get;

      --  Read a number and check its range before converting it, so that bad
      --  metadata never reaches a run-time check.
      function Number
        (Bytes : Positive; Low, High : Integer; Bias : Integer := 0)
         return Integer
      is
         Raw : constant U64 := Get (Bytes);
      begin
         if Raw > U64 (High + Bias) or else Raw < U64 (Low + Bias) then
            Ok := False;
            return Low;
         end if;
         return Integer (Raw) - Bias;
      end Number;

      function Flag return Boolean is (Number (1, 0, 1) = 1);

      function Kind return Raid_Kind is
        (Raid_Kind'Val (Number (1, 0, 2)));

      procedure Get_Settings (Item : out Settings) is
      begin
         Item.Kind := Kind;
         Item.Width := Number (4, 2, Max_Disks, 1);
         Item.Spares := Number (4, 0, Max_Disks, 1);
         Item.Cap := Number (4, 2, Max_Disks, 1);
         Item.Slices := Number (4, 0, Max_Slices, 1);
         if Item.Width < Layout.Min_Width (Item.Kind) then
            Ok := False;
         end if;
      end Get_Settings;

      Limit : Natural;
   begin
      Uid := 0;
      Ok := Fetch (Buffer, 0, 8) = Magic
        and then Fetch (Buffer, Label_Sum_At, 8)
                 = Checksum (Buffer, 0, Label_Sum_At - 1);
      if not Ok then
         return;
      end if;
      Length := Fetch (Buffer, Length_At, 8);
      Ok := Length > Body_At and then Length <= Meta_Bytes;
      if not Ok then
         return;
      end if;
      Ok := Fetch (Buffer, Body_Sum_At, 8)
        = Checksum (Buffer, Body_At, Integer (Length) - 1);
      if not Ok then
         return;
      end if;
      Uid := Fetch (Buffer, Uid_At, 8);

      Clear (S);
      S.Array_Id := Get (8);
      S.Generation := Get (8);
      S.Name_Last := Number (4, 0, 32, 1);
      for I in S.Name'Range loop
         S.Name (I) := Character'Val (Number (1, 0, 255));
      end loop;
      S.Piece_Blocks := Number (4, 1, Max_Piece_Blocks, 1);
      S.Journal_Blocks := Number (4, 0, 2 ** 20, 1);
      S.Journaled := Flag;
      S.Pieces := Number (4, 0, Max_Pieces, 1);
      S.Slack := Number (4, 0, Max_Pieces, 1);
      Get_Settings (S.Current);
      S.Reorganizing := Flag;
      Get_Settings (S.Target);
      S.Rebalance := Flag;
      S.Swap_From := Number (4, None, Slot'Last, 1);
      S.Swap_To := Number (4, None, Slot'Last, 1);
      S.Steps_Done := Number (4, 0, 2 ** 30, 1);
      S.Job.Active := Flag;
      if S.Job.Active then
         S.Job.Kind := Job_Kind'Val (Number (1, 0, 3));
         S.Job.Zone := Number (4, 0, Zone_Id'Last, 1);
         S.Job.Col := Number (4, 0, Column'Last, 1);
         S.Job.To := Number (4, 0, Slot'Last, 1);
         S.Job.Piece := Number (4, 0, Piece_Id'Last, 1);
         S.Job.Saved := Number (4, 0, S.Piece_Blocks, 1);
         S.Job.Copied := S.Job.Saved;
         for Slice of S.Job.Slices loop
            Slice := Number (4, None, Slice_Id'Last, 1);
         end loop;
      end if;
      for D in Slot loop
         S.Disks (D).State := Disk_State'Val (Number (1, 0, 2));
         S.Disks (D).Leaving := Flag;
         S.Disks (D).Uid := Get (8);
      end loop;
      Limit := Number (4, 0, Max_Zones, 1);
      for Id in 0 .. Limit - 1 loop
         exit when not Ok;
         S.Zones (Id).In_Use := Flag;
         if S.Zones (Id).In_Use then
            S.Zones (Id).Dirty := Flag;
            S.Zones (Id).Blank := Flag;
            S.Zones (Id).Stale := Flag;
            S.Zones (Id).Kind := Kind;
            S.Zones (Id).Width := Number (1, 2, Max_Disks);
            if S.Zones (Id).Width < Layout.Min_Width (S.Zones (Id).Kind) then
               Ok := False;
            end if;
            for C in 0 .. S.Zones (Id).Width - 1 loop
               S.Zones (Id).Members (C).Disk := Number (1, 0, Slot'Last, 1);
               S.Zones (Id).Members (C).Piece := Number (2, 0, Piece_Id'Last);
               S.Zones (Id).Members (C).Lost := Flag;
               S.Zones (Id).Members (C).Origin :=
                 Number (1, None, Slot'Last, 1);
               S.Zones (Id).Slices (C) := Number (3, None, Slice_Id'Last, 1);
            end loop;
         end if;
      end loop;
      if Ok then
         Derive (S, Ok);
      end if;
      if Ok and then S.Job.Active then
         Ok := S.Zones (S.Job.Zone).In_Use
           and then S.Job.Col < S.Zones (S.Job.Zone).Width
           and then (not Copying (S, S.Job.Zone)
                     or else S.Disks (S.Job.To).State = Working);
      end if;
   end Decode;

end Raid.Metadata;
