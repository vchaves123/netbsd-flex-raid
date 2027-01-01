package body Range_Check is

   function Convert (Value : Integer) return Integer is
      Checked : constant Slot := Slot (Value);
   begin
      return Integer (Checked);
   end Convert;

end Range_Check;
