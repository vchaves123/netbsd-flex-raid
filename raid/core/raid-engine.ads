--  Decides and performs background work: rebuild, replacement, and
--  reorganization after a change of disks or type.
--
--  The next action depends only on the tables. Each action first writes to
--  free space, then changes the tables in one commit, so interrupted work
--  continues by asking for the next action again.
with Raid.Tables;

package Raid.Engine is

   type Action_Kind is
     (Nothing,      --  no work left
      Blocked,      --  work left, but it needs a disk or more free space
      Resync,       --  recompute the parity of a zone after a power loss
      Rebuild,      --  recompute a lost piece
      Move,         --  copy a piece to another disk
      Build,        --  write a new zone with slices of old ones
      End_Swap,     --  a replaced disk is empty: the new one takes its number
      Finish);      --  a reorganization or rebalance is complete

   subtype Data_Action is Action_Kind range Rebuild .. Build;

   type Action is record
      Kind    : Action_Kind;
      Zone    : Zone_Id;
      --  Rebuild and Move: the piece, and where it goes.
      Col     : Column;
      To      : Slot;
      Piece   : Piece_Id;
      --  Build: the new zone, with the target type and width. Slices that
      --  have no place yet are new and start as zeros.
      Members : Tables.Member_List;
      Slices  : Tables.Slice_List;
   end record;

   procedure Next (S : Tables.State; A : out Action);

   --  Do the I/O of an action. The tables do not change.
   procedure Execute (S : Tables.State; A : Action; Ok : in out Boolean);

   --  Change the tables. The caller then commits them.
   procedure Apply (S : in out Tables.State; A : Action);

   type Summary is record
      Feasible : Boolean;
      Rebuilds : Natural;
      Moves    : Natural;
      Builds   : Natural;
      --  Existing slices rewritten by the builds.
      Copied   : Natural;
   end record;

   --  Work out all remaining actions without doing them. Not feasible means
   --  that the work would stop before the end.
   procedure Plan (S : Tables.State; Result : out Summary);

   function Steps (Item : Summary) return Natural is
     (Item.Rebuilds + Item.Moves + Item.Builds);

end Raid.Engine;
