defmodule Grimmorts.Simulation.NavigationSafetyTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.Simulation.Geometry
  alias Grimmorts.Simulation.Replay
  alias Grimmorts.World.StarterZone

  test "authoritative MoveTo travels around both ruin walls without crossing either rectangle" do
    state = StarterZone.build("move-around-walls")
    start = %{x: 10_800, z: 44_800}
    destination = %{x: 13_500, z: 44_800}

    player =
      StarterZone.player(9_001, %{name: "Aster", position: start})
      |> Map.put(:speed_per_tick, 125)

    move =
      command!(%{
        actor_id: player.id,
        client_seq: 1,
        type: "move_to",
        payload: %{"x" => destination.x, "z" => destination.z}
      })

    moving =
      %{state | entities: %{player.id => player}}
      |> Simulation.queue(move)
      |> Simulation.step()

    assert accepted?(moving, 1)
    assert Geometry.walkable_segment?(start, moving.entities[player.id].position, state.obstacles)

    arrived = advance_safely(moving, player.id, state.obstacles, 100)

    assert arrived.entities[player.id].position == destination
    assert is_nil(arrived.entities[player.id].destination)
    assert arrived.entities[player.id].path == []
  end

  test "per-tick validation stops a forged unsafe path before crossing a wall" do
    state = StarterZone.build("forged-wall-crossing")

    player =
      StarterZone.player(9_001, %{
        name: "Aster",
        position: %{x: 11_150, z: 44_800}
      })
      |> Map.put(:speed_per_tick, 100)
      |> Map.put(:destination, %{x: 11_600, z: 44_800})

    blocked =
      %{state | entities: %{player.id => player}}
      |> Simulation.step()

    assert blocked.entities[player.id].position == player.position
    assert is_nil(blocked.entities[player.id].destination)
    assert blocked.entities[player.id].path == []

    assert Enum.any?(blocked.events, fn event ->
             event.type == "navigation_blocked" and event.entity_id == player.id
           end)
  end

  test "MoveTo rejects malformed, off-map, and obstacle-contained destinations" do
    state = StarterZone.build("invalid-movement")
    player = StarterZone.player(9_001, %{name: "Aster"})
    state = %{state | entities: %{player.id => player}}

    malformed =
      state
      |> Simulation.queue(
        command!(%{
          actor_id: player.id,
          client_seq: 1,
          type: "move_to",
          payload: %{"x" => 100}
        })
      )
      |> Simulation.step()

    assert rejected?(malformed, 1, "invalid_destination")

    off_map =
      malformed
      |> Simulation.queue(
        command!(%{
          actor_id: player.id,
          client_seq: 2,
          type: "move_to",
          payload: %{"x" => state.bounds.max_x + 1, "z" => state.bounds.max_z}
        })
      )
      |> Simulation.step()

    assert rejected?(off_map, 2, "invalid_destination")

    inside_wall =
      off_map
      |> Simulation.queue(
        command!(%{
          actor_id: player.id,
          client_seq: 3,
          type: "move_to",
          payload: %{"x" => 11_300, "z" => 44_800}
        })
      )
      |> Simulation.step()

    assert rejected?(inside_wall, 3, "unwalkable_destination")
    assert inside_wall.entities[player.id].position == player.position
    assert is_nil(inside_wall.entities[player.id].destination)
  end

  test "the obstacle-aware MoveTo replay is deterministic" do
    state = StarterZone.build("navigation-replay")

    player =
      StarterZone.player(9_001, %{
        name: "Aster",
        position: %{x: 10_800, z: 44_800}
      })
      |> Map.put(:speed_per_tick, 125)

    move =
      command!(%{
        actor_id: player.id,
        client_seq: 1,
        type: "move_to",
        payload: %{"x" => 13_500, "z" => 44_800}
      })

    initial = %{state | entities: %{player.id => player}}
    frames = [[move] | List.duplicate([], 60)]

    {first, first_digests} = Replay.run_with_digests(initial, frames)
    {second, second_digests} = Replay.run_with_digests(initial, frames)

    assert first_digests == second_digests
    assert Replay.digest(first) == Replay.digest(second)
  end

  defp advance_safely(state, entity_id, obstacles, remaining) when remaining > 0 do
    previous = state.entities[entity_id]

    if is_nil(previous.destination) do
      state
    else
      advanced = Simulation.step(state)
      current = advanced.entities[entity_id]

      assert Geometry.walkable_segment?(previous.position, current.position, obstacles)
      refute Enum.any?(advanced.events, &(&1.type == "navigation_blocked"))

      advance_safely(advanced, entity_id, obstacles, remaining - 1)
    end
  end

  defp advance_safely(_state, _entity_id, _obstacles, 0) do
    flunk("entity did not finish its obstacle-aware path")
  end

  defp accepted?(state, client_seq) do
    Enum.any?(state.events, fn event ->
      event.type == "command_result" and event.client_seq == client_seq and
        event.result == "accepted"
    end)
  end

  defp rejected?(state, client_seq, reason) do
    Enum.any?(state.events, fn event ->
      event.type == "command_result" and event.client_seq == client_seq and
        event.result == "rejected" and event.reason == reason
    end)
  end

  defp command!(params) do
    assert {:ok, command} = Command.new(params)
    command
  end
end
