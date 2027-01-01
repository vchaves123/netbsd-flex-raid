--  Zone table: which disks hold each zone, and where.
--
--  Moving a zone takes three steps: Plan finds free space without changing
--  the table, the caller copies the data, and Commit switches the entry.
--  The old location stays valid until Commit.
with Raid5ee.Layout;

package Raid5ee.Zones
  with Pure, SPARK_Mode
is
   use type Raid5ee.Layout.Chunk_Role;

   --  Member disks in column order. Only the first Width items are used.
   type Disk_List is array (Column) of Disk_Index;

   --  Segments owned by the zone on each member disk, in stripe order.
   type Column_Segments is array (Segment_Index) of Segment_Id;
   type Segment_Map is array (Column) of Column_Segments;

   type Zone is record
      In_Use  : Boolean     := False;
      Width   : Zone_Width  := Min_Width;
      Disks   : Disk_List   := (others => 0);
      Map     : Segment_Map := (others => (others => 0));

      --  Once the chunks of a lost column were rebuilt into the spare
      --  chunks, Spared is True and Lost is that column.
      Spared  : Boolean     := False;
      Lost    : Column      := 0;
   end record;

   type Zone_Table is array (Zone_Id range <>) of Zone;

   --  Size of each disk in chunks. Zero means the disk is not available.
   type Disk_Sizes is array (Disk_Index) of Disk_Size;

   type Location is record
      Disk  : Disk_Index;
      Chunk : Disk_Chunk;
   end record;

   function Distinct (Disks : Disk_List; Width : Zone_Width) return Boolean
   is
     (for all A in Column =>
        (for all B in Column =>
           (if A < B and then Layout.In_Width (B, Width)
            then Disks (A) /= Disks (B))));

   --  Segments a zone needs on each of its disks, rounded up.
   function Column_Length (Width : Zone_Width) return Positive is
     ((Positive (Layout.Stripes (Width)) + Segment_Chunks - 1)
      / Segment_Chunks);

   function Zone_Of (Chunk : Volume_Chunk) return Zone_Id is
     (Zone_Id (Chunk / Zone_Chunks));

   function Offset_Of (Chunk : Volume_Chunk) return Zone_Chunk is
     (Zone_Chunk (Chunk mod Zone_Chunks));

   --  Physical location of a position, following a completed rebuild: a
   --  chunk that lived in the lost column is now in the spare column.
   function Resolve
     (Item : Zone; Where : Layout.Position) return Location
   with Pre => Item.In_Use
               and then Layout.In_Width (Where.Col, Item.Width)
               and then (if Item.Spared then
                           Layout.Role (Where, Item.Width) /= Layout.Spare);

   --  Physical location of a volume data chunk.
   function Find
     (Table : Zone_Table; Chunk : Volume_Chunk) return Location
   with Pre => Zone_Of (Chunk) in Table'Range
               and then Table (Zone_Of (Chunk)).In_Use;

   --  Look for free space for a zone on the given disks. The result does not
   --  overlap any zone in the table, including one being replaced.
   procedure Plan
     (Table : Zone_Table;
      Sizes : Disk_Sizes;
      Disks : Disk_List;
      Width : Zone_Width;
      Item  : out Zone;
      Found : out Boolean);

   --  Make a planned zone current, releasing the previous location.
   procedure Commit
     (Table : in out Zone_Table; Id : Zone_Id; Item : Zone)
   with Pre => Id in Table'Range and then Item.In_Use;

end Raid5ee.Zones;
