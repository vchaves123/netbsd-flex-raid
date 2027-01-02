--  Disks in memory with a write cache, for tests that lose power.
with Raid; use Raid;

package Ram_Disks is

   Power_Loss : exception;

   Disk_Blocks : constant := 116;
   Disk_Bytes  : constant := Disk_Blocks * Block_Bytes;
   --  Places for disks. The array uses at most 8 of them, and a new disk needs
   --  one more.
   subtype Ram_Slot is Slot range 0 .. 9;

   --  Lose power after this many more sectors. 0: never.
   Countdown : Natural := 0;

   --  A disk that is not present fails every request.
   Present : array (Ram_Slot) of Boolean := (others => False);

   --  Where the disks of the array are.
   type Place_List is array (Slot) of Any_Slot;
   Where : Place_List := (others => None);

   --  Put a disk full of garbage in a place that the array does not use.
   procedure Insert (Disk : Slot);

   --  The next read of this block fails, until it is written.
   Bad_Place : Any_Slot := None;
   Bad_Block : Disk_Offset := 0;

   procedure Take_Failure
     (Disk : out Any_Slot; Offset : out Disk_Offset; Writing : out Boolean);
   procedure Retire (Disk : Slot; Erase : Boolean);
   procedure Erase_Retired;

   procedure Get_Place
     (Place : Ram_Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok    : in out Boolean);

   procedure Erase;

   --  What was not flushed is written or not, sector by sector, and the
   --  machine starts again with an empty cache.
   procedure Lose_Power;

   function Random (Limit : Positive) return Natural;   --  0 .. Limit - 1
   procedure Seed (Value : U64);

   procedure Get
     (Disk : Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok   : in out Boolean);
   procedure Put
     (Disk : Slot; Offset : Disk_Offset; Data : Byte_List;
      Ok   : in out Boolean);
   procedure Flush (Ok : in out Boolean);
end Ram_Disks;
