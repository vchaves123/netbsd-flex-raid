--  Disks in memory with a write cache, for tests that lose power.
with Raid; use Raid;

package Ram_Disks is

   Power_Loss : exception;

   Disk_Blocks : constant := 112;
   Disk_Bytes  : constant := Disk_Blocks * Block_Bytes;
   subtype Ram_Slot is Slot range 0 .. 7;

   --  Lose power after this many more sectors. 0: never.
   Countdown : Natural := 0;

   --  A disk that is not present fails every request.
   Present : array (Slot) of Boolean := (others => False);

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
   procedure Flush;
end Ram_Disks;
