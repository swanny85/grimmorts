defmodule Grimmorts.World.CheckpointsTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Characters.Character
  alias Grimmorts.Repo
  alias Grimmorts.World.{Checkpoints, ZoneAssignment}

  test "persists authoritative position and resource checkpoints with tick fencing" do
    scope = user_scope_fixture()
    character = character_fixture(scope)

    entity = %{
      server_tick: 40,
      x: 1_200,
      z: 31_400,
      hp: 72,
      max_hp: 100,
      resource: 38,
      max_resource: 100,
      spirit: true,
      corpse: %{x: 8_200, z: 41_600, remaining_ticks: 35_900}
    }

    assert {:ok, _checkpoint} =
             Checkpoints.persist(
               character.id,
               "gloamreach",
               "gloamreach-1",
               entity,
               "active"
             )

    persisted_character = Repo.get!(Character, character.id)
    assert persisted_character.position_x == 1_200
    assert persisted_character.position_z == 31_400

    assignment = Repo.get_by!(ZoneAssignment, character_id: character.id)
    assert assignment.status == "active"
    assert assignment.checkpoint["server_tick"] == 40
    assert assignment.checkpoint["resource"] == 38
    assert assignment.checkpoint["spirit"]

    assert assignment.checkpoint["corpse"] == %{
             "x" => 8_200,
             "z" => 41_600,
             "remaining_ticks" => 35_900
           }

    assert Checkpoints.load(character.id)["hp"] == 72

    assert {:error, :stale_checkpoint} =
             Checkpoints.persist(
               character.id,
               "gloamreach",
               "gloamreach-1",
               %{entity | server_tick: 20, x: 9_999},
               "offline"
             )

    assert Repo.get!(Character, character.id).position_x == 1_200
  end
end
