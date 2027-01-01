package body Raid.Layout is

   function Data_Column
     (Kind   : Raid_Kind;
      Width  : Zone_Width;
      Stripe : Natural;
      Index  : Natural) return Column
   is
      P      : constant Column := P_Column (Kind, Width, Stripe);
      Q      : constant Integer :=
        (if Kind = Raid6 then Q_Column (Width, Stripe) else None);
      Result : Integer := Index;
   begin
      --  Skip the parity columns, lowest first.
      if Q /= None and then Q < P then
         if Result >= Q then
            Result := Result + 1;
         end if;
         if Result >= P then
            Result := Result + 1;
         end if;
      else
         if Result >= P then
            Result := Result + 1;
         end if;
         if Q /= None and then Result >= Q then
            Result := Result + 1;
         end if;
      end if;
      return Result;
   end Data_Column;

end Raid.Layout;
