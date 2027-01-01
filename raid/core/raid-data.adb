with Raid.IO;
with Raid.Metadata;

package body Raid.Data is
   use Raid.Tables;

   Meta   : Meta_Buffer;
   Length : Natural;
   Zero   : constant Block := (others => 0);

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

end Raid.Data;
