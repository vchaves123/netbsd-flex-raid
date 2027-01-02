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
      Countdown := 0;
   end Erase;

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
      Countdown := 0;
   end Lose_Power;

   procedure Get
     (Disk : Slot; Offset : Disk_Offset; Data : out Byte_List;
      Ok   : in out Boolean)
   is
      First : constant Natural := Natural (Offset);
   begin
      if Present (Disk) then
         for I in Data'Range loop
            Data (I) := Cache (Disk) (First + I - Data'First);
         end loop;
      else
         Data := (others => 16#EE#);
         Ok := False;
      end if;
   end Get;

   procedure Put
     (Disk : Slot; Offset : Disk_Offset; Data : Byte_List;
      Ok   : in out Boolean)
   is
      First : constant Natural := Natural (Offset);
   begin
      if Offset mod Sector /= 0 or else Data'Length mod Sector /= 0 then
         raise Program_Error with "not whole sectors";
      end if;
      if not Present (Disk) then
         Ok := False;
         return;
      end if;
      for N in 0 .. Data'Length / Sector - 1 loop
         for I in N * Sector .. N * Sector + Sector - 1 loop
            Cache (Disk) (First + I) := Data (Data'First + I);
         end loop;
         Unsafe (Disk, First / Sector + N) := True;
         if Countdown > 0 then
            Countdown := Countdown - 1;
            if Countdown = 0 then
               raise Power_Loss;
            end if;
         end if;
      end loop;
   end Put;

   procedure Flush is
   begin
      for D in Ram_Slot loop
         for N in 0 .. Sectors - 1 loop
            Settle (D, N, 100);
         end loop;
      end loop;
   end Flush;

end Ram_Disks;
