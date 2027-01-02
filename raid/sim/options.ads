--  Command line: a command, positional arguments and --options.
with Ada.Containers.Indefinite_Vectors;
with Raid; use Raid;

package Options is

   Usage_Error : exception;

   package String_Lists is new Ada.Containers.Indefinite_Vectors
     (Positive, String);

   --  The whole command line. The first item is the command.
   Command_Line : String_Lists.Vector;
   Arguments    : String_Lists.Vector;

   --  Names is the list of options the command takes, each surrounded by
   --  spaces. Options that take no value are --yes, --all, --sync
   --  and --parity.
   procedure Parse (Names : String);

   function Has (Name : String) return Boolean;
   function Text (Name : String; Default : String := "") return String;
   function Number (Name : String; Default : Natural) return Natural;
   --  A number of bytes, with an optional K, M, G or T.
   function Size (Name : String; Default : Disk_Offset) return Disk_Offset;

   function Kind (Name : String) return Raid_Kind;

   function Size_Image (Bytes : Disk_Offset) return String;
   function Image (Value : Integer) return String;
   function Image (Value : Disk_Offset) return String;

end Options;
