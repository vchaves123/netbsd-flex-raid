with Raid.Data;
with Raid.Engine;
with Raid.IO;
with Raid.Layout;

package body Raid.Service is
   use Raid.Engine;
   use Raid.Tables;

   Stopped : Boolean := False;

   --  Blocks written again on each disk. One that needs many is dying.
   Repairs      : array (Slot) of Natural := (others => 0);
   Most_Repairs : constant := 256;

   procedure Start is
   begin
      Stopped := False;
      Repairs := (others => 0);
      Volume.Start;
   end Start;

   function Broken return Boolean is (Stopped);

   --  No zone would lose data without this disk.
   function Can_Lose (S : State; D : Slot) return Boolean is
     (for all Id in 0 .. S.Zone_Limit - 1 =>
        not S.Zones (Id).In_Use
        or else Lost_Count (S.Zones (Id))
                < Layout.Parities (S.Zones (Id).Kind)
        or else not (Holds (S.Zones (Id), D)
                     or else (Copying (S, Id) and then S.Job.To = D
                              and then S.Job.Kind = Move_Job
                              and then S.Job.Saved > 0)));

   procedure Lose (S : in out State; D : Slot) is
      From : constant Any_Slot := S.Swap_From;
      To   : constant Any_Slot := S.Swap_To;
   begin
      Lose_Disk (S, D);
      Volume.Forget;
      IO.Retire (D, Erase => False);
      if D = From then
         --  The new disk took its number.
         IO.Rename (From => To, To => From);
      end if;
   end Lose;

   --  Deal with the disks that failed in the last operation. Again: it is
   --  worth repeating. Changed: the tables must be committed.
   procedure Settle (S : in out State; Again, Changed : out Boolean) is
      D       : Any_Slot;
      Offset  : Disk_Offset;
      Writing : Boolean;
      Fixed   : Boolean;
      Useless : Boolean;
      Lost    : Boolean := False;      --  a block that nothing can give back
   begin
      Again := False;
      Changed := False;
      for Count in 1 .. 4 * Max_Slots loop
         IO.Take_Failure (D, Offset, Writing);
         exit when D = None;
         if S.Disks (D).State = Working and then not (Lost and not Writing)
         then
            Fixed := False;
            Useless := False;
            if not Writing and then Repairs (D) < Most_Repairs then
               Repairs (D) := Repairs (D) + 1;
               Volume.Forget;
               Data.Repair (S, D, Offset, Fixed, Useless);
            end if;
            if Fixed then
               Again := True;
            elsif Useless then
               Lost := True;
            elsif Can_Lose (S, D) then
               Lose (S, D);
               Again := True;
               Changed := True;
            else
               Stopped := True;
            end if;
         end if;
      end loop;
      Again := Again and then not Lost and then not Stopped;
   end Settle;

   --  Commit, without the disks that fail in it.
   procedure Save (S : in out State; Ok : in out Boolean) is
      Done    : Boolean;
      Again   : Boolean;
      Changed : Boolean;
   begin
      for Count in 1 .. Max_Slots loop
         exit when Stopped;
         Done := True;
         Data.Commit (S, Done);
         if Done then
            return;
         end if;
         Settle (S, Again, Changed);
         exit when not Again;
      end loop;
      Stopped := True;
      Ok := False;
   end Save;

   procedure Handle (S : in out State; Again : out Boolean) is
      Changed : Boolean;
      Ok      : Boolean := True;
   begin
      Settle (S, Again, Changed);
      if Changed and then not Stopped then
         Save (S, Ok);
         Again := Again and then Ok;
      end if;
   end Handle;

   procedure Recover
     (S : in out State; Late : Disk_Flags; Ok : in out Boolean)
   is
      Changed : Boolean;
   begin
      for D in Slot loop
         if Late (D) then
            Data.Refresh (S, D, Ok);
         end if;
      end loop;
      Volume.Recover (S, Changed, Ok);
      if Changed and then Ok then
         Data.Commit (S, Ok);
      end if;
   end Recover;

   procedure Read
     (S : in out State; Offset : Disk_Offset; Data : in out Byte_List;
      Ok : in out Boolean)
   is
      Done  : Boolean;
      Again : Boolean;
   begin
      loop
         Done := True;
         Volume.Read (S, Offset, Data, Done);
         exit when Done;
         Handle (S, Again);
         exit when not Again;
      end loop;
      Ok := Ok and then Done;
   end Read;

   procedure Write_Batch
     (S : in out State; List : Volume.Request_List; Ok : in out Boolean)
   is
      Done  : Boolean;
      Again : Boolean;
   begin
      loop
         Done := not Stopped;
         exit when Stopped;
         Volume.Write_Batch (S, List, Done);
         exit when Done;
         --  The disks that are left have all of it, or nothing.
         Handle (S, Again);
         exit when not Again;
      end loop;
      Ok := Ok and then Done;
   end Write_Batch;

   procedure Flush (S : in out State; Ok : in out Boolean) is
      Done  : Boolean;
      Again : Boolean;
   begin
      loop
         Done := not Stopped;
         exit when Stopped;
         Data.Flush (S, Done);
         exit when Done;
         Handle (S, Again);
         exit when not Again;
      end loop;
      if not Done then
         --  What was reported as written may be gone.
         Stopped := True;
         Ok := False;
      end if;
   end Flush;

   procedure Clean (S : in out State; Ok : in out Boolean) is
      Changed : Boolean;
   begin
      if Stopped then
         Ok := False;
         return;
      end if;
      Volume.Clear_Marks (S, Changed);
      if Changed then
         Save (S, Ok);
      end if;
   end Clean;

   procedure Work
     (S : in out State; Count : Positive; Left : out Progress)
   is
      A        : Action;
      Finished : Boolean;
      Ok       : Boolean := True;
      Again    : Boolean;
      From     : Any_Slot;
   begin
      if Stopped then
         Left := Waiting;
         return;
      end if;
      Left := Busy;
      Engine.Step (S, Count, A, Finished, Ok);
      if not Ok then
         Handle (S, Again);
         if not Again then
            Left := Waiting;
         end if;
      elsif A.Kind = Nothing then
         Left := Idle;
      elsif A.Kind = Blocked then
         Left := Waiting;
      elsif Finished then
         --  Disks follow their numbers.
         if A.Kind = End_Swap then
            From := S.Swap_From;
            IO.Retire (From, Erase => True);
            IO.Rename (From => S.Swap_To, To => From);
         elsif A.Kind = Finish and then S.Reorganizing then
            for D in Slot loop
               if S.Disks (D).Leaving and then S.Disks (D).State = Working then
                  IO.Retire (D, Erase => True);
               end if;
            end loop;
         end if;
         Engine.Apply (S, A);
         Volume.Forget;
         Save (S, Ok);
         if Ok then
            IO.Erase_Retired;
         else
            Left := Waiting;
         end if;
      end if;
   end Work;

   procedure Fail_Disk (S : in out State; D : Slot; Accepted : out Boolean) is
      Ok : Boolean := True;
   begin
      Accepted := not Stopped and then S.Disks (D).State = Working
        and then Can_Lose (S, D);
      if Accepted then
         Lose (S, D);
         Save (S, Ok);
      end if;
   end Fail_Disk;

   procedure Plan_Replace
     (S : State; Old : Slot; New_Slot : out Slot; Answer : out Replace_Answer)
   is
   begin
      New_Slot := Old;
      Answer := Accepted;
      if S.Disks (Old).State = Unused then
         Answer := No_Such_Disk;
      elsif Stopped or else Any_Dead (S) then
         Answer := Lost_Data;
      elsif S.Swap_From /= None or else S.Disks (Old).Leaving
        or else (S.Reorganizing and then S.Disks (Old).State = Working)
      then
         Answer := In_Progress;
      elsif S.Disks (Old).State = Working then
         Answer := In_Progress;
         for D in Slot loop
            if S.Disks (D).State = Unused then
               New_Slot := D;
               Answer := Accepted;
            end if;
         end loop;
      end if;
   end Plan_Replace;

   procedure Begin_Replace
     (S : in out State; Old, New_Slot : Slot; Uid : U64;
      Ok : in out Boolean) is
   begin
      if New_Slot = Old then
         S.Rebalance := True;
      else
         S.Swap_From := Old;
         S.Swap_To := New_Slot;
      end if;
      S.Disks (New_Slot) := (Working, False, Uid);
      Repairs (New_Slot) := 0;
      if not S.Reorganizing then
         S.Steps_Done := 0;
      end if;
      Save (S, Ok);
   end Begin_Replace;

   procedure Prepare_Change
     (S : in out State; Request : Change_Request;
      Slots : out Slot_List; Answer : out Change_Answer)
   is
      Old_Disks : constant Disk_Table := S.Disks;
      Old       : constant Settings := S.Current;
      New_Shape : Settings := Old;
      Disks     : Natural;
      Todo      : Summary;
      Same      : Boolean;

      procedure Refuse (Why : Change_Answer) is
      begin
         S.Disks := Old_Disks;
         S.Reorganizing := False;
         S.Target := Old;
         Answer := Why;
      end Refuse;
   begin
      Slots := (others => None);
      if Stopped or else Any_Dead (S) then
         Answer := Change_Lost_Data;
         return;
      elsif Failed_Count (S) > 0 or else S.Reorganizing or else S.Rebalance
        or else S.Swap_From /= None
      then
         Answer := Change_Busy;
         return;
      elsif Request.Slices not in 1 .. Slice_Count'Last
        or else Request.Spares > 3
        or else Request.Cap not in Layout.Min_Width (Request.Kind) .. Max_Disks
        or else Request.Joining > Max_Disks
      then
         Answer := Change_Invalid;
         return;
      end if;

      Same := Request.Joining = 0 and then Request.Kind = Old.Kind
        and then Request.Spares = Old.Spares and then Request.Cap = Old.Cap
        and then not (for some Flag of Request.Leaving => Flag);
      if Request.Slices < Old.Slices then
         if not Same then
            Answer := Change_No_Room;
         elsif not Request.Shrink then
            Answer := Change_Busy;
         else
            for I in Request.Slices .. Old.Slices - 1 loop
               Drop_Slice (S, I);
            end loop;
            S.Current.Slices := Request.Slices;
            S.Target := S.Current;
            Volume.Forget;
            Answer := Change_Accepted;
         end if;
         return;
      end if;

      for D in Slot loop
         if Request.Leaving (D) then
            if S.Disks (D).State /= Working then
               Refuse (Change_Invalid);
               return;
            end if;
            S.Disks (D).Leaving := True;
         end if;
      end loop;
      for I in 0 .. Request.Joining - 1 loop
         if Request.Uids (I) = 0
           or else (for some D of S.Disks =>
                      D.State /= Unused and then D.Uid = Request.Uids (I))
         then
            Refuse (Change_Invalid);
            return;
         end if;
         for D in Slot loop
            if Slots (I) = None and then S.Disks (D).State = Unused then
               Slots (I) := D;
            end if;
         end loop;
         if Slots (I) = None then
            Refuse (Change_Invalid);
            return;
         end if;
         S.Disks (Slots (I)) := (Working, False, Request.Uids (I));
      end loop;

      Disks := Disk_Count (S);
      if Disks > Max_Disks
        or else Disks < Layout.Min_Width (Request.Kind) + Request.Spares
      then
         Refuse (Change_Invalid);
         return;
      end if;
      New_Shape.Kind := Request.Kind;
      New_Shape.Spares := Request.Spares;
      New_Shape.Cap := Request.Cap;
      New_Shape.Slices := Request.Slices;
      New_Shape.Width := Layout.Array_Width
        (Request.Kind, Disks, Request.Spares, Request.Cap);
      if Request.Slices > Layout.Capacity
        (Request.Kind, Disks, Request.Spares, S.Pieces - S.Slack,
         New_Shape.Width)
      then
         Refuse (Change_No_Room);
         return;
      end if;
      S.Target := New_Shape;
      S.Reorganizing := True;
      Plan (S, Todo);
      if not Todo.Feasible then
         Refuse (Change_No_Room);
         return;
      end if;
      S.Steps_Done := 0;
      for D of Slots loop
         if D /= None then
            Repairs (D) := 0;
         end if;
      end loop;
      Answer := Change_Accepted;
   end Prepare_Change;

   procedure Record_Change (S : in out State; Ok : in out Boolean) is
   begin
      Save (S, Ok);
   end Record_Change;

   function Disk_Size (S : State) return Disk_Offset is
     (Data.Block_Offset (S, (0, 0, False, None), 0)
      + Disk_Offset (S.Pieces) * Disk_Offset (S.Piece_Blocks) * Block_Bytes
      + Meta_Bytes);

end Raid.Service;
