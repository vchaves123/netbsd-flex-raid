--  Placement of data, P and Q inside a zone, and array size arithmetic.
--
--  A mirror is handled as one data block and a "parity" that protects only
--  that block, which makes it an exact copy.
package Raid.Layout
  with Pure
is
   function Parities (Kind : Raid_Kind) return Positive is
     (if Kind = Raid6 then 2 else 1);

   function Data_Columns
     (Kind : Raid_Kind; Width : Zone_Width) return Positive is
     (Width - Parities (Kind))
   with Pre => Width > Parities (Kind);

   --  Fewest disks that can hold one zone.
   function Min_Width (Kind : Raid_Kind) return Zone_Width is
     (case Kind is when Mirror => 2, when Raid5 => 3, when Raid6 => 4);

   --  P and Q move one column to the left on each stripe.
   function P_Column
     (Kind : Raid_Kind; Width : Zone_Width; Stripe : Natural) return Column
   is
     (case Kind is
         when Mirror => 1,
         when Raid5  => (Width - 1 - Stripe) mod Width,
         when Raid6  => (Width - 2 - Stripe) mod Width);

   --  Only meaningful for RAID 6.
   function Q_Column (Width : Zone_Width; Stripe : Natural) return Column is
     ((Width - 3 - Stripe) mod Width);

   --  Column of the data block number Index (from 0) of a stripe.
   function Data_Column
     (Kind   : Raid_Kind;
      Width  : Zone_Width;
      Stripe : Natural;
      Index  : Natural) return Column;

   --  Width of new zones for an array with these settings.
   function Array_Width
     (Kind : Raid_Kind; Disks, Spares, Cap : Natural) return Zone_Width
   is
     (if Kind = Mirror then 2 else Integer'Min (Disks - Spares, Cap))
   with Pre => Disks - Spares >= 2 and then Cap >= 2
               and then Disks <= Max_Disks;

   --  Volume slices that fit. Per_Disk is the number of pieces of each disk
   --  without the slack.
   function Capacity
     (Kind : Raid_Kind; Disks, Spares, Per_Disk : Natural; Width : Zone_Width)
      return Natural
   is
     ((Disks - Spares) * Per_Disk / Width * Data_Columns (Kind, Width))
   with Pre => Disks >= Spares and then Width > Parities (Kind);

   function Recommended_Spares (Disks : Natural) return Natural is
     ((Disks + 11) / 12);

end Raid.Layout;
