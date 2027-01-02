--  What the C layer calls. The array lives here.
with C_Types; use C_Types;
with Raid;
with System;

package Flexraid_Core is

   --  All the memory of the core is allocated by Start and freed by Finish.
   --  Nothing else may be called outside of that.
   procedure Start
     with Export, Convention => C, External_Name => "flex_core_start";
   procedure Finish
     with Export, Convention => C, External_Name => "flex_core_finish";

   --  Returns Raid.Assembly.Outcome.
   function Assemble (Count : int) return int
     with Export, Convention => C, External_Name => "flex_core_assemble";
   function Missing return int
     with Export, Convention => C, External_Name => "flex_core_missing";
   function Size return Raid.Disk_Offset
     with Export, Convention => C, External_Name => "flex_core_size";
   procedure Name (Text : System.Address; Length : int)
     with Export, Convention => C, External_Name => "flex_core_name";

   --  Finish the writes that a power loss interrupted. Call once, before any
   --  write. Like the functions below, returns an errno value.
   function Recover return int
     with Export, Convention => C, External_Name => "flex_core_recover";

   function Read
     (Offset : Raid.Disk_Offset; Data : System.Address; Length : int)
      return int
     with Export, Convention => C, External_Name => "flex_core_read";

   --  How many writes Write_Batch takes at once.
   function Batch_Limit return int
     with Export, Convention => C, External_Name => "flex_core_batch_limit";

   --  List points to Count requests, struct flex_request in C. After a
   --  failure nothing more is written until the array is attached again: the
   --  marks of unfinished writes must stay on the disks.
   function Write_Batch (List : System.Address; Count : int) return int
     with Export, Convention => C, External_Name => "flex_core_write_batch";

   --  Return only when what was written would survive a power loss.
   function Flush return int
     with Export, Convention => C, External_Name => "flex_core_flush";

   --  No write is in progress: remove the marks of unfinished writes.
   function Clean return int
     with Export, Convention => C, External_Name => "flex_core_clean";

end Flexraid_Core;
