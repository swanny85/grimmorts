defmodule Grimmorts.SimulationTest do
  use ExUnit.Case, async: false
  use ExUnitProperties

  alias Grimmorts.Content.Con
  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.World.StarterZone

  setup do
    state = StarterZone.build("simulation-test")
    player = StarterZone.player(9_001, %{name: "Aster", class_id: "enchanter"})
    %{state: Simulation.add_entity(state, player)}
  end

  test "advances authoritative movement from a sequenced intention", %{state: state} do
    command =
      command!(%{
        actor_id: 9_001,
        client_seq: 1,
        type: "move_to",
        payload: %{"x" => 500, "z" => 28_000}
      })

    moved =
      state
      |> Simulation.queue(command)
      |> Simulation.step()
      |> then(fn state -> Enum.reduce(1..20, state, fn _, acc -> Simulation.step(acc) end) end)

    player = moved.entities[9_001]
    assert player.position.x > 0
    assert player.position.z < 29_200
    assert moved.last_client_sequences[9_001] == 1
  end

  test "rejects duplicate command sequences", %{state: state} do
    command =
      command!(%{
        actor_id: 9_001,
        client_seq: 8,
        type: "stop",
        payload: %{}
      })

    state =
      state
      |> Simulation.queue(command)
      |> Simulation.step()
      |> Simulation.queue(command)
      |> Simulation.step()

    assert Enum.any?(state.events, &(&1.type == "command_result" and &1.reason == "duplicate"))
  end

  test "selecting a target does not move the player", %{state: state} do
    select =
      command!(%{
        actor_id: 9_001,
        client_seq: 1,
        type: "select_target",
        payload: %{"target_id" => 1_001}
      })

    selected = state |> Simulation.queue(select) |> Simulation.step()
    player = selected.entities[9_001]

    assert player.target_id == 1_001
    assert player.position == state.entities[9_001].position
    assert player.path == []
    assert is_nil(player.destination)
  end

  test "mez blocks an NPC and direct damage breaks mez", %{state: state} do
    player = %{state.entities[9_001] | position: %{x: 7_400, z: 41_600}, target_id: 1_001}
    state = %{state | entities: Map.put(state.entities, player.id, player)}

    mez =
      command!(%{
        actor_id: 9_001,
        client_seq: 1,
        type: "cast_ability",
        payload: %{"ability_id" => "mesmeric_veil", "target_id" => 1_001}
      })

    mezzed = state |> Simulation.queue(mez) |> Simulation.step()
    assert Map.has_key?(mezzed.entities[1_001].statuses, "mezzed")

    damage =
      command!(%{
        actor_id: 9_001,
        client_seq: 2,
        type: "cast_ability",
        payload: %{"ability_id" => "mind_jolt", "target_id" => 1_001}
      })

    damaged = mezzed |> Simulation.queue(damage) |> Simulation.step()
    refute Map.has_key?(damaged.entities[1_001].statuses, "mezzed")
    assert damaged.entities[1_001].hp < damaged.entities[1_001].max_hp
  end

  property "ultra rare con color always overrides relative level" do
    check all(viewer <- positive_integer(), npc <- positive_integer()) do
      assert Con.color(viewer, npc, true) == "orange"
    end
  end

  defp command!(params) do
    assert {:ok, command} = Command.new(params)
    command
  end
end
