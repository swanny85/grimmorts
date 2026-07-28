defmodule Grimmorts.Simulation.ReplayTest do
  use ExUnit.Case, async: false
  use ExUnitProperties

  alias Grimmorts.Simulation.Command
  alias Grimmorts.Simulation.Replay
  alias Grimmorts.Simulation.RNG
  alias Grimmorts.World.StarterZone

  test "the same seed and command frames produce an identical tick-by-tick replay" do
    initial = combat_state(7_919)

    frames = [
      [
        command!(%{
          actor_id: 9001,
          client_seq: 1,
          type: "basic_attack",
          payload: %{"target_id" => 1_001}
        })
      ]
      | List.duplicate([], 80)
    ]

    {first, first_digests} = Replay.run_with_digests(initial, frames)
    {second, second_digests} = Replay.run_with_digests(initial, frames)

    assert first_digests == second_digests
    assert Replay.digest(first) == Replay.digest(second)
  end

  test "changing the explicit seed changes combat replay without changing commands" do
    frames = [
      [
        command!(%{
          actor_id: 9001,
          client_seq: 1,
          type: "basic_attack",
          payload: %{"target_id" => 1_001}
        })
      ]
    ]

    first = combat_state(1) |> Replay.run(frames)
    second = combat_state(2) |> Replay.run(frames)

    refute Replay.digest(first) == Replay.digest(second)
  end

  property "explicit RNG is deterministic and bounded" do
    check all(seed <- non_negative_integer(), upper_bound <- integer(1..10_000)) do
      assert RNG.uniform(seed, upper_bound) == RNG.uniform(seed, upper_bound)
      {value, next_seed} = RNG.uniform(seed, upper_bound)
      assert value >= 0
      assert value < upper_bound
      assert next_seed >= 0
    end
  end

  defp combat_state(seed) do
    state = StarterZone.build("replay")
    npc = %{state.entities[1_001] | position: %{x: 0, z: 0}}
    player = StarterZone.player(9001, %{name: "Aster", position: %{x: 0, z: 0}})
    %{state | rng_state: seed, entities: %{npc.id => npc, player.id => player}, obstacles: []}
  end

  defp command!(params) do
    assert {:ok, command} = Command.new(params)
    command
  end
end
