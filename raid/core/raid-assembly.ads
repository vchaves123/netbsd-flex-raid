--  Puts an array together from a set of disks, none of which is trusted.
with Raid.Tables;

package Raid.Assembly is

   --  Must match enum flex_result in module/flexraid_io.h.
   type Outcome is
     (Assembled,
      Not_Found,
      Two_Arrays,      --  disks of different arrays
      Split,           --  halves that went on without each other
      Copied_Disk,     --  two disks with the same identity
      Lost_Data,       --  too many disks are missing
      Unsafe);         --  unfinished writes and a missing disk

   subtype Candidate is Integer range 0 .. Max_Slots - 1;

   type Disk_Flags is array (Slot) of Boolean;

   --  S gets the newest tables. Disks that are absent or late are lost.
   --  Bind is called for each disk in use.
   --  Missing counts them and those that failed before.
   --  Late disks have the tables of one generation before, after a power loss.
   --  Call Raid.Data.Refresh for them before anything else is written: the next
   --  commit replaces the only good copy that they have.
   generic
      with procedure Read_Meta
        (Item : Candidate; Copy : Meta_Copy; Data : out Meta_Buffer;
         Ok   : out Boolean);
      with procedure Bind (Item : Candidate; Disk : Slot);
   procedure Assemble
     (Count   : Natural;
      S       : in out Tables.State;
      Missing : out Natural;
      Late    : out Disk_Flags;
      Result  : out Outcome)
     with Pre => Count <= Max_Slots;

end Raid.Assembly;
