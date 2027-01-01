--  Ada side of the hello_ada kernel module.
package Hello is
   pragma Preelaborate;

   --  Called on module load. Returns 0 on success or an errno value.
   function Init return Integer
     with Export, Convention => C, External_Name => "hello_ada_init";

   --  Called on module unload.
   procedure Fini
     with Export, Convention => C, External_Name => "hello_ada_fini";

end Hello;
