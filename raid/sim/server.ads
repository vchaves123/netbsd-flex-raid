--  Presents the loaded array to NetBSD as a disk, through pud(4), and does
--  background work between requests.
package Server is

   --  Serve until asked to stop. Raises Store.Refused when it cannot start.
   procedure Run (Name : String; Major : Natural);

   --  Send the command line to the server that Store.Load found, show what
   --  it prints, and return the exit status.
   function Forward return Natural;

end Server;
