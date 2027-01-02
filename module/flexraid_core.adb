with Raid;          use Raid;
with Raid.Assembly;
with Raid.Layout;
with Raid.Memory;
with Raid.Metadata;
with Raid.Service;
with Raid.Tables;
with Raid.Volume;

package body Flexraid_Core is

   --  errno values
   ENOENT : constant := 2;
   EIO    : constant := 5;
   EBUSY  : constant := 16;
   EINVAL : constant := 22;
   ENOSPC : constant := 28;

   use type Raid.Tables.Disk_State;

   type State_Access is access all Raid.Tables.State;

   Tables       : State_Access;
   Missing_Here : Natural := 0;
   Late         : Raid.Assembly.Disk_Flags := (others => False);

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
      Raid.Service.Start;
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

   function Alignment return int is
      Data : constant Positive := Raid.Layout.Data_Columns
        (Tables.Current.Kind, Tables.Current.Width);
   begin
      --  Zones start at multiples of a piece, a power of two.
      return (if Data in 1 | 2 | 4 | 8 then int (Data * Block_Bytes)
              else Block_Bytes);
   end Alignment;

   function Result (Ok : Boolean) return int is (if Ok then 0 else EIO);

   function Recover return int is
      Ok : Boolean := True;
   begin
      Raid.Service.Recover (Tables.all, Late, Ok);
      return Result (Ok);
   end Recover;

   function Read
     (Offset : Disk_Offset; Data : System.Address; Length : int) return int
   is
      Bytes : Byte_List (0 .. Natural (Length) - 1)
        with Import, Address => Data;
      Ok    : Boolean := True;
   begin
      Raid.Service.Read (Tables.all, Offset, Bytes, Ok);
      return Result (Ok);
   end Read;

   function Batch_Limit return int is
     (int (Raid.Volume.Batch_Limit (Tables.all)));

   function Write_Batch (List : System.Address; Count : int) return int is
      Requests : Raid.Volume.Request_List (0 .. Natural (Count) - 1)
        with Import, Address => List;
      Ok       : Boolean := True;
   begin
      Raid.Service.Write_Batch (Tables.all, Requests, Ok);
      return Result (Ok);
   end Write_Batch;

   function Flush return int is
      Ok : Boolean := True;
   begin
      Raid.Service.Flush (Tables.all, Ok);
      return Result (Ok);
   end Flush;

   function Clean return int is
      Ok : Boolean := True;
   begin
      Raid.Service.Clean (Tables.all, Ok);
      return Result (Ok);
   end Clean;

   function Work (Count : int) return int is
      Left : Raid.Service.Progress;
   begin
      Raid.Service.Work (Tables.all, Positive (Count), Left);
      return Raid.Service.Progress'Pos (Left);
   end Work;

   function Fail (Disk : int) return int is
      Accepted : Boolean;
   begin
      if Disk not in 0 .. int (Slot'Last)
        or else Tables.Disks (Slot (Disk)).State /= Raid.Tables.Working
      then
         return ENOENT;
      end if;
      Raid.Service.Fail_Disk (Tables.all, Slot (Disk), Accepted);
      return (if Accepted then 0 else EBUSY);
   end Fail;

   function Disk_Size return Disk_Offset is
     (Raid.Service.Disk_Size (Tables.all));

   function Plan_Replace (Old : int; New_Slot : access int) return int is
      Number : Slot;
      Answer : Raid.Service.Replace_Answer;
   begin
      New_Slot.all := 0;
      if Old not in 0 .. int (Slot'Last) then
         return ENOENT;
      end if;
      Raid.Service.Plan_Replace (Tables.all, Slot (Old), Number, Answer);
      New_Slot.all := int (Number);
      return (case Answer is
                 when Raid.Service.Accepted => 0,
                 when Raid.Service.No_Such_Disk => ENOENT,
                 when Raid.Service.In_Progress => EBUSY,
                 when Raid.Service.Lost_Data => EIO);
   end Plan_Replace;

   function Replace (Old, New_Slot : int; Uid : U64) return int is
      Ok : Boolean := True;
   begin
      if Uid = 0
        or else (for some D of Tables.Disks =>
                   D.State /= Raid.Tables.Unused and then D.Uid = Uid)
      then
         return EINVAL;
      end if;
      Raid.Service.Begin_Replace
        (Tables.all, Slot (Old), Slot (New_Slot), Uid, Ok);
      return Result (Ok);
   end Replace;

   function Change (Request : System.Address) return int is
      --  The part of struct flex_change before the paths.
      type Number_List is array (Slot) of int with Convention => C;
      type C_Request is record
         Uids    : Raid.Service.Uid_List;
         Leaving : Number_List;
         Kind    : int;
         Spares  : int;
         Cap     : int;
         Slices  : int;
         Shrink  : int;
         Joining : int;
      end record
        with Convention => C;
      From   : C_Request with Import, Address => Request;
      Wanted : Raid.Service.Change_Request;
      Slots  : Raid.Service.Slot_List;
      Answer : Raid.Service.Change_Answer;
      Ok     : Boolean := True;
   begin
      if From.Kind not in 0 .. Raid_Kind'Pos (Raid_Kind'Last)
        or else From.Spares < 0 or else From.Cap < 0 or else From.Slices < 0
        or else From.Joining not in 0 .. int (Slot'Last)
      then
         return EINVAL;
      end if;
      Wanted.Kind := Raid_Kind'Val (From.Kind);
      Wanted.Spares := Natural (From.Spares);
      Wanted.Cap := Natural (From.Cap);
      Wanted.Slices := Natural (From.Slices);
      Wanted.Shrink := From.Shrink /= 0;
      Wanted.Joining := Natural (From.Joining);
      for D in Slot loop
         Wanted.Leaving (D) := From.Leaving (D) /= 0;
         Wanted.Uids (D) := From.Uids (D);
      end loop;
      Raid.Service.Prepare_Change (Tables.all, Wanted, Slots, Answer);
      case Answer is
         when Raid.Service.Change_Accepted =>
            null;
         when Raid.Service.Change_Busy =>
            return EBUSY;
         when Raid.Service.Change_Invalid =>
            return EINVAL;
         when Raid.Service.Change_No_Room =>
            return ENOSPC;
         when Raid.Service.Change_Lost_Data =>
            return EIO;
      end case;
      for I in 0 .. Wanted.Joining - 1 loop
         C_Bind (int (I), int (Slots (I)));
      end loop;
      Raid.Service.Record_Change (Tables.all, Ok);
      return Result (Ok);
   end Change;

   function Tables_Image (Data : System.Address) return int is
      Buffer : Meta_Buffer with Import, Address => Data;
      Length : Natural;
   begin
      Raid.Metadata.Encode (Tables.all, Buffer, Length);
      Raid.Metadata.Set_Disk (Buffer, 0);
      return int (Length);
   end Tables_Image;

end Flexraid_Core;
