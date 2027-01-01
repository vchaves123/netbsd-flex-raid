--  Finds, loads and creates arrays made of files in one directory.
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Raid;                  use Raid;
with Raid.Tables;

package Store is

   --  Raised with a message for the user. Nothing was changed.
   Refused : exception;

   --  Raised by Load when a server has the array. Server_Connection can carry
   --  the command to it.
   Served_Elsewhere  : exception;
   Server_Connection : Integer := -1;

   --  This process is the server: the array stays loaded between commands.
   Serving       : Boolean := False;
   Device_In_Use : Boolean := False;
   Stop_Serving  : Boolean := False;

   function Socket_Path (Name : String) return String;

   Directory : Unbounded_String := To_Unbounded_String (".");

   --  The array being worked on, and the file name of each disk.
   Current : Raid.Tables.State;
   type Path_List is array (Slot) of Unbounded_String;
   Paths   : Path_List;

   --  Load the array with this name. A disk that is absent or out of date is
   --  handled as failed.
   --  Write: prepare for changes, bringing late metadata up to date.
   procedure Load (Name : String; Write : Boolean);

   --  Disks that Load did not find, although the metadata expects them.
   Missing : array (Slot) of Boolean := (others => False);

   --  Open a file that will join the array as a new disk.
   procedure Join (Disk : Slot; Path : String);

   --  The new disk of a finished replacement takes over number From. The old
   --  one, if still readable, loses its metadata on the next Release_Old.
   procedure Promote (From, To : Slot);
   --  Forget a disk that is no longer part of the array.
   procedure Release (Disk : Slot);
   --  Erase the metadata of disks released since the last call. Call it only
   --  after the change was committed.
   procedure Erase_Released;

   --  Number of the disk with this file name, or with this number.
   function Find_Disk (Path : String) return Slot;

   --  Largest number of pieces that fit in a file.
   function Pieces_In (Path : String; Piece_Blocks : Positive) return Natural;
   function Size_Of (Path : String) return Disk_Offset;

   --  Refuse unless the file exists and holds no array metadata.
   procedure Check_Unclaimed (Path : String);
   function Array_Exists (Name : String) return Boolean;

   procedure Wipe (Path : String);
   function Has_Metadata (Path : String) return Boolean;

   function New_Uid return U64;

   --  Raise Refused when the last core operation reported an I/O error.
   procedure Check_IO (Ok : Boolean);

end Store;
