defmodule Grimmorts.Simulation.CampTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.Simulation.Entity
  alias Grimmorts.World.StarterZone

  test "a visible linked camp member answers a social call while lull and walls isolate others" do
    state = StarterZone.build("camp-social")

    caller = npc(101, %{x: 0, z: 0}, "camp_a")
    assistant = %{npc(102, %{x: 500, z: 0}, "camp_a") | aggressive: false}

    lulled =
      %{npc(103, %{x: 0, z: -500}, "camp_a") | aggressive: false, statuses: %{"lulled" => 100}}

    behind_wall = %{npc(104, %{x: -500, z: 0}, "camp_a") | aggressive: false}
    other_camp = %{npc(105, %{x: 300, z: 0}, "camp_b") | aggressive: false}

    player =
      StarterZone.player(9001, %{
        name: "Aster",
        position: %{x: 0, z: 500},
        group_id: "party"
      })

    state = %{
      state
      | tick: 3,
        entities:
          Map.new([caller, assistant, lulled, behind_wall, other_camp, player], &{&1.id, &1}),
        obstacles: [%{min_x: -300, max_x: -200, min_z: -100, max_z: 100}]
    }

    advanced = Simulation.step(state)

    assert advanced.entities[101].target_id == player.id
    assert advanced.entities[102].target_id == player.id
    assert is_nil(advanced.entities[103].target_id)
    assert is_nil(advanced.entities[104].target_id)
    assert is_nil(advanced.entities[105].target_id)

    assert Enum.any?(advanced.events, fn event ->
             event.type == "social_call" and event.assistant_ids == [102]
           end)
  end

  test "an idle aggressive camp NPC follows its deterministic patrol" do
    state = StarterZone.build("camp-patrol")

    patroller =
      npc(201, %{x: 0, z: 0}, "patrol")
      |> Map.put(:patrol_points, [%{x: 400, z: 0}, %{x: 400, z: 400}])

    state = %{
      state
      | tick: 3,
        entities: %{patroller.id => patroller},
        obstacles: [],
        bounds: %{min_x: -1_000, max_x: 1_000, min_z: -1_000, max_z: 1_000}
    }

    patrolling = Simulation.step(state)

    assert patrolling.entities[201].patrol_index == 1
    assert patrolling.entities[201].destination == %{x: 400, z: 0}

    moved = Enum.reduce(1..10, patrolling, fn _, acc -> Simulation.step(acc) end)
    assert moved.entities[201].position.x > 0
  end

  test "a defeated camp NPC respawns at its home with combat state cleared" do
    state = StarterZone.build("camp-respawn")
    npc = %{state.entities[1_001] | hp: 1}

    player =
      StarterZone.player(9001, %{
        name: "Cinder",
        class_id: "rogue",
        position: npc.position
      })

    attack =
      command!(%{
        actor_id: player.id,
        client_seq: 1,
        type: "cast_ability",
        payload: %{"ability_id" => "quick_cut", "target_id" => npc.id}
      })

    dead =
      %{state | entities: %{npc.id => npc, player.id => player}}
      |> Simulation.queue(attack)
      |> Simulation.step()

    assert dead.entities[npc.id].dead
    assert dead.entities[npc.id].respawn_tick == dead.tick + 600

    respawned = Enum.reduce(1..600, dead, fn _, acc -> Simulation.step(acc) end)
    refute respawned.entities[npc.id].dead
    assert respawned.entities[npc.id].position == npc.spawn_position
    assert respawned.entities[npc.id].threat == %{}
  end

  defp npc(id, position, assist_group) do
    %Entity{
      id: id,
      kind: :npc,
      name: "Camp watcher #{id}",
      position: position,
      spawn_position: position,
      hp: 100,
      max_hp: 100,
      aggressive: true,
      assist_group: assist_group,
      aggro_radius: 700,
      assist_radius: 800,
      leash_radius: 2_000,
      speed_per_tick: 9
    }
  end

  defp command!(params) do
    assert {:ok, command} = Command.new(params)
    command
  end
end
