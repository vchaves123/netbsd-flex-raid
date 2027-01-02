--  Background work on the loaded array, files included.
with Raid.Engine;

package Work is
   --  Do part of the next action. Finished: it ended, and was committed.
   procedure Step (A : out Raid.Engine.Action; Finished : out Boolean);
   --  Do all of the next action.
   procedure Perform;
end Work;
