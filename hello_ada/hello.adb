with System;

package body Hello is

   --  Implemented in hello_glue.c; expects a NUL-terminated string.
   procedure Kernel_Log (Message : System.Address)
     with Import, Convention => C, External_Name => "hello_glue_log";

   Loaded_Message   : constant String := "hello from Ada" & ASCII.NUL;
   Unloaded_Message : constant String := "goodbye from Ada" & ASCII.NUL;

   function Init return Integer is
   begin
      Kernel_Log (Loaded_Message'Address);
      return 0;
   end Init;

   procedure Fini is
   begin
      Kernel_Log (Unloaded_Message'Address);
   end Fini;

end Hello;
