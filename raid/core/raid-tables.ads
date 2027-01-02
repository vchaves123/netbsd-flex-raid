--  The complete state of an array: settings, disks, zones and slices.
--  Nothing here performs I/O.
package Raid.Tables is

   --  One piece of a zone.
   --  Packed: there are many of them.
   type Member is record
      Disk   : Any_Slot;
      Piece  : Piece_Id;
      --  The contents are gone and must be rebuilt. Disk is where it was.
      Lost   : Boolean;
      --  Disk that failed, when this piece was rebuilt into spare space.
      Origin : Any_Slot;
   end record
     with Pack;

   type Member_List is array (Column) of Member;
   type Slice_List is array (Column) of Any_Slice;

   type Zone is record
      In_Use  : Boolean;
      --  A write was in progress: P and Q may not match the data.
      Dirty   : Boolean;
      --  Nothing was written yet: everything reads as zeros.
      Blank   : Boolean;
      --  P and Q may still be wrong after a power loss.
      Stale   : Boolean;
      Kind    : Raid_Kind;
      Width   : Zone_Width;
      Members : Member_List;
      --  Volume slice at each position, or None.
      Slices  : Slice_List;
   end record;

   type Disk_State is (Unused, Working, Failed);

   type Disk is record
      State   : Disk_State;
      --  The disk will leave the array when the reorganization ends.
      Leaving : Boolean;
      Uid     : U64;
   end record;

   type Settings is record
      Kind   : Raid_Kind;
      Width  : Zone_Width;
      Spares : Natural;
      Cap    : Natural;
      --  Volume size.
      Slices : Slice_Count;
   end record;

   --  Data being copied. The array is in use meanwhile.
   --  Rebuild_Job and Move_Job write one piece of a zone again on disk To, and
   --  Build_Job a new zone with Slices. What is before Saved is already in use
   --  at the new place, and only there; the rest is still at the old one. Saved
   --  is on the disks, so a power loss changes nothing. The stripes from Saved
   --  to Copied were copied too, but a write to one of them goes to the old
   --  place, and it must be copied again.
   type Job_Kind is (Resync_Job, Rebuild_Job, Move_Job, Build_Job);
   type Job_Record is record
      Active : Boolean;
      Kind   : Job_Kind;
      Zone   : Zone_Id;
      Col    : Column;
      To     : Slot;
      Piece  : Piece_Id;
      Slices : Slice_List;
      Saved  : Natural;
      Copied : Natural;
   end record;

   subtype Name_Length is Integer range 0 .. 32;

   type Disk_Table is array (Slot) of Disk;
   type Zone_Table is array (Zone_Id) of Zone;
   type Slice_Map is array (Slice_Id) of Any_Zone;
   type Owner_Map is array (Slot, Piece_Id) of Any_Zone;
   type Load_Map is array (Slot) of Natural;

   type State is record
      Array_Id     : U64;
      Name         : String (1 .. 32);
      Name_Last    : Name_Length;
      Generation   : U64;
      Piece_Blocks : Positive;
      --  Size of the journal on each disk, before the pieces.
      Journal_Blocks : Natural;
      --  The journal covers the writes of all dirty zones.
      Journaled    : Boolean;
      --  Pieces on each disk, slack included.
      Pieces       : Natural;
      Slack        : Natural;

      Current      : Settings;
      --  A reorganization towards Target is in progress.
      Reorganizing : Boolean;
      Target       : Settings;
      --  Even out the disks after one was replaced.
      Rebalance    : Boolean;
      --  A working disk is being replaced by another one.
      Swap_From    : Any_Slot;
      Swap_To      : Any_Slot;
      --  Steps done since the current work began, to show progress.
      Steps_Done   : Natural;
      Job          : Job_Record;

      Disks        : Disk_Table;
      Zones        : Zone_Table;

      --  Derived from the zones, never stored.
      Slice_Zone   : Slice_Map;
      Owner        : Owner_Map;
      Load         : Load_Map;
      --  Zones at or after this number are not in use.
      Zone_Limit   : Natural;
   end record;

   procedure Clear (S : out State);

   --  Recompute the derived tables. Ok is False when the zones contradict
   --  each other.
   procedure Derive (S : in out State; Ok : out Boolean);

   --  Disks that belong to the array once the current work ends.
   function Disk_Count (S : State) return Natural;
   function Failed_Count (S : State) return Natural;

   --  The disk works and may receive new pieces.
   function Usable (S : State; D : Slot) return Boolean is
     (S.Disks (D).State = Working
      and then not S.Disks (D).Leaving
      and then D /= S.Swap_From and then D /= S.Swap_To);

   function Holds (Z : Zone; D : Slot) return Boolean;
   function Lost_Count (Z : Zone) return Natural;
   function Slice_Total (Z : Zone) return Natural;

   --  More pieces were lost than the parity can recover.
   function Dead (Z : Zone) return Boolean;
   function Any_Dead (S : State) return Boolean;

   --  How many more failures every zone survives now. Negative: data lost.
   function Protection (S : State) return Integer;

   function Free_Piece (S : State; D : Slot) return Piece_Id
     with Pre => S.Load (D) < S.Pieces;
   function Free_Zone (S : State) return Zone_Id;

   --  Choose the least loaded usable disks for a new zone, in disk order.
   --  Ok is False when fewer than Width disks have room.
   procedure Choose_Disks
     (S       : State;
      Width   : Zone_Width;
      Members : out Member_List;
      Ok      : out Boolean);

   --  One piece of a zone is being written again.
   function Copying (S : State; Id : Zone_Id) return Boolean is
     (S.Job.Active and then S.Job.Zone = Id
      and then S.Job.Kind in Rebuild_Job | Move_Job);

   --  Where a block of a stripe is now.
   function Member_At
     (S : State; Id : Zone_Id; Col : Column; Stripe : Natural) return Member
   is
     (if Copying (S, Id) and then S.Job.Col = Col
        and then Stripe < S.Job.Saved
      then (S.Job.To, S.Job.Piece, False, None)
      else S.Zones (Id).Members (Col));

   --  Table changes. They keep the derived tables up to date. New zones are
   --  blank.
   procedure Add_Zone
     (S       : in out State;
      Id      : Zone_Id;
      Kind    : Raid_Kind;
      Width   : Zone_Width;
      Members : Member_List;
      Slices  : Slice_List);
   procedure Drop_Slice (S : in out State; Id : Slice_Id);
   procedure Place
     (S : in out State; Id : Zone_Id; Col : Column; To : Slot;
      Piece : Piece_Id);
   procedure Drop_Zone (S : in out State; Id : Zone_Id);
   procedure Assign_Slice
     (S : in out State; Id : Zone_Id; Col : Column; Slice : Slice_Id);
   procedure Lose_Disk (S : in out State; D : Slot);

   --  Older says that a disk failed, but Newer still uses it. Disks never
   --  come back with the same identity, so each of the two went on without
   --  the other, and each may have writes that the other lacks.
   function Contradicts (Older, Newer : State) return Boolean;

   --  The new disk takes the number of the one it replaces.
   procedure Finish_Swap (S : in out State)
     with Pre => S.Swap_From /= None and then S.Swap_To /= None;

   --  Lay out every zone of a new array. S has its settings and disks.
   procedure Allocate_All (S : in out State; Ok : out Boolean);

end Raid.Tables;
