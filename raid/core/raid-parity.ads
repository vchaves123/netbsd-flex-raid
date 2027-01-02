--  P and Q arithmetic. P is the XOR of the data. Q is the sum of each data
--  block times a power of 2 in GF(2^8), eight bytes at a time.
package Raid.Parity
  with Pure
is
   --  Data blocks of a stripe in volume order, whatever their columns.
   type Block_List is array (Column) of Block;
   type Flag_List is array (Column) of Boolean;

   --  Compute P, and Q as well, from the first Count data blocks.
   procedure Compute
     (Data : Block_List; Count : Positive; P, Q : out Block);

   --  Data block number Index changed by Difference (old XOR new).
   procedure Update
     (Difference : Block; Index : Column; P, Q : in out Block;
      With_Q     : Boolean := True);

   --  Recompute the lost data blocks. Each case needs its parity blocks.
   procedure Recover_With_P
     (Data : in out Block_List; Count : Positive; Lost : Column; P : Block);
   procedure Recover_With_Q
     (Data : in out Block_List; Count : Positive; Lost : Column; Q : Block);
   procedure Recover_Two
     (Data : in out Block_List; Count : Positive; First, Second : Column;
      P, Q : Block)
   with Pre => First < Second and then Second < Count;

end Raid.Parity;
