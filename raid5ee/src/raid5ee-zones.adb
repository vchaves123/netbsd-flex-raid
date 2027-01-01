package body Raid5ee.Zones
  with SPARK_Mode
is

   --  True when some zone of the table owns this segment of this disk.
   function Is_Used
     (Table : Zone_Table; Disk : Disk_Index; Segment : Segment_Id)
      return Boolean is
   begin
      for Id in Table'Range loop
         if Table (Id).In_Use then
            for Col in Column loop
               exit when not Layout.In_Width (Col, Table (Id).Width);
               if Table (Id).Disks (Col) = Disk then
                  for K in Segment_Index loop
                     exit when Integer (K) >= Column_Length (Table (Id).Width);
                     if Table (Id).Map (Col) (K) = Segment then
                        return True;
                     end if;
                  end loop;
               end if;
            end loop;
         end if;
      end loop;
      return False;
   end Is_Used;

   --  Collect the first Length free segments of one disk.
   procedure Find_Free
     (Table    : Zone_Table;
      Disk     : Disk_Index;
      Size     : Disk_Size;
      Length   : Positive;
      Segments : in out Column_Segments;
      Found    : out Boolean)
   is
      --  A partial segment at the end of the disk is not used.
      Total : constant Disk_Size := Size / Segment_Chunks;
      Taken : Natural := 0;
   begin
      Found := False;
      for Candidate in Disk_Size range 0 .. Total - 1 loop
         if not Is_Used (Table, Disk, Segment_Id (Candidate)) then
            Segments (Segment_Index (Taken)) := Segment_Id (Candidate);
            Taken := Taken + 1;
            if Taken = Length then
               Found := True;
               return;
            end if;
         end if;
      end loop;
   end Find_Free;

   function Resolve
     (Item : Zone; Where : Layout.Position) return Location
   is
      Col : constant Column :=
        (if Item.Spared and then Where.Col = Item.Lost
         then Layout.Spare_Column (Where.Stripe, Item.Width)
         else Where.Col);
      Segment : constant Segment_Id :=
        Item.Map (Col) (Segment_Index (Where.Stripe / Segment_Chunks));
   begin
      return
        (Disk  => Item.Disks (Col),
         Chunk => Disk_Chunk (Segment) * Segment_Chunks
                  + Disk_Chunk (Where.Stripe mod Segment_Chunks));
   end Resolve;

   function Find
     (Table : Zone_Table; Chunk : Volume_Chunk) return Location
   is
      Id : constant Zone_Id := Zone_Of (Chunk);
   begin
      return Resolve
        (Table (Id), Layout.Locate (Offset_Of (Chunk), Table (Id).Width));
   end Find;

   procedure Plan
     (Table : Zone_Table;
      Sizes : Disk_Sizes;
      Disks : Disk_List;
      Width : Zone_Width;
      Item  : out Zone;
      Found : out Boolean) is
   begin
      Item := (Width => Width, Disks => Disks, others => <>);
      Found := Distinct (Disks, Width);
      if not Found then
         return;
      end if;

      --  Member disks are distinct, so columns never compete for segments.
      for Col in Column loop
         exit when not Layout.In_Width (Col, Width);
         Find_Free (Table, Disks (Col), Sizes (Disks (Col)),
                    Column_Length (Width), Item.Map (Col), Found);
         if not Found then
            return;
         end if;
      end loop;
      Item.In_Use := True;
   end Plan;

   procedure Commit
     (Table : in out Zone_Table; Id : Zone_Id; Item : Zone) is
   begin
      Table (Id) := Item;
   end Commit;

end Raid5ee.Zones;
