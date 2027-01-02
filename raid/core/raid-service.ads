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

   --  Smallest disk that fits.
   function Disk_Size (S : Tables.State) return Disk_Offset;

end Raid.Service;
