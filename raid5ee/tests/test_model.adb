--  Tests for the RAID 5EE volume model. Runs as an ordinary program.
with Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Raid5ee;        use Raid5ee;
with Raid5ee.Layout; use Raid5ee.Layout;
with Raid5ee.Zones;  use Raid5ee.Zones;

procedure Test_Model is
   Failures : Natural := 0;
   Checks   : Natural := 0;

   procedure Check (Ok : Boolean; Name : String) is
   begin
      Checks := Checks + 1;
      if not Ok then
         Failures := Failures + 1;
         if Failures <= 20 then
            Put_Line ("FAIL: " & Name);
         end if;
      end if;
   end Check;

   --  One flag per chunk of a small simulated set of disks.
   Test_Chunks : constant := 33_000;
   type Usage is array (Disk_Index, Disk_Chunk range 0 .. Test_Chunks - 1)
     of Boolean;
   type Usage_Access is access Usage;
   Used : constant Usage_Access := new Usage;

   Linear : constant Disk_List :=
     (for Col in Column => Disk_Index (Col));

   --  The layout documented for four disks, written out by hand.
   procedure Test_Documented_Layout is
      Expected : constant array (Zone_Chunk range 0 .. 7) of Position :=
        ((0, 0), (0, 1), (1, 0), (1, 3), (2, 2), (2, 3), (3, 1), (3, 2));
      Parity_At : constant array (Zone_Stripe range 0 .. 3) of Column :=
        (2, 1, 0, 3);
      Spare_At  : constant array (Zone_Stripe range 0 .. 3) of Column :=
        (3, 2, 1, 0);
   begin
      for C in Expected'Range loop
         Check (Locate (C, 4) = Expected (C), "documented data" & C'Image);
      end loop;
      for S in Parity_At'Range loop
         Check (Parity_Column (S, 4) = Parity_At (S), "documented parity");
         Check (Spare_Column (S, 4) = Spare_At (S), "documented spare");
      end loop;
   end Test_Documented_Layout;

   --  Exhaustive for every width: no two chunks share a position, and data
   --  never lands on parity or spare.
   procedure Test_Layout (Width : Zone_Width) is
      Seen  : array (Zone_Stripe, Column) of Boolean :=
        (others => (others => False));
      Count : array (Column, Chunk_Role) of Natural :=
        (others => (others => 0));
      Where : Position;
      Last  : constant Zone_Stripe := Zone_Stripe (Stripes (Width) - 1);
   begin
      for C in Zone_Chunk loop
         Where := Locate (C, Width);
         Check (Where.Stripe <= Last, "stripe inside zone");
         Check (In_Width (Where.Col, Width), "column inside zone");
         Check (Role (Where, Width) = Data, "data on a data column");
         Check (not Seen (Where.Stripe, Where.Col), "position used once");
         Seen (Where.Stripe, Where.Col) := True;
      end loop;

      for S in Zone_Stripe range 0 .. Last loop
         for Col in Column range 0 .. Column (Width - 1) loop
            declare
               R : constant Chunk_Role := Role ((S, Col), Width);
            begin
               Count (Col, R) := Count (Col, R) + 1;
            end;
         end loop;
      end loop;
      for R in Parity .. Spare loop
         for Col in Column range 1 .. Column (Width - 1) loop
            Check (abs (Count (Col, R) - Count (0, R)) <= 1,
                   "parity and spare evenly spread");
         end loop;
      end loop;
   end Test_Layout;

   --  After a rebuild nothing lives on the lost disk and nothing collides.
   procedure Test_Spared (Width : Zone_Width) is
      Item : Zone := (In_Use => True, Width => Width, Disks => Linear,
                      others => <>);
      Loc  : Location;
   begin
      for Col in Column loop
         for K in Segment_Index loop
            Item.Map (Col) (K) := Segment_Id (K);
         end loop;
      end loop;
      for Lost in Column range 0 .. Column (Width - 1) loop
         Item.Spared := True;
         Item.Lost := Lost;
         Used.all := (others => (others => False));
         for S in Zone_Stripe range 0 .. Zone_Stripe (Stripes (Width) - 1)
         loop
            for Col in Column range 0 .. Column (Width - 1) loop
               if Role ((S, Col), Width) /= Spare then
                  Loc := Resolve (Item, (S, Col));
                  Check (Loc.Disk /= Linear (Lost), "lost disk not used");
                  Check (not Used (Loc.Disk, Loc.Chunk),
                         "rebuilt chunk does not collide");
                  Used (Loc.Disk, Loc.Chunk) := True;
               end if;
            end loop;
         end loop;
      end loop;
   end Test_Spared;

   --  No two zones may own the same chunk of a disk.
   procedure Check_No_Overlap (Table : Zone_Table; Sizes : Disk_Sizes) is
      At_Chunk : Disk_Chunk;
   begin
      Used.all := (others => (others => False));
      for Id in Table'Range loop
         if Table (Id).In_Use then
            for Col in Column range 0 .. Column (Table (Id).Width - 1) loop
               for S in Zone_Stripe range
                 0 .. Zone_Stripe (Stripes (Table (Id).Width) - 1)
               loop
                  At_Chunk :=
                    Disk_Chunk (Table (Id).Map (Col)
                                  (Segment_Index (S / Segment_Chunks)))
                    * Segment_Chunks + Disk_Chunk (S mod Segment_Chunks);
                  Check (Disk_Size (At_Chunk) < Sizes (Table (Id).Disks (Col)),
                         "chunk inside disk");
                  Check (not Used (Table (Id).Disks (Col), At_Chunk),
                         "zones do not overlap");
                  Used (Table (Id).Disks (Col), At_Chunk) := True;
               end loop;
            end loop;
         end if;
      end loop;
   end Check_No_Overlap;

   procedure Fill
     (Table : in out Zone_Table; Sizes : Disk_Sizes; Width : Zone_Width;
      Limit : Natural; Added : out Natural)
   is
      Item  : Zone;
      Found : Boolean;
   begin
      Added := 0;
      for Id in Table'Range loop
         exit when Added = Limit;
         if not Table (Id).In_Use then
            Plan (Table, Sizes, Linear, Width, Item, Found);
            exit when not Found;
            Commit (Table, Id, Item);
            Added := Added + 1;
         end if;
      end loop;
   end Fill;

   --  Add a fifth disk to a four-disk volume, moving one zone at a time,
   --  then go back to four disks.
   procedure Test_Grow_And_Shrink is
      Table  : Zone_Table (0 .. 15);
      Sizes  : Disk_Sizes := (0 .. 3 => Test_Chunks, others => 0);
      Item   : Zone;
      Before : Zone_Table (0 .. 15);
      Found  : Boolean;
      Added  : Natural;
      Total  : Natural;

      procedure Move_All (Width : Zone_Width; Count : Natural) is
      begin
         for Id in Zone_Id range 0 .. Zone_Id (Count - 1) loop
            Before := Table;
            Plan (Table, Sizes, Linear, Width, Item, Found);
            Check (Found, "space to move zone" & Id'Image);
            exit when not Found;
            Check (Table = Before, "planning does not change the table");
            Commit (Table, Id, Item);
            for Other in Table'Range loop
               Check (Other = Id or else Table (Other) = Before (Other),
                      "other zones stay in place");
            end loop;
            Check_No_Overlap (Table, Sizes);
         end loop;
      end Move_All;
   begin
      Fill (Table, Sizes, 4, 3, Added);
      Check (Added = 3, "three zones on four disks");
      Check_No_Overlap (Table, Sizes);

      Plan (Table, Sizes, Linear, 5, Item, Found);
      Check (not Found, "missing fifth disk is rejected");

      Sizes (4) := Test_Chunks;
      Move_All (5, 3);
      Fill (Table, Sizes, 5, Natural'Last, Added);
      Total := 3 + Added;
      Check (Total = (Test_Chunks / Segment_Chunks) / Column_Length (5),
             "no space lost to fragmentation, got" & Total'Image);
      Check_No_Overlap (Table, Sizes);
      Put_Line ("grow: 3 zones (3 GiB) ->" & Total'Image & " zones");

      --  Every volume chunk has its own physical chunk.
      Used.all := (others => (others => False));
      for C in Volume_Chunk range
        0 .. Volume_Chunk (Total) * Zone_Chunks - 1
      loop
         declare
            Loc : constant Location := Find (Table, C);
         begin
            Check (not Used (Loc.Disk, Loc.Chunk), "volume chunk is unique");
            Used (Loc.Disk, Loc.Chunk) := True;
         end;
      end loop;

      --  Shrink: release the tail of the volume, then leave disk 4.
      for Id in Zone_Id range 3 .. Table'Last loop
         Table (Id) := (others => <>);
      end loop;
      Move_All (4, 3);
      for Id in Table'Range loop
         Check (not Table (Id).In_Use or else Table (Id).Width = 4,
                "no zone left on the removed disk");
      end loop;
      Put_Line ("shrink: back to 3 zones on four disks");
   end Test_Grow_And_Shrink;

   procedure Test_Rejections is
      Table : Zone_Table (0 .. 7);
      Sizes : constant Disk_Sizes := (0 .. 3 => Test_Chunks, others => 0);
      Twice : Disk_List := Linear;
      Item  : Zone;
      Found : Boolean;
      Added : Natural;
   begin
      Twice (3) := 0;
      Plan (Table, Sizes, Twice, 4, Item, Found);
      Check (not Found and then not Item.In_Use, "repeated disk is rejected");
      Fill (Table, Sizes, 4, Natural'Last, Added);
      Check (Added = 4, "full volume holds four zones");
      Plan (Table, Sizes, Linear, 4, Item, Found);
      Check (not Found and then not Item.In_Use, "full disks are rejected");
   end Test_Rejections;

begin
   Test_Documented_Layout;
   for Width in Zone_Width loop
      Test_Layout (Width);
      Test_Spared (Width);
   end loop;
   Test_Grow_And_Shrink;
   Test_Rejections;
   Put_Line (Checks'Image & " checks," & Failures'Image & " failures");
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Test_Model;
