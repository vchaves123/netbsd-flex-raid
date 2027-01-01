--  Flexible RAID simulator: an array made of ordinary files.
with Ada.Command_Line;      use Ada.Command_Line;
with Ada.Exceptions;
with Ada.Strings.Fixed;     use Ada.Strings.Fixed;
with Ada.Text_IO;           use Ada.Text_IO;
with Commands;
with Options;
with Store;

procedure Raid_Main is

   procedure Usage is
   begin
      Put_Line (Standard_Error, Commands.Help);
      Set_Exit_Status (2);
   end Usage;

   procedure Fail (Message : String) is
   begin
      Put_Line (Standard_Error, "raid: " & Message);
      Set_Exit_Status (Failure);
   end Fail;

begin
   if Argument_Count = 0 or else Index (Argument (1), "-") = 1 then
      Usage;
      return;
   end if;
   Commands.Run (Argument (1));
exception
   when E : Options.Usage_Error =>
      Fail (Ada.Exceptions.Exception_Message (E));
      Set_Exit_Status (2);
   when E : Store.Refused =>
      Fail (Ada.Exceptions.Exception_Message (E));
   when Commands.Cancelled =>
      Fail ("cancelled; nothing was changed");
end Raid_Main;
