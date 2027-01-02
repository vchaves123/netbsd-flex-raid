with Raid.IO;
with Raid.Memory; use Raid.Memory;

package body Raid.Map is
   use Raid.Tables;

   subtype Sector_As_Bytes is Byte_List (0 .. Sector_Bytes - 1);

   Pending_Count : Natural := 0;

   --  Requests to start before waiting for them.
   Most_Started : constant := 8;

   function Offset
     (S : State; Piece : Piece_Id; Number : Natural) return Disk_Offset
   is
     (Meta_Bytes
      + (Disk_Offset (Piece) * Disk_Offset (Piece_Sectors (S.Piece_Blocks))
         + Disk_Offset (Number)) * Sector_Bytes);

   function Bit (Stripe : Natural) return U64 is (2 ** (Stripe mod 64));
   function Word (Stripe : Natural) return Natural is
     (Stripe mod Sector_Stripes / 64);

   procedure Forget is
   begin
      for T of Area.Map_Tags loop
         T.Valid := False;
         T.Pending := False;
      end loop;
      Pending_Count := 0;
   end Forget;

   procedure Start_Put
     (S : State; Disk : Slot; Piece : Piece_Id; Number : Natural;
      Item : Sector; Ok : in out Boolean)
   is
      Bytes : Sector_As_Bytes with Import, Address => Item'Address;
   begin
      IO.Start_Write (Disk, Offset (S, Piece, Number), Bytes, Ok);
   end Start_Put;

   procedure Put
     (S : State; Disk : Slot; Piece : Piece_Id; Number : Natural;
      Item : Sector; Ok : in out Boolean) is
   begin
      Start_Put (S, Disk, Piece, Number, Item, Ok);
      IO.Wait (Ok);
   end Put;

   procedure Get_Sector
     (S : State; M : Member; Number : Natural; Item : out Sector;
      Ok : in out Boolean)
   is
      Bytes : Sector_As_Bytes with Import, Address => Item'Address;
   begin
      IO.Read_Bytes (M.Disk, Offset (S, M.Piece, Number), Bytes, Ok);
   end Get_Sector;

   --  Write to all disks of a zone, and to the piece that is being copied.
   procedure Start_All
     (S : State; Id : Zone_Id; Number : Natural; Item : Sector;
      Ok : in out Boolean)
   is
      Z : Zone renames S.Zones (Id);
   begin
      for C in 0 .. Z.Width - 1 loop
         if not Z.Members (C).Lost then
            Start_Put
              (S, Z.Members (C).Disk, Z.Members (C).Piece, Number, Item, Ok);
         end if;
      end loop;
      if Copying (S, Id) then
         Start_Put (S, S.Job.To, S.Job.Piece, Number, Item, Ok);
      end if;
   end Start_All;

   procedure Save (S : State; Ok : in out Boolean) is
      Started : Natural := 0;
   begin
      if Pending_Count = 0 then
         return;
      end if;
      IO.Flush (Ok);
      if not Ok then
         return;
      end if;
      for I in Area.Map_Tags'Range loop
         if Area.Map_Tags (I).Pending
           and then S.Zones (Area.Map_Tags (I).Zone).In_Use
         then
            Start_All
              (S, Area.Map_Tags (I).Zone, Area.Map_Tags (I).Number,
               Area.Map_Data (I), Ok);
            Started := Started + 1;
            if Started >= Most_Started then
               IO.Wait (Ok);
               Started := 0;
            end if;
         end if;
      end loop;
      IO.Wait (Ok);
      if Ok then
         for T of Area.Map_Tags loop
            T.Pending := False;
         end loop;
         Pending_Count := 0;
      end if;
   end Save;

   --  Bring a part of the map of a zone to memory.
   procedure Load
     (S : State; Id : Zone_Id; Number : Natural; Place : out Natural;
      Ok : in out Boolean)
   is
      Z : Zone renames S.Zones (Id);
   begin
      Place := (Id * 37 + Number) mod Cache_Size;
      declare
         T : Tag renames Area.Map_Tags (Place);
      begin
         if T.Valid and then T.Zone = Id and then T.Number = Number then
            return;
         end if;
         if T.Pending then
            Save (S, Ok);
         end if;
         if not Ok then
            return;
         end if;
         T.Valid := False;
         for C in 0 .. Z.Width - 1 loop
            if not Z.Members (C).Lost then
               Get_Sector
                 (S, Z.Members (C), Number, Area.Map_Data (Place), Ok);
               T := (Ok, False, Id, Number);
               return;
            end if;
         end loop;
         Ok := False;
      end;
   end Load;

   procedure Get
     (S : State; Id : Zone_Id; Stripe : Natural; Written : out Boolean;
      Ok : in out Boolean)
   is
      Place : Natural;
   begin
      Written := False;
      if not S.Zones (Id).Blank then
         Load (S, Id, Stripe / Sector_Stripes, Place, Ok);
         Written := Ok
           and then (Area.Map_Data (Place) (Word (Stripe)) and Bit (Stripe))
                    /= 0;
      end if;
   end Get;

   procedure Next_Written
     (S : State; Id : Zone_Id; From, Limit : Natural; Stripe : out Natural;
      Ok : in out Boolean)
   is
      Place : Natural;
   begin
      Stripe := (if S.Zones (Id).Blank then Limit else From);
      while Stripe < Limit loop
         Load (S, Id, Stripe / Sector_Stripes, Place, Ok);
         if not Ok then
            Stripe := Limit;
         elsif Area.Map_Data (Place) (Word (Stripe)) / Bit (Stripe) = 0 then
            --  Nothing in the rest of this word.
            Stripe := Integer'Min (Limit, (Stripe / 64 + 1) * 64);
         elsif (Area.Map_Data (Place) (Word (Stripe)) and Bit (Stripe)) = 0
         then
            Stripe := Stripe + 1;
         else
            return;
         end if;
      end loop;
   end Next_Written;

   procedure Mark
     (S : State; Id : Zone_Id; Stripe : Natural; Ok : in out Boolean)
   is
      Place : Natural;
   begin
      Load (S, Id, Stripe / Sector_Stripes, Place, Ok);
      if Ok then
         Area.Map_Data (Place) (Word (Stripe)) :=
           Area.Map_Data (Place) (Word (Stripe)) or Bit (Stripe);
         if not Area.Map_Tags (Place).Pending then
            Area.Map_Tags (Place).Pending := True;
            Pending_Count := Pending_Count + 1;
         end if;
      end if;
   end Mark;

   procedure Clear (S : State; Id : Zone_Id; Ok : in out Boolean) is
      Z       : Zone renames S.Zones (Id);
      Total   : constant Positive := Piece_Sectors (S.Piece_Blocks);
      Most    : constant := Block_Bytes / Sector_Bytes;
      Number  : Natural := 0;
      Count   : Natural;
   begin
      while Number < Total loop
         Count := Integer'Min (Most, Total - Number);
         declare
            Bytes : Byte_List (0 .. Count * Sector_Bytes - 1)
              with Import, Address => Area.Zero'Address;
         begin
            for C in 0 .. Z.Width - 1 loop
               if not Z.Members (C).Lost then
                  IO.Start_Write
                    (Z.Members (C).Disk,
                     Offset (S, Z.Members (C).Piece, Number), Bytes, Ok);
               end if;
            end loop;
         end;
         IO.Wait (Ok);
         Number := Number + Count;
      end loop;
   end Clear;

   procedure Copy
     (S : State; Id : Zone_Id; To : Slot; Piece : Piece_Id;
      Ok : in out Boolean)
   is
      Place : Natural;
   begin
      for Number in 0 .. Piece_Sectors (S.Piece_Blocks) - 1 loop
         Load (S, Id, Number, Place, Ok);
         if Ok then
            Put (S, To, Piece, Number, Area.Map_Data (Place), Ok);
         end if;
      end loop;
   end Copy;

   procedure Reconcile (S : State; Id : Zone_Id; Ok : in out Boolean) is
      Z       : Zone renames S.Zones (Id);
      First   : Boolean;
      Differ  : Boolean;
   begin
      if Z.Blank then
         return;
      end if;
      for Number in 0 .. Piece_Sectors (S.Piece_Blocks) - 1 loop
         First := True;
         Differ := False;
         for C in 0 .. Z.Width loop
            if (if C < Z.Width then not Z.Members (C).Lost
                else Copying (S, Id))
            then
               Get_Sector
                 (S, (if C < Z.Width then Z.Members (C)
                      else (S.Job.To, S.Job.Piece, False, None)),
                  Number, Area.Map_Single, Ok);
               if First then
                  Area.Map_Union := Area.Map_Single;
                  First := False;
               else
                  for W in Sector'Range loop
                     if Area.Map_Single (W) /= Area.Map_Union (W) then
                        Differ := True;
                        Area.Map_Union (W) :=
                          Area.Map_Union (W) or Area.Map_Single (W);
                     end if;
                  end loop;
               end if;
            end if;
         end loop;
         if Differ and then Ok then
            Start_All (S, Id, Number, Area.Map_Union, Ok);
            IO.Wait (Ok);
         end if;
      end loop;
      Forget;
   end Reconcile;

end Raid.Map;
