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

   --  Bytes of a stripe, when stripes start at multiples of it everywhere in
   --  the volume. Otherwise those of a block.
   function Alignment return int
     with Export, Convention => C, External_Name => "flex_core_alignment";

   --  Finish the writes that a power loss interrupted. Call once, before any
   --  request. Like the functions below, returns an errno value. Disks may
   --  leave the array in any of them: see flex_retire in the glue.
   function Recover return int
     with Export, Convention => C, External_Name => "flex_core_recover";

   function Read
     (Offset : Raid.Disk_Offset; Data : System.Address; Length : int)
      return int
     with Export, Convention => C, External_Name => "flex_core_read";

   --  How many writes Write_Batch takes at once.
   function Batch_Limit return int
     with Export, Convention => C, External_Name => "flex_core_batch_limit";

   --  List points to Count requests, struct flex_request in C. Once too many
   --  disks failed nothing more is written until the array is attached again:
   --  the marks of unfinished writes must stay on the disks.
   function Write_Batch (List : System.Address; Count : int) return int
     with Export, Convention => C, External_Name => "flex_core_write_batch";

   --  Return only when what was written would survive a power loss.
   function Flush return int
     with Export, Convention => C, External_Name => "flex_core_flush";

   --  No write is in progress: record it, so that a power loss does no harm.
   function Clean return int
     with Export, Convention => C, External_Name => "flex_core_clean";

   --  One step of background work, of at most Count stripes that hold data.
   --  Returns 0 when there is none left, 1 when there is more, and 2 when it
   --  needs a new disk or data that cannot be read.
   function Work (Count : int) return int
     with Export, Convention => C, External_Name => "flex_core_work";

   --  The operator takes a disk out. EBUSY when data would be lost.
   function Fail (Disk : int) return int
     with Export, Convention => C, External_Name => "flex_core_fail";

   --  Smallest disk that can join.
   function Disk_Size return Raid.Disk_Offset
     with Export, Convention => C, External_Name => "flex_core_disk_size";

   --  The disk that will have number New_Slot takes the place of Old. Call
   --  Replace when it is there.
   function Plan_Replace (Old : int; New_Slot : access int) return int
     with Export, Convention => C, External_Name => "flex_core_plan_replace";
   function Replace (Old, New_Slot : int; Uid : Raid.U64) return int
     with Export, Convention => C, External_Name => "flex_core_replace";

   --  A new shape for the array: see Raid.Service.Prepare_Change. Request is
   --  struct flex_change in C. Each disk that joins is given to flex_bind.
   --  ENOSPC when the volume does not fit, or there is no room for the work.
   function Change (Request : System.Address) return int
     with Export, Convention => C, External_Name => "flex_core_change";

   --  The tables, as they are written to the disks. Data has room for
   --  Meta_Bytes. Returns the length.
   function Tables_Image (Data : System.Address) return int
     with Export, Convention => C, External_Name => "flex_core_tables";

end Flexraid_Core;
