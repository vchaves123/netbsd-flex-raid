with Raid.Data;
with Raid.Layout;
with Raid.Map;
with Raid.Memory; use Raid.Memory;
with Raid.Volume;

package body Raid.Engine is
   use Raid.Tables;

   function Column_On (Z : Zone; D : Slot) return Column is
   begin
      for C in 0 .. Z.Width - 1 loop
         if Z.Members (C).Disk = D and then not Z.Members (C).Lost then
            return C;
         end if;
      end loop;
      return 0;
   end Column_On;

   procedure Set_Move
     (S : State; A : in out Action; Id : Zone_Id; Col : Column; To : Slot) is
   begin
      A.Kind := Move;
      A.Zone := Id;
      A.Col := Col;
      A.To := To;
      A.Piece := Free_Piece (S, To);
   end Set_Move;

   --  Find a disk for a piece of zone Id, among disks that hold less than
   --  Limit pieces and nothing of this zone. When all of those are full, find
   --  the shortest chain of moves that makes room and return its last move.
   --  Kind is the action to return when there is room already.
   procedure Find_Home
     (S     : State;
      Id    : Zone_Id;
      Col   : Column;
      Limit : Natural;
      Kind  : Action_Kind;
      A     : in out Action;
      Found : out Boolean)
   is
      type Flags is array (Slot) of Boolean;
      type Links is array (Slot) of Any_Slot;
      Start : Flags;
      Best  : Any_Slot := None;
      Seen  : Flags;
      Queue : Links := (others => None);
      First : Natural := 0;
      Last  : Natural := 0;
   begin
      Found := False;
      for D in Slot loop
         Start (D) := Usable (S, D) and then not Holds (S.Zones (Id), D);
         if Start (D) and then S.Load (D) < Limit
           and then (Best = None or else S.Load (D) < S.Load (Best))
         then
            Best := D;
         end if;
      end loop;
      if Best /= None then
         Set_Move (S, A, Id, Col, Best);
         A.Kind := Kind;
         Found := True;
         return;
      end if;

      --  Edge (E, F) is a zone with a piece on E that could move to F.
      for E in Slot loop
         for F in Slot loop
            Area.Edge (E, F) := None;
         end loop;
      end loop;
      for Z in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Z).In_Use then
            for C in 0 .. S.Zones (Z).Width - 1 loop
               if not S.Zones (Z).Members (C).Lost then
                  for F in Slot loop
                     if Usable (S, F) and then not Holds (S.Zones (Z), F) then
                        Area.Edge (S.Zones (Z).Members (C).Disk, F) := Z;
                     end if;
                  end loop;
               end if;
            end loop;
         end if;
      end loop;
      for D in Slot loop
         Seen (D) := Start (D);
         if Start (D) then
            Queue (Last) := D;
            Last := Last + 1;
         end if;
      end loop;
      while First < Last loop
         declare
            E : constant Slot := Queue (First);
         begin
            First := First + 1;
            for F in Slot loop
               if not Seen (F) and then Area.Edge (E, F) /= None then
                  Seen (F) := True;
                  if S.Load (F) < Limit then
                     Set_Move (S, A, Area.Edge (E, F),
                               Column_On (S.Zones (Area.Edge (E, F)), E), F);
                     Found := True;
                     return;
                  end if;
                  Queue (Last) := F;
                  Last := Last + 1;
               end if;
            end loop;
         end;
      end loop;
   end Find_Home;

   --  Move a piece from the fullest usable disk to the emptiest one when they
   --  differ by Gap or more. Such a piece always exists: the fullest disk has
   --  more zones than the emptiest, so one of them is not there.
   procedure Level
     (S : State; Gap : Positive; A : in out Action; Found : out Boolean)
   is
      High, Low : Any_Slot := None;
   begin
      Found := False;
      for D in Slot loop
         if Usable (S, D) then
            if High = None or else S.Load (D) > S.Load (High) then
               High := D;
            end if;
            if Low = None or else S.Load (D) < S.Load (Low) then
               Low := D;
            end if;
         end if;
      end loop;
      if High = None or else S.Load (High) < S.Load (Low) + Gap then
         return;
      end if;
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use and then Holds (S.Zones (Id), High)
           and then not Holds (S.Zones (Id), Low)
         then
            Set_Move (S, A, Id, Column_On (S.Zones (Id), High), Low);
            Found := True;
            return;
         end if;
      end loop;
   end Level;

   procedure Next_Rebuild
     (S : State; A : in out Action; Found : out Boolean) is
   begin
      --  A disk that was replaced gets its own pieces back first. Zones that
      --  lost the most go first.
      for Own in reverse Boolean loop
         for Lost in reverse 1 .. 2 loop
            for Id in 0 .. S.Zone_Limit - 1 loop
               if S.Zones (Id).In_Use and then not Dead (S.Zones (Id))
                 and then Lost_Count (S.Zones (Id)) = Lost
               then
                  for C in 0 .. S.Zones (Id).Width - 1 loop
                     declare
                        M : Member renames S.Zones (Id).Members (C);
                     begin
                        if M.Lost and then Own then
                           if Usable (S, M.Disk)
                             and then not Holds (S.Zones (Id), M.Disk)
                             and then S.Load (M.Disk) < S.Pieces
                           then
                              Set_Move (S, A, Id, C, M.Disk);
                              A.Kind := Rebuild;
                              Found := True;
                              return;
                           end if;
                        elsif M.Lost then
                           Find_Home (S, Id, C, S.Pieces - S.Slack, Rebuild,
                                      A, Found);
                           if Found then
                              return;
                           end if;
                        end if;
                     end;
                  end loop;
               end if;
            end loop;
         end loop;
      end loop;
      Found := False;
   end Next_Rebuild;

   procedure Next_Reorganize (S : State; A : in out Action) is
      T       : Settings renames S.Target;
      Data    : constant Positive := Layout.Data_Columns (T.Kind, T.Width);
      Count   : Natural := 0;
      Found   : Boolean;

      function Conforms (Z : Zone) return Boolean is
        (Z.Kind = T.Kind and then Z.Width = T.Width);

      function Partial (Z : Zone) return Boolean is
        (Slice_Total (Z) < Layout.Data_Columns (Z.Kind, Z.Width));

      procedure Gather (Z : Zone) is
      begin
         for C in Column loop
            if Z.Slices (C) /= None and then Count < Data then
               A.Slices (Count) := Z.Slices (C);
               Count := Count + 1;
            end if;
         end loop;
      end Gather;

      --  Finish a Build action, or return the move that makes room for it.
      procedure Choose_Build is
         Ok : Boolean;
      begin
         Choose_Disks (S, T.Width, A.Members, Ok);
         if Ok then
            A.Kind := Build;
            A.Zone := Free_Zone (S);
         else
            Level (S, 2, A, Found);
            if not Found then
               A.Kind := Blocked;
            end if;
         end if;
      end Choose_Build;

   begin
      --  Zones of the old shape. Those already half empty go first, because
      --  that frees their space sooner.
      for Full in Boolean loop
         for Id in 0 .. S.Zone_Limit - 1 loop
            if S.Zones (Id).In_Use and then not Conforms (S.Zones (Id))
              and then Partial (S.Zones (Id)) /= Full
            then
               Gather (S.Zones (Id));
            end if;
         end loop;
      end loop;
      if Count > 0 then
         Choose_Build;
         return;
      end if;

      --  Pieces of zones that keep their shape, on disks that will leave.
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use then
            for C in 0 .. S.Zones (Id).Width - 1 loop
               if not S.Zones (Id).Members (C).Lost
                 and then S.Disks (S.Zones (Id).Members (C).Disk).Leaving
               then
                  Find_Home (S, Id, C, S.Pieces, Move, A, Found);
                  if not Found then
                     A.Kind := Blocked;
                  end if;
                  return;
               end if;
            end loop;
         end if;
      end loop;

      Level (S, 2, A, Found);
      if Found then
         return;
      end if;

      --  Merge partly empty zones and create the new part of the volume.
      declare
         Zones  : Natural := 0;
         Placed : Natural := 0;
      begin
         for Id in 0 .. S.Zone_Limit - 1 loop
            if S.Zones (Id).In_Use then
               Zones := Zones + 1;
               Placed := Placed + Slice_Total (S.Zones (Id));
            end if;
         end loop;
         if Placed < T.Slices or else Zones > (T.Slices + Data - 1) / Data
         then
            for Id in 0 .. S.Zone_Limit - 1 loop
               if S.Zones (Id).In_Use and then Partial (S.Zones (Id)) then
                  Gather (S.Zones (Id));
               end if;
            end loop;
            for Slice in 0 .. T.Slices - 1 loop
               exit when Count = Data;
               if S.Slice_Zone (Slice) = None then
                  A.Slices (Count) := Slice;
                  Count := Count + 1;
               end if;
            end loop;
            Choose_Build;
            return;
         end if;
      end;

      --  Lost pieces that found no room keep a leaving disk from leaving.
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use then
            for C in 0 .. S.Zones (Id).Width - 1 loop
               if S.Zones (Id).Members (C).Lost
                 and then S.Disks (S.Zones (Id).Members (C).Disk).Leaving
               then
                  A.Kind := Blocked;
                  return;
               end if;
            end loop;
         end if;
      end loop;
      A.Kind := Finish;
   end Next_Reorganize;

   procedure Next (S : State; A : out Action) is
      Found : Boolean;
   begin
      A.Kind := Nothing;
      A.Zone := 0;
      A.Col := 0;
      A.To := 0;
      A.Piece := 0;
      for C in Column loop
         A.Members (C) := (None, 0, False, None);
         A.Slices (C) := None;
      end loop;

      if S.Job.Active then
         A.Kind :=
           (case S.Job.Kind is
               when Resync_Job => Resync, when Rebuild_Job => Rebuild,
               when Move_Job => Move, when Build_Job => Build);
         A.Zone := S.Job.Zone;
         A.Col := S.Job.Col;
         A.To := S.Job.To;
         A.Piece := S.Job.Piece;
         A.Slices := S.Job.Slices;
         if Dead (S.Zones (A.Zone))
           or else (A.Kind = Build
                    and then (for some Slice of A.Slices =>
                                Slice /= None
                                and then S.Slice_Zone (Slice) /= None
                                and then Dead
                                           (S.Zones (S.Slice_Zone (Slice)))))
         then
            A.Kind := Blocked;
         end if;
         return;
      end if;

      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use and then S.Zones (Id).Stale then
            A.Kind := Resync;
            A.Zone := Id;
            return;
         end if;
      end loop;

      Next_Rebuild (S, A, Found);
      if Found then
         return;
      end if;

      if Any_Dead (S) then
         A.Kind := (if S.Reorganizing then Blocked else Nothing);
         return;
      end if;

      if S.Swap_From /= None then
         for Id in 0 .. S.Zone_Limit - 1 loop
            if S.Zones (Id).In_Use and then Holds (S.Zones (Id), S.Swap_From)
            then
               Set_Move (S, A, Id, Column_On (S.Zones (Id), S.Swap_From),
                         S.Swap_To);
               return;
            end if;
         end loop;
         A.Kind := End_Swap;
         return;
      end if;

      if S.Reorganizing then
         Next_Reorganize (S, A);
         return;
      end if;

      --  Return rebuilt pieces to a disk that was replaced.
      for Id in 0 .. S.Zone_Limit - 1 loop
         if S.Zones (Id).In_Use then
            for C in 0 .. S.Zones (Id).Width - 1 loop
               declare
                  M : Member renames S.Zones (Id).Members (C);
               begin
                  if not M.Lost and then M.Origin /= None
                    and then Usable (S, M.Origin)
                    and then not Holds (S.Zones (Id), M.Origin)
                    and then S.Load (M.Origin) < S.Load (M.Disk)
                  then
                     Set_Move (S, A, Id, C, M.Origin);
                     return;
                  end if;
               end;
            end loop;
         end if;
      end loop;

      if S.Rebalance then
         Level (S, 2, A, Found);
         if not Found then
            A.Kind := Finish;
         end if;
      end if;
   end Next;

   --  Make room for what the action writes, and let it begin.
   procedure Begin_Job (S : in out State; A : Action; Ok : in out Boolean) is
   begin
      if A.Kind = Build then
         Add_Zone (S, A.Zone, S.Target.Kind, S.Target.Width, A.Members,
                   Slices => (others => None));
         S.Zones (A.Zone).Blank := False;
         Map.Clear (S, A.Zone, Ok);
         if not Ok then
            Drop_Zone (S, A.Zone);
         end if;
      elsif A.Kind in Rebuild | Move then
         Map.Copy (S, A.Zone, A.To, A.Piece, Ok);
      end if;
      if Ok then
         S.Job :=
           (Active => True,
            Kind   => (case Work_Action'(A.Kind) is
                          when Resync => Resync_Job,
                          when Rebuild => Rebuild_Job,
                          when Move => Move_Job, when Build => Build_Job),
            Zone   => A.Zone, Col => A.Col, To => A.To, Piece => A.Piece,
            Slices => A.Slices, Saved => 0, Copied => 0);
      end if;
   end Begin_Job;

   function Nothing_To_Copy (S : State; A : Action) return Boolean is
     (if A.Kind = Build then Data.Blank_Slices (S, A.Slices)
      else S.Zones (A.Zone).Blank);

   procedure Step
     (S : in out State; Count : Positive; A : out Action;
      Finished : out Boolean; Ok : in out Boolean) is
   begin
      Finished := False;
      Next (S, A);
      if A.Kind in Nothing | Blocked then
         return;
      end if;
      Volume.Forget;
      if A.Kind in Work_Action
        and then (S.Job.Active or else not Nothing_To_Copy (S, A))
      then
         if not S.Job.Active then
            Begin_Job (S, A, Ok);
         end if;
         if Ok then
            Data.Advance (S, Count, Ok);
         end if;
         if not Ok then
            return;
         elsif S.Job.Copied < S.Piece_Blocks then
            if S.Job.Copied - S.Job.Saved >= Save_Every then
               S.Job.Saved := S.Job.Copied;
               Data.Commit (S, Ok);
            end if;
            return;
         end if;
      end if;
      --  Apply may take away the disks that bits of the map have to go to.
      Map.Save (S, Ok);
      Finished := Ok;
   end Step;

   procedure Apply (S : in out State; A : Action) is
      Blank : Boolean;
   begin
      case A.Kind is
         when Resync =>
            S.Zones (A.Zone).Stale := False;
         when Rebuild | Move =>
            Place (S, A.Zone, A.Col, A.To, A.Piece);
         when Build =>
            Blank := Data.Blank_Slices (S, A.Slices);
            for C in Column loop
               if A.Slices (C) /= None then
                  Drop_Slice (S, A.Slices (C));
               end if;
            end loop;
            if S.Job.Active then
               for C in Column loop
                  if A.Slices (C) /= None then
                     Assign_Slice (S, A.Zone, C, A.Slices (C));
                  end if;
               end loop;
            else
               Add_Zone (S, A.Zone, S.Target.Kind, S.Target.Width, A.Members,
                         A.Slices);
               S.Zones (A.Zone).Blank := Blank;
            end if;
         when End_Swap =>
            Finish_Swap (S);
         when Finish =>
            if S.Reorganizing then
               S.Current := S.Target;
               S.Reorganizing := False;
               for D in Slot loop
                  if S.Disks (D).Leaving then
                     S.Disks (D) := (Unused, False, 0);
                  end if;
               end loop;
            else
               S.Rebalance := False;
            end if;
         when Nothing | Blocked =>
            null;
      end case;
      if A.Kind in Work_Action then
         S.Job.Active := False;
      end if;
      if A.Kind in Data_Action then
         S.Steps_Done := S.Steps_Done + 1;
      end if;
   end Apply;

   procedure Plan (S : State; Result : out Summary) is
      A : Action;
      --  Far more than any real plan needs.
      Limit : constant := 8 * Max_Slices;
   begin
      Result := (False, 0, 0, 0, 0);
      Area.Trial := S;
      for Count in 1 .. Limit loop
         Next (Area.Trial, A);
         case A.Kind is
            when Nothing =>
               Result.Feasible := Protection (Area.Trial)
                 = Layout.Parities (Area.Trial.Current.Kind);
               return;
            when Blocked =>
               return;
            when Rebuild =>
               Result.Rebuilds := Result.Rebuilds + 1;
            when Move =>
               Result.Moves := Result.Moves + 1;
            when Build =>
               Result.Builds := Result.Builds + 1;
               for C in Column loop
                  if A.Slices (C) /= None
                    and then Area.Trial.Slice_Zone (A.Slices (C)) /= None
                  then
                     Result.Copied := Result.Copied + 1;
                  end if;
               end loop;
            when Resync | End_Swap | Finish =>
               null;
         end case;
         Apply (Area.Trial, A);
      end loop;
   end Plan;

end Raid.Engine;
