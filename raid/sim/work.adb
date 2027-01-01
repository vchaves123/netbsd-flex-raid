with Raid;         use Raid;
with Raid.Data;
with Raid.Engine;  use Raid.Engine;
with Raid.Tables;  use Raid.Tables;
with Store;        use Store;

package body Work is

   procedure Perform (A : Action) is
      S  : State renames Store.Current;
      Ok : Boolean := True;
   begin
      Execute (S, A, Ok);
      Check_IO (Ok);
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
   end Perform;

end Work;
