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

   --  Read one block of the volume. Returns an errno value.
   function Read (Number : Raid.Disk_Offset; Data : System.Address) return int
     with Export, Convention => C, External_Name => "flex_core_read";

end Flexraid_Core;
