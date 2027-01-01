--  Placement of data, parity and spare chunks inside one zone.
--
--  Example for four disks:
--
--     stripe 0   D0 D1 P  S
--     stripe 1   D2 P  S  D3
--     stripe 2   P  S  D4 D5
--     stripe 3   S  D6 D7 P
package Raid5ee.Layout
  with Pure, SPARK_Mode
is
   type Chunk_Role is (Data, Parity, Spare);

   type Position is record
      Stripe : Zone_Stripe;
      Col    : Column;
   end record;

   function In_Width (Col : Column; Width : Zone_Width) return Boolean is
     (Integer (Col) < Integer (Width));

   --  Stripes needed to hold one zone of data, rounded up.
   function Stripes (Width : Zone_Width) return Stripe_Count is
     (Stripe_Count
        ((Zone_Chunks + Integer (Width) - 3) / (Integer (Width) - 2)));

   function Spare_Column
     (Stripe : Zone_Stripe; Width : Zone_Width) return Column
   is
     (Column
        (Integer (Width) - 1 - Integer (Stripe) mod Integer (Width)))
   with Post => In_Width (Spare_Column'Result, Width);

   --  Parity sits just before the spare, wrapping around.
   function Parity_Column
     (Stripe : Zone_Stripe; Width : Zone_Width) return Column
   is
     (if Spare_Column (Stripe, Width) = 0
      then Column (Integer (Width) - 1)
      else Spare_Column (Stripe, Width) - 1)
   with Post => In_Width (Parity_Column'Result, Width)
                and then Parity_Column'Result /= Spare_Column (Stripe, Width);

   function Role
     (Where : Position; Width : Zone_Width) return Chunk_Role
   is
     (if Where.Col = Spare_Column (Where.Stripe, Width) then Spare
      elsif Where.Col = Parity_Column (Where.Stripe, Width) then Parity
      else Data)
   with Pre => In_Width (Where.Col, Width);

   --  Home position of a data chunk.
   function Locate (Chunk : Zone_Chunk; Width : Zone_Width) return Position
     with Post => In_Width (Locate'Result.Col, Width)
                  and then Role (Locate'Result, Width) = Data
                  and then Integer (Locate'Result.Stripe)
                           < Integer (Stripes (Width));

end Raid5ee.Layout;
