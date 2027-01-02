with Raid;          use Raid;
with Raid.Assembly;
with Raid.Data;
with Raid.Memory;
with Raid.Tables;

package body Flexraid_Core is

   EINVAL : constant := 22;
   EIO    : constant := 5;

   type State_Access is access all Raid.Tables.State;

   Tables       : State_Access;
   Missing_Here : Natural := 0;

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
      Assemble_Disks (Natural (Count), Tables.all, Missing_Here, Result);
      return Raid.Assembly.Outcome'Pos (Result);
   end Assemble;

   function Missing return int is (int (Missing_Here));

   function Size return Disk_Offset is
     (Disk_Offset (Tables.Current.Slices) * Disk_Offset (Tables.Piece_Blocks)
      * Block_Bytes);

   procedure Name (Text : System.Address; Length : int) is
      Target : String (1 .. Natural (Length))
        with Import, Address => Text;
   begin
      for I in 1 .. Natural'Min (Tables.Name_Last, Target'Last) loop
         Target (I) := Tables.Name (I);
      end loop;
   end Name;

   function Read (Number : Disk_Offset; Data : System.Address) return int is
      Item : Block with Import, Address => Data;
      Ok   : Boolean := True;
   begin
      if Number >= Size / Block_Bytes then
         return EINVAL;
      end if;
      Raid.Data.Read_Logical
        (Tables.all, Slice_Id (Number / Disk_Offset (Tables.Piece_Blocks)),
         Natural (Number mod Disk_Offset (Tables.Piece_Blocks)), Item, Ok);
      return (if Ok then 0 else EIO);
   end Read;

end Flexraid_Core;
