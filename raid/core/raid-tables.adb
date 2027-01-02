with Raid.Layout;

package body Raid.Tables is

   No_Member : constant Member := (None, 0, False, None);

   procedure Clear_Zone (Z : out Zone) is
   begin
      Z.In_Use := False;
      Z.Dirty := False;
      Z.Blank := False;
      Z.Stale := False;
      Z.Kind := Mirror;
      Z.Width := 2;
      for C in Column loop
         Z.Members (C) := No_Member;
         Z.Slices (C) := None;
      end loop;
   end Clear_Zone;

   procedure Clear_Derived (S : in out State) is
   begin
      for I in Slice_Id loop
         S.Slice_Zone (I) := None;
      end loop;
      for D in Slot loop
         S.Load (D) := 0;
         for P in Piece_Id loop
            S.Owner (D, P) := None;
         end loop;
      end loop;
      S.Zone_Limit := 0;
   end Clear_Derived;

   procedure Clear (S : out State) is
   begin
      S.Array_Id := 0;
      for I in S.Name'Range loop
         S.Name (I) := ' ';
      end loop;
      S.Name_Last := 0;
      S.Generation := 0;
      S.Piece_Blocks := 1;
      S.Journal_Blocks := 0;
      S.Journaled := False;
      S.Pieces := 0;
      S.Slack := 0;
      S.Current := (Mirror, 2, 0, 2, 0);
      S.Reorganizing := False;
      S.Target := S.Current;
      S.Rebalance := False;
      S.Swap_From := None;
      S.Swap_To := None;
      S.Steps_Done := 0;
      S.Job :=
        (Active => False, Kind => Resync_Job, Zone => 0, Col => 0, To => 0,
         Piece  => 0, Slices => (others => None), Saved => 0, Copied => 0);
      for D in Slot loop
         S.Disks (D) := (Unused, False, 0);
      end loop;
      for Z in Zone_Id loop
         Clear_Zone (S.Zones (Z));
      end loop;
      Clear_Derived (S);
   end Clear;

   procedure Derive (S : in out State; Ok : out Boolean) is
   begin
      Clear_Derived (S);
      Ok := True;
      for Id in Zone_Id loop
         if S.Zones (Id).In_Use then
            S.Zone_Limit := Id + 1;
            for C in 0 .. S.Zones (Id).Width - 1 loop
               declare
                  M : Member renames S.Zones (Id).Members (C);
               begin
                  if not M.Lost then
                     if M.Disk = None or else M.Piece >= S.Pieces
                       or else S.Disks (M.Disk).State /= Working
                       or else S.Owner (M.Disk, M.Piece) /= None
                     then
                        Ok := False;
                        return;
                     end if;
                     S.Owner (M.Disk, M.Piece) := Id;
                     S.Load (M.Disk) := S.Load (M.Disk) + 1;
                  end if;
               end;
            end loop;
            for C in Column loop
               declare
                  Slice : constant Any_Slice := S.Zones (Id).Slices (C);
               begin
                  if Slice /= None then
                     if S.Slice_Zone (Slice) /= None then
                        Ok := False;
                        return;
                     end if;
                     S.Slice_Zone (Slice) := Id;
                  end if;
               end;
            end loop;
         end if;
      end loop;
   end Derive;

   function Disk_Count (S : State) return Natural is
      Count : Natural := 0;
   begin
      for D in Slot loop
         if S.Disks (D).State /= Unused and then not S.Disks (D).Leaving
           and then D /= S.Swap_To
         then
            Count := Count + 1;
         end if;
      end loop;
      return Count;
   end Disk_Count;

   function Failed_Count (S : State) return Natural is
      Count : Natural := 0;
   begin
      for D in Slot loop
         if S.Disks (D).State = Failed then
            Count := Count + 1;
         end if;
      end loop;
      return Count;
   end Failed_Count;

   function Holds (Z : Zone; D : Slot) return Boolean is
   begin
      for C in 0 .. Z.Width - 1 loop
         if Z.Members (C).Disk = D and then not Z.Members (C).Lost then
            return True;
         end if;
      end loop;
      return False;
   end Holds;

   function Lost_Count (Z : Zone) return Natural is
      Count : Natural := 0;
   begin
      for C in 0 .. Z.Width - 1 loop
         if Z.Members (C).Lost then
            Count := Count + 1;
         end if;
      end loop;
      return Count;
   end Lost_Count;

   function Slice_Total (Z : Zone) return Natural is
      Count : Natural := 0;
   begin
      for C in Column loop
         if Z.Slices (C) /= None then
            Count := Count + 1;
         end if;
      end loop;
      return Count;
   end Slice_Total;

   function Dead (Z : Zone) return Boolean is
     (Lost_Count (Z) > Layout.Parities (Z.Kind));

   function Any_Dead (S : State) return Boolean is
     (Protection (S) < 0);

   function Protection (S : State) return Integer is
      Result : Integer := Layout.Parities (S.Current.Kind);
   begin
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use then
            Result := Integer'Min
              (Result, Layout.Parities (S.Zones (Id).Kind)
                       - Lost_Count (S.Zones (Id)));
         end if;
      end loop;
      return Result;
   end Protection;

   function Free_Piece (S : State; D : Slot) return Piece_Id is
   begin
      for P in 0 .. S.Pieces - 1 loop
         if S.Owner (D, P) = None then
            return P;
         end if;
      end loop;
      return 0;
   end Free_Piece;

   function Free_Zone (S : State) return Zone_Id is
   begin
      for Id in Zone_Id loop
         if not S.Zones (Id).In_Use then
            return Id;
         end if;
      end loop;
      return Zone_Id'Last;
   end Free_Zone;

   procedure Choose_Disks
     (S       : State;
      Width   : Zone_Width;
      Members : out Member_List;
      Ok      : out Boolean)
   is
      type Flags is array (Slot) of Boolean;
      Chosen : Flags := (others => False);
      Best   : Any_Slot;
      Col    : Natural := 0;
   begin
      for C in Column loop
         Members (C) := No_Member;
      end loop;
      Ok := False;
      for Count in 1 .. Width loop
         Best := None;
         for D in Slot loop
            if Usable (S, D) and then not Chosen (D)
              and then S.Load (D) < S.Pieces
              and then (Best = None or else S.Load (D) < S.Load (Best))
            then
               Best := D;
            end if;
         end loop;
         if Best = None then
            return;
         end if;
         Chosen (Best) := True;
      end loop;
      for D in Slot loop
         if Chosen (D) then
            Members (Col) := (D, Free_Piece (S, D), False, None);
            Col := Col + 1;
         end if;
      end loop;
      Ok := True;
   end Choose_Disks;

   procedure Add_Zone
     (S       : in out State;
      Id      : Zone_Id;
      Kind    : Raid_Kind;
      Width   : Zone_Width;
      Members : Member_List;
      Slices  : Slice_List)
   is
      Z : Zone renames S.Zones (Id);
   begin
      Z.In_Use := True;
      Z.Dirty := False;
      Z.Blank := True;
      Z.Stale := False;
      Z.Kind := Kind;
      Z.Width := Width;
      Z.Members := Members;
      Z.Slices := Slices;
      for C in 0 .. Width - 1 loop
         S.Owner (Members (C).Disk, Members (C).Piece) := Id;
         S.Load (Members (C).Disk) := S.Load (Members (C).Disk) + 1;
      end loop;
      for C in Column loop
         if Slices (C) /= None then
            S.Slice_Zone (Slices (C)) := Id;
         end if;
      end loop;
      S.Zone_Limit := Integer'Max (S.Zone_Limit, Id + 1);
   end Add_Zone;

   procedure Release (S : in out State; Id : Zone_Id; Col : Column) is
      Disk  : constant Any_Slot := S.Zones (Id).Members (Col).Disk;
      Piece : constant Piece_Id := S.Zones (Id).Members (Col).Piece;
   begin
      if not S.Zones (Id).Members (Col).Lost then
         S.Owner (Disk, Piece) := None;
         S.Load (Disk) := S.Load (Disk) - 1;
      end if;
   end Release;

   procedure Drop_Zone (S : in out State; Id : Zone_Id) is
   begin
      if S.Job.Active and then S.Job.Zone = Id then
         S.Job.Active := False;
      end if;
      for C in 0 .. S.Zones (Id).Width - 1 loop
         Release (S, Id, C);
      end loop;
      Clear_Zone (S.Zones (Id));
   end Drop_Zone;

   procedure Drop_Slice (S : in out State; Id : Slice_Id) is
      Where : constant Any_Zone := S.Slice_Zone (Id);
   begin
      if Where = None then
         return;
      end if;
      S.Slice_Zone (Id) := None;
      for C in Column loop
         if S.Zones (Where).Slices (C) = Id then
            S.Zones (Where).Slices (C) := None;
         end if;
      end loop;
      --  A zone that holds nothing gives its space back.
      if Slice_Total (S.Zones (Where)) = 0 then
         Drop_Zone (S, Where);
      end if;
   end Drop_Slice;

   procedure Assign_Slice
     (S : in out State; Id : Zone_Id; Col : Column; Slice : Slice_Id) is
   begin
      S.Zones (Id).Slices (Col) := Slice;
      S.Slice_Zone (Slice) := Id;
   end Assign_Slice;

   procedure Place
     (S : in out State; Id : Zone_Id; Col : Column; To : Slot;
      Piece : Piece_Id)
   is
      M : Member renames S.Zones (Id).Members (Col);
   begin
      Release (S, Id, Col);
      if M.Lost then
         M.Origin := (if M.Disk = To then None else M.Disk);
      elsif M.Origin = To then
         M.Origin := None;
      end if;
      M.Disk := To;
      M.Piece := Piece;
      M.Lost := False;
      S.Owner (To, Piece) := Id;
      S.Load (To) := S.Load (To) + 1;
   end Place;

   function Contradicts (Older, Newer : State) return Boolean is
     (for some D of Older.Disks =>
        D.State = Failed
        and then (for some E of Newer.Disks =>
                    E.State = Working and then E.Uid = D.Uid));

   procedure Lose_Disk (S : in out State; D : Slot) is

      --  Mark every piece on From as lost. Home is the disk to rebuild on.
      procedure Lose_Pieces (From, Home : Slot) is
      begin
         for Id in 0 .. S.Zone_Limit - 1 loop
            if S.Zones (Id).In_Use then
               for C in 0 .. S.Zones (Id).Width - 1 loop
                  declare
                     M : Member renames S.Zones (Id).Members (C);
                  begin
                     if M.Disk = From and then not M.Lost then
                        Release (S, Id, C);
                        M.Lost := True;
                        M.Disk := Home;
                     end if;
                  end;
               end loop;
            end if;
         end loop;
      end Lose_Pieces;

      J : Job_Record renames S.Job;
   begin
      if Copying (S, J.Zone) and then D = J.To then
         --  Part of the piece was in use only there.
         if J.Kind = Move_Job and then J.Saved > 0 then
            Release (S, J.Zone, J.Col);
            S.Zones (J.Zone).Members (J.Col).Lost := True;
         end if;
         J.Active := False;
      elsif Copying (S, J.Zone)
        and then S.Zones (J.Zone).Members (J.Col).Disk = D
      then
         --  The rest comes from the other disks.
         J.Kind := Rebuild_Job;
      end if;
      if D = S.Swap_To then
         --  The new disk failed: keep the old one.
         Lose_Pieces (D, S.Swap_From);
         S.Disks (D) := (Unused, False, 0);
         S.Swap_From := None;
         S.Swap_To := None;
      elsif D = S.Swap_From then
         --  The old disk failed before the copy ended. The new one takes its
         --  place now and the rest is rebuilt there.
         Lose_Pieces (D, D);
         Finish_Swap (S);
      else
         Lose_Pieces (D, D);
         S.Disks (D).State := Failed;
      end if;
   end Lose_Disk;

   procedure Finish_Swap (S : in out State) is
      From  : constant Slot := S.Swap_From;
      To    : constant Slot := S.Swap_To;
      Valid : Boolean;
   begin
      S.Disks (From) := S.Disks (To);
      S.Disks (To) := (Unused, False, 0);
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use then
            for C in 0 .. S.Zones (Id).Width - 1 loop
               if S.Zones (Id).Members (C).Disk = To then
                  S.Zones (Id).Members (C).Disk := From;
               end if;
            end loop;
         end if;
      end loop;
      if Copying (S, S.Job.Zone) and then S.Job.To = To then
         S.Job.To := From;
      end if;
      S.Swap_From := None;
      S.Swap_To := None;
      Derive (S, Valid);
      pragma Assert (Valid);
   end Finish_Swap;

   procedure Allocate_All (S : in out State; Ok : out Boolean) is
      Data    : constant Positive :=
        Layout.Data_Columns (S.Current.Kind, S.Current.Width);
      Members : Member_List;
      Slices  : Slice_List;
      Next    : Natural := 0;
   begin
      Ok := True;
      while Next < S.Current.Slices loop
         for C in Column loop
            if C < Data and then Next < S.Current.Slices then
               Slices (C) := Next;
               Next := Next + 1;
            else
               Slices (C) := None;
            end if;
         end loop;
         Choose_Disks (S, S.Current.Width, Members, Ok);
         exit when not Ok;
         Add_Zone (S, Free_Zone (S), S.Current.Kind, S.Current.Width,
                   Members, Slices);
      end loop;
   end Allocate_All;

end Raid.Tables;
