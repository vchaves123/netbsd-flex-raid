--  One procedure per command of the raid program.
package Commands is

   --  The user did not confirm.
   Cancelled : exception;
   Previewed : exception;

   --  Run the command in Options.Command_Line and report errors. Returns the exit
   --  status.
   function Execute return Natural;

   NL   : constant Character := ASCII.LF;
   Help : constant String :=
     "usage: raid command [arguments] [--dir DIRECTORY]" & NL
     & "  create NAME --type mirror|raid5|raid6 [--spares N]" & NL
     & "         [--max-width N] [--slack N] [--piece SIZE] [--size SIZE]" & NL
     & "         [--journal SIZE] [--yes] DISK..."
     & NL
     & "  status NAME" & NL
     & "  map NAME [--zone N] [--disks FIRST-LAST]" & NL
     & "  write NAME --all | --offset SIZE --length SIZE" & NL
     & "  check NAME [--parity]" & NL
     & "  attach NAME" & NL
     & "  detach NAME" & NL
     & "  rate NAME [--min MB/S] [--max MB/S]" & NL
     & "  serve NAME [--major N] [--sync] [--cuts DIR [--cut-every N]]" & NL
     & "  stop NAME" & NL
     & "  fail NAME DISK" & NL
     & "  replace NAME OLD-DISK NEW-DISK [--yes]" & NL
     & "  resume NAME" & NL
     & "  add NAME [--spares N] [--yes] DISK..." & NL
     & "  remove NAME [--yes] DISK..." & NL
     & "  convert NAME --type mirror|raid5|raid6 [--yes]" & NL
     & "  set NAME [--spares N] [--max-width N] [--yes]" & NL
     & "  resize NAME --size SIZE [--yes]" & NL
     & "  wipe DISK [--yes]" & NL
     & "DISK is a file in DIRECTORY, a whole disk such as sd1, or a disk number"
     & NL & "shown by status." & NL
     & "add, remove, convert, set and resize take --preview, to show the result and"
     & NL & "the exact new size without changing anything." & NL
     & "Commands that move data also take --steps N, to stop early." & NL
     & "These and write take --crash-after N, to simulate a power loss during"
     & NL & "write number N. Continue with resume." & NL
     & "attach gives an array of whole disks to the kernel module, which makes it"
     & NL & "a disk, flex0, also called /dev/flex-NAME. All commands but check,"
     & NL & "write, wipe and resume work while it is in use. rate sets the speed of the background"
     & NL & "work on each disk: the minimum even when the array is busy (10), and the"
     & NL & "maximum (0: no limit)." & NL
     & "serve makes the array a disk, /dev/flex-NAME. It needs root and the pud"
     & NL & "module. With --cuts it also saves copies of the disks as a power loss"
     & NL & "would leave them, about every N writes. Other commands for the array then run in the server.";

end Commands;
