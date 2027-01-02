with Raid.Memory; use Raid.Memory;
with Raid.Metadata;

package body Raid.Assembly is
   use Raid.Tables;

   procedure Assemble
     (Count   : Natural;
      S       : in out Tables.State;
      Missing : out Natural;
      Late    : out Disk_Flags;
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
      Found  : Boolean := False;
      Uid    : U64;
      Ok     : Boolean;

      --  The candidate that is disk D, or None.
      function Find (D : Slot) return Integer is
      begin
         for Item in 0 .. Count - 1 loop
            if Labels (Item).Valid
              and then Labels (Item).Uid = S.Disks (D).Uid
            then
               return Item;
            end if;
         end loop;
         return None;
      end Find;
   begin
      Missing := 0;
      Late := (others => False);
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
            --  One generation behind is normal after a power loss.
            Labels (Item).Valid := Ok
              and then Labels (Item).Generation + 1 >= S.Generation;
         end if;
      end loop;

      --  Losing a disk may give its number to the one that was replacing it,
      --  so numbers are bound to disks only after this.
      for D in Slot loop
         while S.Disks (D).State = Working and then Find (D) = None loop
            Lose_Disk (S, D);
         end loop;
      end loop;
      for D in Slot loop
         if S.Disks (D).State = Working then
            for Item in Find (D) + 1 .. Count - 1 loop
               if Labels (Item).Valid
                 and then Labels (Item).Uid = S.Disks (D).Uid
               then
                  Result := Copied_Disk;
                  return;
               end if;
            end loop;
            Bind (Find (D), D);
            Late (D) := Labels (Find (D)).Generation < S.Generation;
         elsif S.Disks (D).State = Failed then
            Missing := Missing + 1;
         end if;
      end loop;
      if Any_Dead (S) then
         Result := Lost_Data;
         return;
      end if;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use
           and then ((S.Zones (Id).Dirty and then not S.Journaled)
                     or else S.Zones (Id).Stale)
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
