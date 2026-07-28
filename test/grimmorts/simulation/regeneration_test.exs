defmodule Grimmorts.Simulation.RegenerationTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.Simulation.Replay
  alias Grimmorts.World.StarterZone

  test "stationary players and hirelings recover slowly while NPCs never regenerate" do
    state = StarterZone.build("rest-recovery")

    player =
      StarterZone.player(9_001, %{
        name: "Aster",
        class_id: "rogue",
        group_id: "party"
      })
      |> Map.put(:hp, 50)
      |> Map.put(:resource, 50)

    hireling =
      StarterZone.hireling(9_002, %{
        name: "Bram",
        class_id: "rogue",
        group_id: "party",
        commander_id: player.id,
        position: player.position
      })
      |> Map.put(:hp, 50)
      |> Map.put(:resource, 50)

    npc =
      state.entities[1_001]
      |> Map.put(:hp, state.entities[1_001].max_hp - 20)
      |> Map.put(:resource, 50)

    resting =
      %{state | entities: Map.new([player, hireling, npc], &{&1.id, &1})}
      |> run_empty_ticks(39)

    assert resting.entities[player.id].resting
    assert resting.entities[hireling.id].resting
    assert resting.entities[player.id].hp == 50
    assert resting.entities[player.id].resource == 50

    recovered = Simulation.step(resting)

    assert recovered.entities[player.id].hp == 51
    assert recovered.entities[player.id].resource == 51
    assert recovered.entities[hireling.id].hp == 51
    assert recovered.entities[hireling.id].resource == 51
    assert recovered.entities[npc.id].hp == npc.hp
    assert recovered.entities[npc.id].resource == npc.resource

    assert Enum.sort(
             for event <- recovered.events,
                 event.type == "regeneration",
                 do: {event.entity_id, event.mode, event.hp_restored, event.resource_restored}
           ) == [
             {player.id, "resting", 1, 1},
             {hireling.id, "resting", 1, 1}
           ]

    public_player =
      recovered
      |> Simulation.snapshot()
      |> Map.fetch!(:entities)
      |> Enum.find(&(&1.id == player.id))

    assert public_player.resting
  end

  test "a hostile action resets a ten-second recovery lockout" do
    state = StarterZone.build("combat-lockout")

    player =
      StarterZone.player(9_001, %{
        name: "Aster",
        class_id: "rogue",
        position: %{x: 0, z: 0}
      })
      |> Map.put(:hp, 50)
      |> Map.put(:resource, 50)

    npc = %{
      state.entities[1_001]
      | aggressive: true,
        position: player.position,
        spawn_position: player.position,
        next_attack_tick: 10_000
    }

    attack =
      command!(%{
        actor_id: player.id,
        client_seq: 1,
        type: "cast_ability",
        payload: %{"ability_id" => "quick_cut", "target_id" => npc.id}
      })

    engaged =
      %{state | entities: Map.new([player, npc], &{&1.id, &1}), obstacles: []}
      |> Simulation.queue(attack)
      |> Simulation.step()

    assert engaged.entities[player.id].last_combat_tick == 1
    assert engaged.entities[player.id].resource == 40

    disengaged_player = %{
      engaged.entities[player.id]
      | target_id: nil,
        attack_target_id: nil,
        destination: nil,
        path: []
    }

    waiting =
      %{engaged | entities: %{player.id => disengaged_player}}
      |> run_empty_ticks(199)

    refute waiting.entities[player.id].resting
    assert waiting.entities[player.id].hp == 50
    assert waiting.entities[player.id].resource == 40

    recovered = Simulation.step(waiting)

    assert recovered.tick == 201
    assert recovered.entities[player.id].resting
    assert recovered.entities[player.id].hp == 51
    assert recovered.entities[player.id].resource == 41
  end

  test "active combat prevents recovery even after the normal lockout duration" do
    state = StarterZone.build("active-combat")

    player =
      StarterZone.player(9_001, %{
        name: "Aster",
        position: %{x: 0, z: 0}
      })
      |> Map.put(:hp, 50)
      |> Map.put(:resource, 50)
      |> Map.put(:target_id, 1_001)
      |> Map.put(:attack_target_id, 1_001)
      |> Map.put(:next_attack_tick, 10_000)

    npc = %{
      state.entities[1_001]
      | aggressive: true,
        position: player.position,
        spawn_position: player.position,
        target_id: player.id,
        attack_target_id: player.id,
        threat: %{player.id => 1},
        next_attack_tick: 10_000
    }

    fighting =
      %{state | entities: Map.new([player, npc], &{&1.id, &1}), obstacles: []}
      |> run_empty_ticks(240)

    refute fighting.entities[player.id].resting
    assert fighting.entities[player.id].hp == 50
    assert fighting.entities[player.id].resource == 50
    refute Enum.any?(fighting.events, &(&1.type == "regeneration"))
  end

  test "travel restores only resource and does so less often than resting" do
    state = StarterZone.build("travel-recovery")
    destination = %{x: 10_000, z: 29_200}

    player =
      StarterZone.player(9_001, %{
        name: "Aster",
        position: %{x: 0, z: 29_200}
      })
      |> Map.put(:hp, 50)
      |> Map.put(:resource, 50)
      |> Map.put(:destination, destination)
      |> Map.put(:path, [destination])

    travelling =
      %{state | entities: %{player.id => player}}
      |> run_empty_ticks(100)

    refute travelling.entities[player.id].resting
    assert travelling.entities[player.id].hp == 50
    assert travelling.entities[player.id].resource == 51

    assert Enum.any?(travelling.events, fn event ->
             event.type == "regeneration" and event.mode == "travel" and
               event.hp_restored == 0 and event.resource_restored == 1
           end)

    stopped =
      put_in(
        travelling.entities[player.id],
        %{travelling.entities[player.id] | destination: nil, path: []}
      )

    waiting = run_empty_ticks(stopped, 39)
    assert waiting.entities[player.id].hp == 50

    resting = Simulation.step(waiting)
    assert resting.entities[player.id].hp == 51
    assert resting.entities[player.id].resource == 52
  end

  test "recovery transitions produce identical replay digests" do
    state = StarterZone.build("regen-replay")

    player =
      StarterZone.player(9_001, %{name: "Aster"})
      |> Map.put(:hp, 37)
      |> Map.put(:resource, 19)
      |> Map.put(:last_combat_tick, 5)

    initial = %{state | tick: 5, entities: %{player.id => player}}
    frames = List.duplicate([], 280)

    {first, first_digests} = Replay.run_with_digests(initial, frames)
    {second, second_digests} = Replay.run_with_digests(initial, frames)

    assert first_digests == second_digests
    assert Replay.digest(first) == Replay.digest(second)
    assert first.entities[player.id].hp > player.hp
    assert first.entities[player.id].resource > player.resource
  end

  defp run_empty_ticks(state, count) do
    Enum.reduce(1..count, state, fn _tick, acc -> Simulation.step(acc) end)
  end

  defp command!(params) do
    assert {:ok, command} = Command.new(params)
    command
  end
end
