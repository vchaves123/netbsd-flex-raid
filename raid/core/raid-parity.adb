package body Raid.Parity is

   Low_Bits : constant U64 := 16#7F7F_7F7F_7F7F_7F7F#;
   Ones     : constant U64 := 16#0101_0101_0101_0101#;

   --  Multiply each of the eight bytes by 2, modulo x^8+x^4+x^3+x^2+1.
   function Double (V : U64) return U64 is
     (((V and Low_Bits) * 2) xor (((V / 128) and Ones) * 16#1D#))
   with Inline;

   function Multiply (V : U64; Factor : Byte) return U64 is
      Result : U64 := 0;
      Term   : U64 := V;
      Rest   : Byte := Factor;
   begin
      while Rest /= 0 loop
         if Rest mod 2 = 1 then
            Result := Result xor Term;
         end if;
         Term := Double (Term);
         Rest := Rest / 2;
      end loop;
      return Result;
   end Multiply;

   function Multiply (A, B : Byte) return Byte is
     (Byte (Multiply (U64 (A), B) mod 256));

   --  2 to the power N.
   function Power (N : Natural) return Byte is
      Result : Byte := 1;
   begin
      for I in 1 .. N loop
         Result := Multiply (Result, 2);
      end loop;
      return Result;
   end Power;

   --  The non-zero elements form a group of 255, so A ** 254 is 1 / A.
   function Inverse (A : Byte) return Byte is
      Result : Byte := 1;
   begin
      for I in 1 .. 254 loop
         Result := Multiply (Result, A);
      end loop;
      return Result;
   end Inverse;

   procedure Compute
     (Data : Block_List; Count : Positive; P, Q : out Block)
   is
      Sum_P, Sum_Q : U64;
   begin
      for W in Block'Range loop
         Sum_P := 0;
         Sum_Q := 0;
         for I in reverse 0 .. Count - 1 loop
            Sum_P := Sum_P xor Data (I) (W);
            Sum_Q := Double (Sum_Q) xor Data (I) (W);
         end loop;
         P (W) := Sum_P;
         Q (W) := Sum_Q;
      end loop;
   end Compute;

   procedure Update
     (Difference : Block; Index : Column; P, Q : in out Block;
      With_Q     : Boolean := True)
   is
      Factor : constant Byte := Power (Index);
   begin
      for W in Block'Range loop
         P (W) := P (W) xor Difference (W);
      end loop;
      if With_Q then
         for W in Block'Range loop
            Q (W) := Q (W) xor Multiply (Difference (W), Factor);
         end loop;
      end if;
   end Update;

   procedure Recover_With_P
     (Data : in out Block_List; Count : Positive; Lost : Column; P : Block)
   is
      Sum : U64;
   begin
      for W in Block'Range loop
         Sum := P (W);
         for I in 0 .. Count - 1 loop
            if I /= Lost then
               Sum := Sum xor Data (I) (W);
            end if;
         end loop;
         Data (Lost) (W) := Sum;
      end loop;
   end Recover_With_P;

   --  Q of the surviving data blocks, for one word.
   function Partial_Q
     (Data : Block_List; Count : Positive; Skip_1, Skip_2 : Column;
      W    : Natural) return U64
   is
      Sum : U64 := 0;
   begin
      for I in reverse 0 .. Count - 1 loop
         Sum := Double (Sum);
         if I /= Skip_1 and then I /= Skip_2 then
            Sum := Sum xor Data (I) (W);
         end if;
      end loop;
      return Sum;
   end Partial_Q;

   procedure Recover_With_Q
     (Data : in out Block_List; Count : Positive; Lost : Column; Q : Block)
   is
      Factor : constant Byte := Inverse (Power (Lost));
   begin
      for W in Block'Range loop
         Data (Lost) (W) := Multiply
           (Q (W) xor Partial_Q (Data, Count, Lost, Lost, W), Factor);
      end loop;
   end Recover_With_Q;

   procedure Recover_Two
     (Data : in out Block_List; Count : Positive; First, Second : Column;
      P, Q : Block)
   is
      --  With A = D1 + D2 and B = g1 D1 + g2 D2 known from P and Q:
      --  D1 = (B + g2 A) / (g1 + g2), and D2 = A + D1.
      G2     : constant Byte := Power (Second);
      Factor : constant Byte := Inverse (Power (First) xor G2);
      A, B   : U64;
   begin
      for W in Block'Range loop
         A := P (W);
         for I in 0 .. Count - 1 loop
            if I /= First and then I /= Second then
               A := A xor Data (I) (W);
            end if;
         end loop;
         B := Q (W) xor Partial_Q (Data, Count, First, Second, W);
         Data (First) (W) := Multiply (B xor Multiply (A, G2), Factor);
         Data (Second) (W) := A xor Data (First) (W);
      end loop;
   end Recover_Two;

end Raid.Parity;
