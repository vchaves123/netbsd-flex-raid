package body Raid5ee.Layout
  with SPARK_Mode
is

   function Locate (Chunk : Zone_Chunk; Width : Zone_Width) return Position
   is
      Data_Columns : constant Integer := Integer (Width) - 2;
      Stripe : constant Zone_Stripe :=
        Zone_Stripe (Integer (Chunk) / Data_Columns);
      Index  : constant Integer := Integer (Chunk) mod Data_Columns;
      Spare  : constant Integer := Integer (Spare_Column (Stripe, Width));
   begin
      if Spare = 0 then
         --  Spare is first and parity is last: data fills the middle.
         return (Stripe, Column (Index + 1));
      elsif Index < Spare - 1 then
         return (Stripe, Column (Index));
      else
         --  Skip the parity and spare columns.
         return (Stripe, Column (Index + 2));
      end if;
   end Locate;

end Raid5ee.Layout;
