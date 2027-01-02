with Ada.Strings.Fixed;     use Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;           use Ada.Text_IO;
with Options;               use Options;
with In_Module;
with Raid.Engine;
with Raid.Layout;
with Store;

package body Show is
   use Raid.Tables;

   procedure Line (Label, Value : String) is
   begin
      Put_Line (Head (Label & ":", 13) & Value);
   end Line;

   function Kind_Image (Kind : Raid_Kind) return String is
     (case Kind is
         when Mirror => "mirror",
         when Raid5  => "RAID 5",
         when Raid6  => "RAID 6");

   function Width_Image (Kind : Raid_Kind; Width : Zone_Width) return String
   is
     (Image (Width)
      & (if Kind = Mirror then " (2 copies)"
         else " (" & Image (Raid.Layout.Data_Columns (Kind, Width)) & "+"
              & Image (Raid.Layout.Parities (Kind)) & ")"));

   function Slice_Bytes (S : State) return Disk_Offset is
     (Disk_Offset (S.Piece_Blocks) * Block_Bytes);

   procedure Status (S : State; Attached : Boolean := False) is
      Now  : constant Integer := Protection (S);
      Lost : Natural := 0;
      Todo : Raid.Engine.Summary;

      function Percent return String is
        (" " & Image (S.Steps_Done * 100
                      / Integer'Max (1, S.Steps_Done
                                        + Raid.Engine.Steps (Todo)))
         & "%");
   begin
      Raid.Engine.Plan (S, Todo);
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use then
            Lost := Lost + Lost_Count (S.Zones (Id));
         end if;
      end loop;
      Line ("Array", S.Name (1 .. S.Name_Last));
      Line ("Type", Kind_Image (S.Current.Kind));
      Line ("Width", Width_Image (S.Current.Kind, S.Current.Width));
      Line ("Spares", Image (S.Current.Spares));
      Line ("State",
            (if Now < 0 or else (Attached and then In_Module.Is_Broken)
             then "FAILED"
             elsif Todo.Rebuilds > 0 then "REBUILDING" & Percent
             elsif Lost > 0 then "DEGRADED"
             elsif S.Reorganizing then "REORGANIZING" & Percent
             elsif S.Swap_From /= None or else S.Rebalance then
                "REPLACING" & Percent
             elsif (for some Z of S.Zones => Z.In_Use and then Z.Stale) then
                "CHECKING"
             else "ok"));
      Line ("Protection",
            (if Now < 0 then "data was lost"
             else "survives " & Image (Now) & " more failure"
                  & (if Now = 1 then "" else "s") & " now"));
      Line ("Capacity",
            Size_Image (Disk_Offset (S.Current.Slices) * Slice_Bytes (S)));
      if Store.Serving then
         Line ("Device", "/dev/flex-" & S.Name (1 .. S.Name_Last)
               & (if Store.Device_In_Use then ", in use" else ""));
      elsif Attached then
         Line ("Device", "/dev/flex-" & S.Name (1 .. S.Name_Last)
               & " = flex0"
               & (if In_Module.Is_Open then ", in use" else ""));
      end if;
      New_Line;
      Put_Line ("DISK  STATE     PIECES  PATH");
      for D in Slot loop
         if S.Disks (D).State /= Unused then
            Put_Line
              (Head (Image (D), 6)
               & Head ((if Store.Missing (D) then "MISSING"
                        elsif S.Disks (D).State = Failed then "FAILED"
                        elsif S.Disks (D).Leaving then "leaving"
                        elsif D = S.Swap_To then "joining"
                        else "ok"), 10)
               & Head (Image (S.Load (D)), 8)
               & To_String (Store.Paths (D)));
         end if;
      end loop;
   end Status;

   --  A table cell. Every row stays on one line.
   function Cell (Text : String; Width : Positive) return String is
     (Head (Text, Integer'Max (Width, Text'Length + 1)));

   procedure Put_Row (Text : Unbounded_String) is
   begin
      Put_Line (Trim (To_String (Text), Ada.Strings.Right));
   end Put_Row;

   procedure Put_Disk_Header
     (S : State; First, Last : Slot; Width : Positive)
   is
      Row : Unbounded_String := To_Unbounded_String (Cell ("", 6));
   begin
      for D in First .. Last loop
         if S.Disks (D).State /= Unused then
            Append (Row, Cell ("d" & Image (D), Width));
         end if;
      end loop;
      Put_Row (Row);
   end Put_Disk_Header;

   procedure Map (S : State; First, Last : Slot) is
      Disks : constant Natural := Disk_Count (S);
      --  Share of the spare space on each disk, rounded up.
      Share : constant Natural :=
        (if Disks = 0 then 0
         else (S.Current.Spares * (S.Pieces - S.Slack) + Disks - 1) / Disks);

      type Labels is array (Slot, Piece_Id) of String (1 .. 2);
      Free  : Labels := (others => (others => "--"));
      Row   : Unbounded_String;

      function Rebuilt (D : Slot; P : Piece_Id) return Boolean is
         Z : Zone renames S.Zones (S.Owner (D, P));
      begin
         return (for some C in 0 .. Z.Width - 1 =>
                   Z.Members (C).Disk = D and then not Z.Members (C).Lost
                   and then Z.Members (C).Piece = P
                   and then Z.Members (C).Origin /= None);
      end Rebuilt;
   begin
      --  Free pieces have no fixed use. Show the last ones as slack and the
      --  ones before them as spare.
      for D in First .. Last loop
         declare
            Seen : Natural := 0;
         begin
            for P in reverse 0 .. S.Pieces - 1 loop
               if S.Owner (D, P) = None then
                  if Seen < S.Slack then
                     Free (D, P) := "sl";
                  elsif Seen < S.Slack + Share then
                     Free (D, P) := "sp";
                  end if;
                  Seen := Seen + 1;
               end if;
            end loop;
         end;
      end loop;
      Put_Disk_Header (S, First, Last, 6);
      for P in 0 .. S.Pieces - 1 loop
         Row := To_Unbounded_String (Cell ("p" & Image (P), 6));
         for D in First .. Last loop
            if S.Disks (D).State = Failed then
               Append (Row, Cell ("XX", 6));
            elsif S.Disks (D).State = Working then
               Append
                 (Row, Cell
                    ((if S.Owner (D, P) = None then Free (D, P)
                      else "Z" & Image (S.Owner (D, P))
                           & (if Rebuilt (D, P) then "*" else "")), 6));
            end if;
         end loop;
         Put_Row (Row);
      end loop;
   end Map;

   procedure Zone_Map (S : State; Id : Natural; First, Last : Slot) is
   begin
      if Id not in Zone_Id or else not S.Zones (Id).In_Use then
         raise Store.Refused with "there is no zone " & Image (Id);
      end if;
      Put_Disk_Header (S, First, Last, 6);
      declare
         Z    : Zone renames S.Zones (Id);
         Data : constant Positive :=
           Raid.Layout.Data_Columns (Z.Kind, Z.Width);
         Row  : Unbounded_String;

         function Content (Col : Column; Stripe : Natural) return String is
         begin
            if Z.Kind = Mirror then
               return "D" & Image (Stripe);
            elsif Col = Raid.Layout.P_Column (Z.Kind, Z.Width, Stripe) then
               return "P" & Image (Stripe);
            end if;
            for I in 0 .. Data - 1 loop
               if Raid.Layout.Data_Column (Z.Kind, Z.Width, Stripe, I) = Col
               then
                  return "D" & Image (Stripe * Data + I);
               end if;
            end loop;
            return "Q" & Image (Stripe);
         end Content;

      begin
         for Stripe in 0 .. S.Piece_Blocks - 1 loop
            Row := To_Unbounded_String (Cell ("s" & Image (Stripe), 6));
            for D in First .. Last loop
               if S.Disks (D).State /= Unused then
                  declare
                     Text : Unbounded_String := To_Unbounded_String
                       (if S.Disks (D).State = Failed then "XX" else "--");
                  begin
                     for C in 0 .. Z.Width - 1 loop
                        if Z.Members (C).Disk = D
                          and then not Z.Members (C).Lost
                        then
                           Text := To_Unbounded_String (Content (C, Stripe));
                        end if;
                     end loop;
                     Append (Row, Cell (To_String (Text), 6));
                  end;
               end if;
            end loop;
            Put_Row (Row);
         end loop;
      end;
   end Zone_Map;

end Show;
