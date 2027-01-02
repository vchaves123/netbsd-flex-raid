with Raid;         use Raid;
with Raid.Data;
with Raid.Engine;  use Raid.Engine;
with Raid.Tables;  use Raid.Tables;
with Store;        use Store;

package body Work is

   --  1 MiB on each disk.
   Stripes_Per_Step : constant := 16;

   procedure Step (A : out Action; Finished : out Boolean) is
      S  : State renames Store.Current;
      Ok : Boolean := True;
   begin
      Raid.Engine.Step (S, Stripes_Per_Step, A, Finished, Ok);
      Check_IO (Ok);
      if not Finished then
         return;
      end if;
      --  The files follow the disk numbers.
      if A.Kind = End_Swap then
         Promote (S.Swap_From, S.Swap_To);
      elsif A.Kind = Finish and then S.Reorganizing then
         for D in Slot loop
            if S.Disks (D).Leaving then
               Release (D);
            end if;
         end loop;
      end if;
      Apply (S, A);
      Raid.Data.Commit (S, Ok);
      Check_IO (Ok);
      Erase_Released;
   end Step;

   procedure Perform is
      A        : Action;
      Finished : Boolean;
   begin
      loop
         Step (A, Finished);
         exit when Finished or else A.Kind in Nothing | Blocked;
      end loop;
   end Perform;

end Work;
