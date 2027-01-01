--  Test contents: every block says which volume block it is.
with Raid; use Raid;

package Tags is
   type Verdict is (Empty, Right, Wrong);

   procedure Fill (Item : out Block; Logical : Disk_Offset);
   --  Empty means all zeros: never written.
   function Classify (Item : Block; Logical : Disk_Offset) return Verdict;
end Tags;
