--  Performs one action of the engine on the loaded array, files included.
with Raid.Engine;

package Work is
   --  Do the I/O, change the tables and commit.
   procedure Perform (A : Raid.Engine.Action);
end Work;
