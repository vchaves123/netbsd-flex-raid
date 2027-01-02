--  The array while it is in use: requests, background work, and disks that
--  fail. A disk that cannot be written leaves the array at once, and the
--  request is done again without it. A block that cannot be read is computed
--  from the others and written again, which makes most disks replace it.
with Raid.Assembly;
with Raid.Tables;
with Raid.Volume;

package Raid.Service is

   --  Call when an array is opened, before anything else.
   procedure Start;

   --  Too many disks failed. Nothing more is written, and the tables do not
   --  say so: if the disks are only out of reach for now, nothing is lost.
   function Broken return Boolean;

   --  Finish what a power loss interrupted. Call once, before any request.
   --  Late disks missed the last change of the tables.
   subtype Disk_Flags is Raid.Assembly.Disk_Flags;
   procedure Recover
     (S : in out Tables.State; Late : Disk_Flags; Ok : in out Boolean);

   procedure Read
     (S : in out Tables.State; Offset : Disk_Offset; Data : in out Byte_List;
      Ok : in out Boolean)
     with Pre => Data'First = 0;
   procedure Write_Batch
     (S : in out Tables.State; List : Volume.Request_List;
      Ok : in out Boolean);
   procedure Flush (S : in out Tables.State; Ok : in out Boolean);

   --  No write is in progress: clear the marks of all zones.
   procedure Clean (S : in out Tables.State; Ok : in out Boolean);

   --  One step of background work, of at most Count stripes.
   --  Waiting: there is work left, but it needs a disk, or data that cannot be
   --  read.
   type Progress is (Idle, Busy, Waiting);
   procedure Work
     (S : in out Tables.State; Count : Positive; Left : out Progress);

   --  Take a working disk out of the array. Refused when data would be lost.
   procedure Fail_Disk
     (S : in out Tables.State; D : Slot; Accepted : out Boolean);

   --  A disk with this identity takes the place of another one, which may
   --  still work. The caller then gives its own disk the number New_Slot, and
   --  calls Begin_Replace.
   type Replace_Answer is
     (Accepted, No_Such_Disk, In_Progress, Lost_Data);
   procedure Plan_Replace
     (S : Tables.State; Old : Slot; New_Slot : out Slot;
      Answer : out Replace_Answer);
   procedure Begin_Replace
     (S : in out Tables.State; Old, New_Slot : Slot; Uid : U64;
      Ok : in out Boolean);

   --  A new shape for the array, all at once: type, spares, largest width,
   --  size of the volume, and disks that join or leave. Prepare_Change looks
   --  at everything and changes the tables only when it accepts. Then the
   --  caller gives the new disks the numbers in Slots, in the same order, and
   --  calls Record_Change. The work is done by Work.
   --  A smaller volume comes alone, and the end of it is lost at once.
   type Uid_List is array (Slot) of U64;
   type Slot_List is array (Slot) of Any_Slot;
   type Change_Request is record
      Kind    : Raid_Kind;
      Spares  : Natural;
      Cap     : Natural;
      Slices  : Natural;
      Shrink  : Boolean;             --  the caller allows a smaller volume
      Leaving : Disk_Flags;
      Joining : Natural;
      Uids    : Uid_List;            --  of the disks that join
   end record;
   type Change_Answer is
     (Change_Accepted, Change_Busy, Change_Invalid, Change_No_Room,
      Change_Lost_Data);
   procedure Prepare_Change
     (S : in out Tables.State; Request : Change_Request;
      Slots : out Slot_List; Answer : out Change_Answer);
   procedure Record_Change (S : in out Tables.State; Ok : in out Boolean);

   --  Smallest disk that fits.
   function Disk_Size (S : Tables.State) return Disk_Offset;

end Raid.Service;
