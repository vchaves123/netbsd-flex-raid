--  Output of the status and map commands, and shared report lines.
with Raid;        use Raid;
with Raid.Tables;

package Show is
   procedure Line (Label, Value : String);
   function Kind_Image (Kind : Raid_Kind) return String;
   function Width_Image (Kind : Raid_Kind; Width : Zone_Width) return String;
   function Slice_Bytes (S : Raid.Tables.State) return Disk_Offset;

   --  Attached: In_Module loaded it.
   procedure Status (S : Raid.Tables.State; Attached : Boolean := False);
   procedure Map (S : Raid.Tables.State; First, Last : Slot);
   procedure Zone_Map
     (S : Raid.Tables.State; Id : Natural; First, Last : Slot);
end Show;
