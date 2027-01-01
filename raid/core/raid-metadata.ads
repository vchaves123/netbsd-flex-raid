--  On-disk form of the array state. Every disk holds the same tables plus
--  its own identity, all covered by checksums.
with Raid.Tables;

package Raid.Metadata is

   procedure Encode
     (S : Tables.State; Buffer : in out Meta_Buffer; Length : out Natural);

   --  Set the identity of the disk that will receive an encoded buffer.
   procedure Set_Disk (Buffer : in out Meta_Buffer; Uid : U64);

   --  Ok is False when the buffer is not valid metadata.
   procedure Decode
     (Buffer : Meta_Buffer;
      S      : in out Tables.State;
      Uid    : out U64;
      Ok     : out Boolean);

end Raid.Metadata;
