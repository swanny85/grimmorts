defmodule Grimmorts.World.CorpseCheckpointRecoveryTest do
  use Grimmorts.DataCase, async: false

  alias Grimmorts.World.ZoneServer

  test "joining from a spirit checkpoint restores an owned corpse and its remaining timer" do
    instance_id = "corpse-checkpoint-#{System.unique_integer([:positive, :monotonic])}"
    start_supervised!({ZoneServer, instance_id: instance_id})

    assert {:ok, join} =
             ZoneServer.join(
               instance_id,
               %{
                 durable_id: Ecto.UUID.generate(),
                 name: "Aster",
                 class_id: "cleric",
                 level: 4,
                 position: %{x: -3_900, z: 27_800},
                 hp: 1,
                 resource: 0,
                 spirit: true,
                 xp_debt: 200,
                 recovery_corpse: %{
                   "x" => 8_200,
                   "z" => 41_600,
                   "remaining_ticks" => 35_900
                 }
               },
               self()
             )

    player = Enum.find(join.snapshot.entities, &(&1.id == join.network_id))
    corpse = Enum.find(join.snapshot.entities, &(&1.kind == :corpse))

    assert player.spirit
    assert player.xp_debt == 200
    assert corpse.corpse_owner_id == player.id
    assert {corpse.x, corpse.z} == {8_200, 41_600}
    assert corpse.corpse_move_tick == join.snapshot.server_tick + 35_900
  end
end
