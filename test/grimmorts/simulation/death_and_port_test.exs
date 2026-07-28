defmodule Grimmorts.Simulation.DeathAndPortTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.World.StarterZone

  test "death creates a retained corpse, sends a spirit to bind, and recovery clears half the debt" do
    {dead, player_id, corpse} = kill_level_four_player("corpse-recovery")
    spirit = dead.entities[player_id]

    assert spirit.spirit
    assert spirit.position == dead.bind_shrine
    assert spirit.xp_debt == Simulation.debt_for_level(4)
    assert corpse.position != dead.bind_shrine

    returned_spirit = %{spirit | position: corpse.position}
    dead = put_in(dead.entities[player_id], returned_spirit)

    recover =
      command!(%{
        actor_id: player_id,
        client_seq: 1,
        type: "interact",
        payload: %{"target_id" => corpse.id}
      })

    recovered = dead |> Simulation.queue(recover) |> Simulation.step()

    refute recovered.entities[player_id].spirit
    assert recovered.entities[player_id].xp_debt == div(Simulation.debt_for_level(4), 2)
    refute Map.has_key?(recovered.entities, corpse.id)
  end

  test "resurrection returns the player at the corpse and clears eighty percent of debt" do
    {dead, player_id, corpse} = kill_level_four_player("resurrection")

    cleric =
      StarterZone.player(9100, %{
        name: "Solace",
        class_id: "cleric",
        position: corpse.position
      })

    resurrect =
      command!(%{
        actor_id: cleric.id,
        client_seq: 1,
        type: "cast_ability",
        payload: %{"ability_id" => "return_soul", "target_id" => corpse.id}
      })

    raised =
      dead
      |> Simulation.add_entity(cleric)
      |> Simulation.queue(resurrect)
      |> Simulation.step()

    refute raised.entities[player_id].spirit
    assert raised.entities[player_id].position == corpse.position
    assert raised.entities[player_id].xp_debt == 40
    refute Map.has_key?(raised.entities, corpse.id)
  end

  test "an unrecovered corpse moves to the bind shrine after thirty minutes" do
    {dead, _player_id, corpse} = kill_level_four_player("corpse-fallback")
    almost_due = put_in(dead.entities[corpse.id].corpse_move_tick, dead.tick + 1)
    moved = Simulation.step(almost_due)

    assert moved.entities[corpse.id].position == moved.bind_shrine
    assert is_nil(moved.entities[corpse.id].corpse_move_tick)

    assert Enum.any?(moved.events, fn event ->
             event.type == "corpse_moved_to_shrine" and event.corpse_id == corpse.id
           end)
  end

  test "future experience services debt before progression" do
    state = StarterZone.build("xp-debt")
    player = StarterZone.player(9001, %{name: "Aster", xp: 10, xp_debt: 75})
    state = Simulation.add_entity(state, player)

    partial = Simulation.grant_xp(state, player.id, 50)
    assert partial.entities[player.id].xp_debt == 25
    assert partial.entities[player.id].xp == 10

    paid = Simulation.grant_xp(partial, player.id, 40)
    assert paid.entities[player.id].xp_debt == 0
    assert paid.entities[player.id].xp == 25
  end

  test "an unlocked ten-second group port moves only eligible nearby party members" do
    state = StarterZone.build("group-port")

    caster =
      StarterZone.player(9001, %{
        name: "Aster",
        class_id: "wizard",
        group_id: "party",
        position: %{x: 0, z: 29_200},
        unlocked_anchors: ["lanternwatch", "ashen_hollow"]
      })

    nearby =
      StarterZone.player(9002, %{
        name: "Bram",
        group_id: "party",
        position: %{x: 200, z: 29_200}
      })

    too_far =
      StarterZone.player(9003, %{
        name: "Cinder",
        group_id: "party",
        position: %{x: 2_000, z: 29_200}
      })

    outsider =
      StarterZone.player(9004, %{
        name: "Dawn",
        group_id: "other",
        position: %{x: 100, z: 29_200}
      })

    port =
      command!(%{
        actor_id: caster.id,
        client_seq: 1,
        type: "cast_ability",
        payload: %{"ability_id" => "ley_step", "anchor" => "ashen_hollow"}
      })

    channeling =
      %{state | entities: Map.new([caster, nearby, too_far, outsider], &{&1.id, &1})}
      |> Simulation.queue(port)
      |> Simulation.step()

    assert channeling.entities[caster.id].port_channel.completes_at == channeling.tick + 200

    ported = Enum.reduce(1..200, channeling, fn _, acc -> Simulation.step(acc) end)
    anchor = state.anchors["ashen_hollow"]

    assert ported.entities[caster.id].position == anchor
    assert ported.entities[nearby.id].position == anchor
    assert ported.entities[too_far.id].position == too_far.position
    assert ported.entities[outsider.id].position == outsider.position
  end

  test "an omitted port destination chooses the farthest valid unlocked anchor" do
    state = StarterZone.build("default-group-port")

    for {position, expected_anchor} <- [
          {state.anchors["lanternwatch"], "ashen_hollow"},
          {state.anchors["ashen_hollow"], "lanternwatch"}
        ] do
      caster =
        StarterZone.player(9001, %{
          name: "Aster",
          class_id: "wizard",
          position: position,
          unlocked_anchors: ["not-a-zone-anchor", "lanternwatch", "ashen_hollow"]
        })

      port =
        command!(%{
          actor_id: caster.id,
          client_seq: 1,
          type: "cast_ability",
          payload: %{"ability_id" => "ley_step"}
        })

      channeling =
        %{state | entities: %{caster.id => caster}}
        |> Simulation.queue(port)
        |> Simulation.step()

      assert channeling.entities[caster.id].port_channel.anchor == expected_anchor

      assert Enum.any?(channeling.events, fn event ->
               event.type == "port_started" and event.anchor == expected_anchor
             end)
    end
  end

  test "an explicit port destination remains authoritative even when it is nearer" do
    state = StarterZone.build("explicit-group-port")

    caster =
      StarterZone.player(9001, %{
        name: "Aster",
        class_id: "wizard",
        position: state.anchors["lanternwatch"],
        unlocked_anchors: ["lanternwatch", "ashen_hollow"]
      })

    port =
      command!(%{
        actor_id: caster.id,
        client_seq: 1,
        type: "cast_ability",
        payload: %{"ability_id" => "ley_step", "anchor" => "lanternwatch"}
      })

    channeling =
      %{state | entities: %{caster.id => caster}}
      |> Simulation.queue(port)
      |> Simulation.step()

    assert channeling.entities[caster.id].port_channel.anchor == "lanternwatch"
  end

  test "locked anchors reject and damage interrupts an active channel" do
    state = StarterZone.build("port-interrupt")

    caster =
      StarterZone.player(9001, %{
        name: "Aster",
        class_id: "wizard",
        position: %{x: 0, z: 0},
        unlocked_anchors: ["lanternwatch"]
      })

    locked =
      command!(%{
        actor_id: caster.id,
        client_seq: 1,
        type: "cast_ability",
        payload: %{"ability_id" => "ley_step", "anchor" => "ashen_hollow"}
      })

    rejected =
      %{state | entities: %{caster.id => caster}}
      |> Simulation.queue(locked)
      |> Simulation.step()

    assert Enum.any?(rejected.events, &(&1[:reason] == "anchor_locked"))

    caster = %{caster | unlocked_anchors: ["lanternwatch", "ashen_hollow"]}
    hostile = %{state.entities[1_001] | class_id: "rogue", position: caster.position}
    begin_port = %{locked | client_seq: 2}

    channeling =
      %{state | entities: %{caster.id => caster, hostile.id => hostile}}
      |> Simulation.queue(begin_port)
      |> Simulation.step()

    strike =
      command!(%{
        actor_id: hostile.id,
        client_seq: 1,
        type: "cast_ability",
        payload: %{"ability_id" => "quick_cut", "target_id" => caster.id}
      })

    interrupted = channeling |> Simulation.queue(strike) |> Simulation.step()

    assert is_nil(interrupted.entities[caster.id].port_channel)

    assert Enum.any?(interrupted.events, fn event ->
             event.type == "port_interrupted" and event.reason == "damage"
           end)
  end

  defp kill_level_four_player(instance_id) do
    state = StarterZone.build(instance_id)
    npc = %{state.entities[1_001] | position: %{x: 0, z: 0}, target_id: 9001}

    player =
      StarterZone.player(9001, %{
        name: "Aster",
        level: 4,
        position: %{x: 0, z: 0}
      })
      |> Map.put(:hp, 1)

    dead =
      %{state | entities: %{npc.id => npc, player.id => player}}
      |> Simulation.step()

    corpse =
      dead.entities
      |> Map.values()
      |> Enum.find(&(&1.kind == :corpse))

    assert corpse
    {dead, player.id, corpse}
  end

  defp command!(params) do
    assert {:ok, command} = Command.new(params)
    command
  end
end
