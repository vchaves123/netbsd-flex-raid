--  One procedure per command of the raid program.
package Commands is

   --  The user did not confirm.
   Cancelled : exception;

   procedure Run (Name : String);

   NL   : constant Character := ASCII.LF;
   Help : constant String :=
     "usage: raid command [arguments] [--dir DIRECTORY]" & NL
     & "  create NAME --type mirror|raid5|raid6 [--spares N]" & NL
     & "         [--max-width N] [--slack N] [--piece SIZE] [--yes] DISK..."
     & NL
     & "  status NAME" & NL
     & "  map NAME [--zone N] [--disks FIRST-LAST]" & NL
     & "  write NAME --all | --offset SIZE --length SIZE" & NL
     & "  check NAME" & NL
     & "  wipe DISK [--yes]";

end Commands;
