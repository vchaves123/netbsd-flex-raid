--  Arrays that the kernel module has. They are changed by asking it.
with Raid; use Raid;
with Store;

package In_Module is

   --  The module has this array: Store.Current is now what it has in memory.
   --  For commands that only look, or that use the functions below.
   function Load (Name : String) return Boolean;

   --  Of the array that Load found.
   Is_Broken   : Boolean;
   Is_Open     : Boolean;
   Least, Most : Disk_Offset;     --  background work, bytes/s. Most 0: no limit

   --  These raise Store.Refused when the module does not accept.
   procedure Fail (Name : String; Disk : Slot);
   procedure Replace (Name : String; Old : Slot; Path : String; Uid : U64);
   --  Ask for the shape in Store.Current, which the command changed. Joining
   --  has the paths of the disks that are new in it.
   procedure Change
     (Name : String; Joining : Store.Path_List; Shrink : Boolean);
   procedure Set_Rate (Name : String; Least, Most : Disk_Offset);

end In_Module;
