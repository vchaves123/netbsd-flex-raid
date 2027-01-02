package body Ram_Disks is

   Sector  : constant := 512;
   Sectors : constant := Disk_Bytes / Sector;

   type Image is array (0 .. Disk_Bytes - 1) of Byte;
   type Images is array (Ram_Slot) of Image;
   type Images_Access is access Images;

   --  What a reader sees, and what would survive.
   Cache  : constant Images_Access := new Images;
   Safe   : constant Images_Access := new Images;
   Unsafe : array (Ram_Slot, 0 .. Sectors - 1) of Boolean;
   State  : U64 := 1;

   type Failure is record
      Seen, Writing : Boolean := False;
      Offset        : Disk_Offset := 0;
   end record;
   Failures : array (Slot) of Failure;
   Retired  : array (Ram_Slot) of Boolean := (others => False);

   procedure Note (Disk : Slot; Offset : Disk_Offset; Writing : Boolean) is
   begin
      if Writing or else not Failures (Disk).Seen then
         Failures (Disk) := (True, Writing, Offset);
      end if;
   end Note;

   procedure Take_Failure
     (Disk : out Any_Slot; Offset : out Disk_Offset; Writing : out Boolean) is
   begin
      Disk := None;
      Offset := 0;
      Writing := False;
      for D in Slot loop
         if Failures (D).Seen then
            Disk := D;
            Offset := Failures (D).Offset;
            Writing := Failures (D).Writing;
            Failures (D).Seen := False;
            return;
         end if;
      end loop;
   end Take_Failure;

   procedure Seed (Value : U64) is
   begin
      State := Value * 16#9E37_79B9_7F4A_7C15# + 1;
   end Seed;

   function Random (Limit : Positive) return Natural is
   begin
      State := State xor State * 2 ** 13;
      State := State xor State / 2 ** 7;
      State := State xor State * 2 ** 17;
      return Natural (State / 2 ** 20 mod U64 (Limit));
   end Random;

   procedure Erase is
   begin
      --  Garbage, as on used disks.
      for D in Ram_Slot loop
         Cache (D) := (others => 16#A5#);
         Safe (D) := (others => 16#A5#);
      end loop;
      Unsafe := (others => (others => False));
      Present := (others => False);
      Where := (others => None);
      Retired := (others => False);
      Failures := (others => <>);
      Bad_Place := None;
      Countdown := 0;
   end Erase;

   procedure Insert (Disk : Slot) is
   begin
      for P in Ram_Slot loop
         if (for all W of Where => W /= P) then
            Cache (P) := (others => 16#5A#);
            Safe (P) := (others => 16#5A#);
            for N in 0 .. Sectors - 1 loop
               Unsafe (P, N) := False;
            end loop;
            Present (P) := True;
            Where (Disk) := P;
            return;
         end if;
      end loop;
      raise Program_Error with "no place for a disk";
   end Insert;

   procedure Retire (Disk : Slot; Erase : Boolean) is
   begin
      if Erase then
         Retired (Where (Disk)) := True;
      end if;
      Where (Disk) := None;
   end Retire;

   procedure Erase_Retired is
   begin
      for P in Ram_Slot loop
         if Retired (P) then
            Cache (P) := (others => 0);
            Safe (P) := (others => 0);
            Retired (P) := False;
         end if;
      end loop;
   end Erase_Retired;

   procedure Settle (D : Ram_Slot; N : Natural; Chance : Natural) is
      First : constant Natural := N * Sector;
   begin
      if Unsafe (D, N) then
         if Random (100) < Chance then
            Safe (D) (First .. First + Sector - 1) :=
              Cache (D) (First .. First + Sector - 1);
         else
            Cache (D) (First .. First + Sector - 1) :=
              Safe (D) (First .. First + Sector - 1);
         end if;
         Unsafe (D, N) := False;
      end if;
   end Settle;

   procedure Lose_Power is
      Chance : Natural;
   begin
      for D in Ram_Slot loop
         --  Some disks save everything or nothing.
         Chance := (case Random (4) is when 0 => 0, when 1 => 100,
                                       when others => Random (101));
         for N in 0 .. Sectors - 1 loop
            Settle (D, N, Chance);
         end loop;
      end loop;
      Retired := (others => False);
      Failures := (others => <>);
      Bad_Place := None;
      Countdown := 0;
   end Lose_Power;

   procedure Get_Place
     (Place : Ram_Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok    : in out Boolean)
   is
      First : constant Natural := Natural (Offset);
   begin
      if not Present (Place)
        or else (Place = Bad_Place and then Offset < Bad_Block + Block_Bytes
                 and then Offset + Data'Length > Bad_Block)
      then
         Data := (others => 16#EE#);
         Ok := False;
      else
         for I in Data'Range loop
            Data (I) := Cache (Place) (First + I - Data'First);
         end loop;
      end if;
   end Get_Place;

   procedure Get
     (Disk : Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok   : in out Boolean)
   is
      Done : Boolean := True;
   begin
      if Where (Disk) = None then
         raise Program_Error with "a read from a disk that is not there";
      end if;
      Get_Place (Where (Disk), Offset, Data, Done);
      if not Done then
         Note (Disk, Offset, Writing => False);
         Ok := False;
      end if;
   end Get;

   procedure Put
     (Disk : Slot; Offset : Disk_Offset; Data : Byte_List;
      Ok   : in out Boolean)
   is
      First : constant Natural := Natural (Offset);
      Place : constant Any_Slot := Where (Disk);
   begin
      if Place = None then
         raise Program_Error with "a write to a disk that is not there";
      end if;
      if Offset mod Sector /= 0 or else Data'Length mod Sector /= 0 then
         raise Program_Error with "not whole sectors";
      end if;
      if not Present (Place) then
         Note (Disk, Offset, Writing => True);
         Ok := False;
         return;
      end if;
      if Place = Bad_Place and then Offset <= Bad_Block
        and then Offset + Data'Length >= Bad_Block + Block_Bytes
      then
         Bad_Place := None;
      end if;
      for N in 0 .. Data'Length / Sector - 1 loop
         for I in N * Sector .. N * Sector + Sector - 1 loop
            Cache (Place) (First + I) := Data (Data'First + I);
         end loop;
         Unsafe (Place, First / Sector + N) := True;
         if Countdown > 0 then
            Countdown := Countdown - 1;
            if Countdown = 0 then
               raise Power_Loss;
            end if;
         end if;
      end loop;
   end Put;

   procedure Flush (Ok : in out Boolean) is
   begin
      for D in Slot loop
         if Where (D) /= None then
            for N in 0 .. Sectors - 1 loop
               if Present (Where (D)) then
                  Settle (Where (D), N, 100);
               elsif Unsafe (Where (D), N) then
                  Note (D, 0, Writing => True);
                  Ok := False;
               end if;
            end loop;
         end if;
      end loop;
   end Flush;

end Ram_Disks;
