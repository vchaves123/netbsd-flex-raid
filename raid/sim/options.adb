with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Strings.Fixed;           use Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Disk_Files;
with Store;

package body Options is

   package String_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (String, String);
   Values : String_Maps.Map;

   procedure Parse (Names : String) is
      I : Positive := 2;
   begin
      Values.Clear;
      Arguments.Clear;
      while I <= Command_Line.Last_Index loop
         declare
            Item : constant String := Command_Line (I);
         begin
            if Item'Length > 2 and then Head (Item, 2) = "--" then
               if Index (Names & " --dir ", " " & Item & " ") = 0 then
                  raise Usage_Error with "unknown option " & Item;
               elsif Item = "--yes" or else Item = "--all"
                 or else Item = "--sync" or else Item = "--parity"
                 or else Item = "--preview"
               then
                  Values.Include (Item, "");
               elsif I = Command_Line.Last_Index then
                  raise Usage_Error with Item & " needs a value";
               else
                  I := I + 1;
                  Values.Include (Item, Command_Line (I));
               end if;
            else
               Arguments.Append (Item);
            end if;
         end;
         I := I + 1;
      end loop;
      --  A server keeps its own directory and way of flushing.
      if Store.Serving then
         return;
      end if;
      if Has ("--dir") then
         Store.Directory :=
           Ada.Strings.Unbounded.To_Unbounded_String (Values ("--dir"));
      end if;
      Disk_Files.Sync := Has ("--sync");
   end Parse;

   function Has (Name : String) return Boolean is (Values.Contains (Name));

   function Text (Name : String; Default : String := "") return String is
     (if Has (Name) then Values (Name) else Default);

   function Number (Name : String; Default : Natural) return Natural is
   begin
      return (if Has (Name) then Natural'Value (Values (Name)) else Default);
   exception
      when Constraint_Error =>
         raise Usage_Error with "bad number for " & Name & ": "
           & Values (Name);
   end Number;

   function Size (Name : String; Default : Disk_Offset) return Disk_Offset is
   begin
      if not Has (Name) then
         return Default;
      end if;
      declare
         Value : constant String := Values (Name);
         Scale : Disk_Offset := 1;
         Last  : Natural := Value'Last;
      begin
         case Value (Value'Last) is
            when 'k' | 'K' => Scale := 2 ** 10;
            when 'm' | 'M' => Scale := 2 ** 20;
            when 'g' | 'G' => Scale := 2 ** 30;
            when 't' | 'T' => Scale := 2 ** 40;
            when others    => null;
         end case;
         if Scale > 1 then
            Last := Last - 1;
         end if;
         return Disk_Offset'Value (Value (Value'First .. Last)) * Scale;
      end;
   exception
      when Constraint_Error =>
         raise Usage_Error with "bad size for " & Name & ": " & Values (Name);
   end Size;

   function Kind (Name : String) return Raid_Kind is
      Value : constant String := Text (Name);
   begin
      if Value = "mirror" then
         return Mirror;
      elsif Value = "raid5" then
         return Raid5;
      elsif Value = "raid6" then
         return Raid6;
      else
         raise Usage_Error with Name & " must be mirror, raid5 or raid6";
      end if;
   end Kind;

   function Image (Value : Integer) return String is
     (Trim (Value'Image, Ada.Strings.Left));

   function Image (Value : Disk_Offset) return String is
     (Trim (Value'Image, Ada.Strings.Left));

   function Size_Image (Bytes : Disk_Offset) return String is
      Units : constant array (1 .. 5) of String (1 .. 3) :=
        ("KiB", "MiB", "GiB", "TiB", "PiB");
      Unit  : Positive := 1;
      Tenth : Disk_Offset := Bytes * 10 / 1024;
   begin
      while Unit < 5 and then Tenth >= 10_240 loop
         Unit := Unit + 1;
         Tenth := Tenth / 1024;
      end loop;
      declare
         Whole : constant String := Image (Integer (Tenth / 10));
      begin
         return Whole
           & (if Tenth mod 10 = 0 then ""
              else "." & Image (Integer (Tenth mod 10)))
           & " " & Units (Unit);
      end;
   end Size_Image;

end Options;
