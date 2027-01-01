package body Tags is

   --  The first word is the block number. The others depend on it and on
   --  their position, so a torn or mixed block is noticed.
   function Word (Logical : Disk_Offset; W : Natural) return U64 is
     (if W = 0 then U64 (Logical) + 2 ** 63
      else (U64 (Logical) + 1) * 16#9E37_79B9_7F4A_7C15# + U64 (W));

   procedure Fill (Item : out Block; Logical : Disk_Offset) is
   begin
      for W in Item'Range loop
         Item (W) := Word (Logical, W);
      end loop;
   end Fill;

   function Classify (Item : Block; Logical : Disk_Offset) return Verdict is
     (if (for all W in Item'Range => Item (W) = Word (Logical, W)) then Right
      elsif (for all V of Item => V = 0) then Empty
      else Wrong);

end Tags;
