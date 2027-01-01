--  Exercises an Ada range check inside the kernel.
package Range_Check is
   pragma Preelaborate;

   type Slot is range 0 .. 7;

   --  Converts Value to Slot and returns it. A value outside 0 .. 7 fails
   --  the range check and reaches the last chance handler, which panics.
   function Convert (Value : Integer) return Integer
     with Export, Convention => C, External_Name => "range_ada_convert";

end Range_Check;
