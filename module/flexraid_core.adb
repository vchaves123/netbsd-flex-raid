with Raid;          use Raid;
with Raid.Assembly;
with Raid.Data;
with Raid.Memory;
with Raid.Tables;
with Raid.Volume;

package body Flexraid_Core is

   EIO : constant := 5;

   type State_Access is access all Raid.Tables.State;

   Tables       : State_Access;
   Missing_Here : Natural := 0;
   Late         : Raid.Assembly.Disk_Flags := (others => False);
   --  A write failed.
   Broken       : Boolean := False;

   --  Zeroed memory of the kernel. Never fails; it waits instead.
   function C_Allocate (Bytes : Disk_Offset) return State_Access
     with Import, Convention => C, External_Name => "flex_allocate";
   function C_Allocate (Bytes : Disk_Offset) return Raid.Memory.Buffers_Access
     with Import, Convention => C, External_Name => "flex_allocate";
   procedure C_Free (Item : State_Access; Bytes : Disk_Offset)
     with Import, Convention => C, External_Name => "flex_free";
   procedure C_Free (Item : Raid.Memory.Buffers_Access; Bytes : Disk_Offset)
     with Import, Convention => C, External_Name => "flex_free";

   State_Bytes : constant Disk_Offset := Raid.Tables.State'Size / 8;
   Area_Bytes  : constant Disk_Offset := Raid.Memory.Buffers'Size / 8;

   procedure Start is
   begin
      Tables := C_Allocate (State_Bytes);
      Raid.Memory.Area := C_Allocate (Area_Bytes);
      Raid.Volume.Start;
      Broken := False;
   end Start;

   procedure Finish is
   begin
      C_Free (Raid.Memory.Area, Area_Bytes);
      Raid.Memory.Area := null;
      C_Free (Tables, State_Bytes);
      Tables := null;
   end Finish;

   function C_Read_Meta
     (Item, Copy : int; Data : System.Address) return int
     with Import, Convention => C, External_Name => "flex_read_meta";
   procedure C_Bind (Item, Disk : int)
     with Import, Convention => C, External_Name => "flex_bind";

   procedure Read_Meta
     (Item : Raid.Assembly.Candidate; Copy : Meta_Copy;
      Data : out Meta_Buffer; Ok : out Boolean) is
   begin
      Ok := C_Read_Meta (int (Item), int (Copy), Data'Address) = 0;
   end Read_Meta;

   procedure Bind (Item : Raid.Assembly.Candidate; Disk : Slot) is
   begin
      C_Bind (int (Item), int (Disk));
   end Bind;

   procedure Assemble_Disks is new Raid.Assembly.Assemble (Read_Meta, Bind);

   function Assemble (Count : int) return int is
      Result : Raid.Assembly.Outcome;
   begin
      Assemble_Disks (Natural (Count), Tables.all, Missing_Here, Late, Result);
      return Raid.Assembly.Outcome'Pos (Result);
   end Assemble;

   function Missing return int is (int (Missing_Here));

   function Size return Disk_Offset is (Raid.Volume.Size (Tables.all));

   procedure Name (Text : System.Address; Length : int) is
      Target : String (1 .. Natural (Length))
        with Import, Address => Text;
   begin
      for I in 1 .. Natural'Min (Tables.Name_Last, Target'Last) loop
         Target (I) := Tables.Name (I);
      end loop;
   end Name;

   function Recover return int is
      Ok    : Boolean := True;
      Found : Boolean;
   begin
      for D in Slot loop
         if Late (D) then
            Raid.Data.Refresh (Tables.all, D, Ok);
         end if;
      end loop;
      Raid.Volume.Recover (Tables.all, Found, Ok);
      if not Ok then
         return EIO;
      end if;
      --  Zones that the journal does not cover, such as mirrors.
      for Id in 0 .. Tables.Zone_Limit - 1 loop
         if Tables.Zones (Id).In_Use and then Tables.Zones (Id).Dirty
           and then Raid.Tables.Lost_Count (Tables.Zones (Id)) = 0
         then
            Raid.Data.Resync_Zone (Tables.all, Id, Ok);
            if not Ok then
               return EIO;
            end if;
            Tables.Zones (Id).Dirty := False;
            Found := True;
         end if;
      end loop;
      if Found then
         Raid.Data.Commit (Tables.all, Ok);
      end if;
      return (if Ok then 0 else EIO);
   end Recover;

   function Read
     (Offset : Disk_Offset; Data : System.Address; Length : int) return int
   is
      Bytes : Byte_List (0 .. Natural (Length) - 1)
        with Import, Address => Data;
      Ok    : Boolean := True;
   begin
      Raid.Volume.Read (Tables.all, Offset, Bytes, Ok);
      return (if Ok then 0 else EIO);
   end Read;

   function Batch_Limit return int is
     (int (Raid.Volume.Batch_Limit (Tables.all)));

   function Write_Batch (List : System.Address; Count : int) return int is
      Requests : Raid.Volume.Request_List (0 .. Natural (Count) - 1)
        with Import, Address => List;
      Ok       : Boolean := not Broken;
   begin
      if Ok then
         Raid.Volume.Write_Batch (Tables.all, Requests, Ok);
         Broken := not Ok;
      end if;
      return (if Ok then 0 else EIO);
   end Write_Batch;

   function Flush return int is
      Ok : Boolean := not Broken;
   begin
      Raid.Data.Flush (Tables.all, Ok);
      Broken := not Ok;
      return (if Ok then 0 else EIO);
   end Flush;

   function Clean return int is
      Ok : Boolean := True;
   begin
      if Broken then
         return EIO;
      end if;
      Raid.Volume.Clean (Tables.all, Ok);
      Broken := not Ok;
      return (if Ok then 0 else EIO);
   end Clean;

end Flexraid_Core;
