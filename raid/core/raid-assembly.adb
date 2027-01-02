with Raid.Memory; use Raid.Memory;
with Raid.Metadata;

package body Raid.Assembly is
   use Raid.Tables;

   procedure Assemble
     (Count   : Natural;
      S       : in out Tables.State;
      Missing : out Natural;
      Result  : out Outcome)
   is
      --  Newest copy of the metadata of each disk.
      type Label is record
         Valid      : Boolean;
         Copy       : Meta_Copy;
         Uid        : U64;
         Generation : U64;
      end record;
      Labels : array (Candidate) of Label :=
        (others => (False, 0, 0, 0));
      Bound  : array (Slot) of Boolean := (others => False);
      Found  : Boolean := False;
      Uid    : U64;
      Ok     : Boolean;
   begin
      Missing := 0;
      for Item in 0 .. Count - 1 loop
         for Copy in Meta_Copy loop
            Read_Meta (Item, Copy, Area.Meta, Ok);
            if Ok then
               Metadata.Decode (Area.Meta, Area.Trial, Uid, Ok);
            end if;
            if Ok and then (not Labels (Item).Valid
                            or else Area.Trial.Generation
                                    > Labels (Item).Generation)
            then
               Labels (Item) := (True, Copy, Uid, Area.Trial.Generation);
               if Found and then Area.Trial.Array_Id /= S.Array_Id then
                  Result := Two_Arrays;
                  return;
               end if;
               if not Found or else Area.Trial.Generation > S.Generation then
                  S := Area.Trial;
                  Found := True;
               end if;
            end if;
         end loop;
      end loop;
      if not Found then
         Result := Not_Found;
         return;
      end if;

      for Item in 0 .. Count - 1 loop
         if Labels (Item).Valid then
            Read_Meta (Item, Labels (Item).Copy, Area.Meta, Ok);
            if Ok then
               Metadata.Decode (Area.Meta, Area.Trial, Uid, Ok);
            end if;
            if Ok and then Contradicts (Area.Trial, S) then
               Result := Split;
               return;
            end if;
            for D in Slot loop
               if Ok and then S.Disks (D).State = Working
                 and then S.Disks (D).Uid = Labels (Item).Uid
                 --  One generation behind is normal after a power loss.
                 and then Labels (Item).Generation + 1 >= S.Generation
               then
                  if Bound (D) then
                     Result := Copied_Disk;
                     return;
                  end if;
                  Bound (D) := True;
                  Bind (Item, D);
               end if;
            end loop;
         end if;
      end loop;

      for D in Slot loop
         if S.Disks (D).State = Working and then not Bound (D) then
            Missing := Missing + 1;
            Lose_Disk (S, D);
         end if;
      end loop;
      if Any_Dead (S) then
         Result := Lost_Data;
         return;
      end if;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use and then S.Zones (Id).Dirty
           and then S.Zones (Id).Kind /= Mirror
           and then Lost_Count (S.Zones (Id)) > 0
         then
            Result := Unsafe;
            return;
         end if;
      end loop;
      Result := Assembled;
   end Assemble;

end Raid.Assembly;
