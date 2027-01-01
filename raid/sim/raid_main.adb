--  Flexible RAID simulator: an array made of ordinary files.
with Ada.Command_Line;  use Ada.Command_Line;
with Ada.Strings.Fixed; use Ada.Strings.Fixed;
with Ada.Text_IO;       use Ada.Text_IO;
with Commands;
with Options;

procedure Raid_Main is
begin
   if Argument_Count = 0 or else Index (Argument (1), "-") = 1 then
      Put_Line (Standard_Error, Commands.Help);
      Set_Exit_Status (2);
      return;
   end if;
   for I in 1 .. Argument_Count loop
      Options.Command_Line.Append (Argument (I));
   end loop;
   Set_Exit_Status (Exit_Status (Commands.Execute));
end Raid_Main;
