--  The journal of stripes about to be written, kept on the disks of their P
--  and Q. It solves the case of a power loss in the middle of a write that
--  also takes a disk away, or finds one missing.
--
--  Writes come in batches. A batch is first written to the journal, then all
--  disks are flushed, and only then the stripes are written. Flushing a batch
--  also makes the stripes of the previous one safe.
--
--  Batches take turns on the two halves of the journal. After a power loss the
--  last two are carried out again, in order: the records of the last one may
--  have reached the disks by chance before the flush, and then the stripes of
--  the one before are not safe yet.
--
--  An entry holds the new contents of the sectors that change, in the data
--  blocks and in P or Q. So it is enough by itself, whatever part of the
--  stripe was written and whatever disk is missing.
with Raid.Parity;
with Raid.Tables;

package Raid.Journal is

   Max_Changes : constant := 32;

   --  A stripe to write. Blocks are numbers in Raid.Memory.Area.Pool.
   type Pool_Places is array (Column) of Natural;
   type Change is record
      Zone    : Zone_Id;
      Stripe  : Natural;
      --  Data blocks that change, and the bytes From .. To - 1 of the
      --  blocks that hold all changes.
      Touched : Parity.Flag_List;
      From    : Natural;
      To      : Natural;
      Data    : Pool_Places;
      P, Q    : Natural;
      --  The stripe was never written. The other blocks become zeros.
      Fresh   : Boolean;
   end record;
   type Change_List is array (0 .. Max_Changes - 1) of Change;

   --  Call when an array is opened.
   procedure Start;

   --  Number of blocks of the volume that fit in a batch. 0: no journal.
   function Batch_Blocks (S : Tables.State) return Natural;

   --  Return when the changes are safe in the journal. Mirrors need none.
   procedure Write
     (S : Tables.State; Changes : Change_List; Count : Natural;
      Ok : in out Boolean);

   --  The maps of the zones must be right already. Stripes that they do not
   --  have are left out: their writes were never reported as safe.
   --
   --  Finish the last batches, whatever part of them was written, so that
   --  every stripe is right again. Commit must come next: entries are only good for
   --  the generation in which they were written.
   procedure Recover (S : Tables.State; Ok : in out Boolean);

end Raid.Journal;
