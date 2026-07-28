defmodule Grimmorts.Simulation.GameplayContractTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Content
  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.Simulation.Entity
  alias Grimmorts.World.StarterZone

  test "SelectTarget is selection-only while BasicAttack establishes a moving attack intent" do
    state = StarterZone.build("command-contract")

    npc = %{
      state.entities[1_001]
      | position: %{x: 500, z: 29_200},
        spawn_position: %{x: 500, z: 29_200},
        aggressive: true,
        next_attack_tick: 100_000
    }

    player = StarterZone.player(9_001, %{name: "Aster", position: %{x: 0, z: 29_200}})
    state = %{state | entities: %{npc.id => npc, player.id => player}, obstacles: []}

    selected =
      state
      |> Simulation.queue(command!(player.id, 1, "select_target", %{"target_id" => npc.id}))
      |> Simulation.step()

    assert selected.entities[player.id].target_id == npc.id
    assert is_nil(selected.entities[player.id].attack_target_id)
    assert is_nil(selected.entities[player.id].destination)
    assert selected.entities[npc.id].hp == npc.hp

    attacking =
      selected
      |> Simulation.queue(command!(player.id, 2, "basic_attack", %{"target_id" => npc.id}))
      |> Simulation.step()

    assert attacking.entities[player.id].attack_target_id == npc.id
    assert attacking.entities[player.id].destination

    resolved = Enum.reduce(1..120, attacking, fn _, acc -> Simulation.step(acc) end)
    assert resolved.entities[player.id].position.x > player.position.x
    assert resolved.entities[npc.id].hp < npc.hp
  end

  test "all four abilities for all seven classes resolve with their declared targeting contract" do
    for class <- Content.list("classes"), ability <- class["abilities"] do
      state = ability_state(class["id"], ability)

      payload =
        %{"ability_id" => ability["id"]}
        |> ability_payload(ability, state)

      result =
        state
        |> Simulation.queue(command!(9_001, 1, "cast_ability", payload))
        |> Simulation.step()

      accepted? =
        Enum.any?(result.events, fn event ->
          (event.type == "ability_cast" and event.ability_id == ability["id"]) or
            (event.type == "port_started" and event.ability_id == ability["id"])
        end)

      assert accepted?,
             "#{class["id"]}.#{ability["id"]} did not satisfy #{ability["targeting"]} targeting: #{inspect(result.events)}"

      assert result.entities[9_001].resource == 100 - ability["resource_cost"]
      assert result.entities[9_001].cooldowns[ability["id"]] == 1 + ability["cooldown_ticks"]
    end
  end

  test "NPC death emits a durable reward handoff payload for loot and coin" do
    state = StarterZone.build("reward-events")

    npc = %{
      state.entities[1_001]
      | hp: 1,
        position: %{x: 7_400, z: 41_400},
        aggressive: true,
        next_attack_tick: 100_000
    }

    player =
      StarterZone.player(9_001, %{
        durable_id: "00000000-0000-0000-0000-000000000001",
        name: "Aster",
        class_id: "rogue",
        group_id: "00000000-0000-0000-0000-000000000010",
        position: npc.position
      })

    defeated =
      %{state | entities: %{npc.id => npc, player.id => player}, obstacles: []}
      |> Simulation.queue(
        command!(player.id, 1, "cast_ability", %{
          "ability_id" => "quick_cut",
          "target_id" => npc.id
        })
      )
      |> Simulation.step()

    reward = Enum.find(defeated.events, &(&1.type == "npc_defeated"))
    assert reward
    assert reward.npc_id == "ash_gnawer"
    assert reward.loot_table_id == "ash_gnawer"
    assert reward.killer_id == player.id
    assert reward.eligible_entity_ids == [player.id]
    assert reward.eligible_character_ids == [player.durable_id]
    assert reward.coin == npc.coin
    assert reward.kill_id == "reward-events:1001:1:1"
  end

  test "hostility, range, cooldown, and resource validation reject without consuming ability state" do
    state = StarterZone.build("ability-rejections")
    actor = StarterZone.player(9_001, %{name: "Aster", class_id: "wizard", group_id: "party"})
    ally = StarterZone.player(9_002, %{name: "Ally", group_id: "party"})

    npc = %{
      state.entities[1_001]
      | position: actor.position,
        spawn_position: actor.position,
        aggressive: true,
        next_attack_tick: 100_000
    }

    state = %{
      state
      | entities: %{actor.id => actor, ally.id => ally, npc.id => npc},
        obstacles: []
    }

    friendly_attack =
      state
      |> Simulation.queue(command!(actor.id, 1, "basic_attack", %{"target_id" => ally.id}))
      |> Simulation.step()

    assert rejected?(friendly_attack, 1, "invalid_target")
    assert is_nil(friendly_attack.entities[actor.id].attack_target_id)

    out_of_range =
      friendly_attack
      |> Simulation.queue(
        command!(actor.id, 2, "cast_ability", %{
          "ability_id" => "starfall",
          "x" => actor.position.x + 5_000,
          "z" => actor.position.z
        })
      )
      |> Simulation.step()

    assert rejected?(out_of_range, 2, "invalid_ground_target")
    assert out_of_range.entities[actor.id].resource == actor.resource
    refute Map.has_key?(out_of_range.entities[actor.id].cooldowns, "starfall")

    first_cast =
      out_of_range
      |> Simulation.queue(
        command!(actor.id, 3, "cast_ability", %{
          "ability_id" => "ember_bolt",
          "target_id" => npc.id
        })
      )
      |> Simulation.step()

    cooldown =
      first_cast
      |> Simulation.queue(
        command!(actor.id, 4, "cast_ability", %{
          "ability_id" => "ember_bolt",
          "target_id" => npc.id
        })
      )
      |> Simulation.step()

    assert rejected?(cooldown, 4, "cooldown")

    exhausted = put_in(cooldown.entities[actor.id].resource, 0)

    no_resource =
      exhausted
      |> Simulation.queue(
        command!(actor.id, 5, "cast_ability", %{
          "ability_id" => "frost_bind",
          "target_id" => npc.id
        })
      )
      |> Simulation.step()

    assert rejected?(no_resource, 5, "insufficient_resource")
  end

  test "a four-hero level-two party defeats a normal camp enemy in thirty to sixty seconds" do
    state = StarterZone.build("balance")

    npc = %{
      state.entities[1_001]
      | aggressive: true,
        position: %{x: 0, z: 29_200},
        spawn_position: %{x: 0, z: 29_200},
        next_attack_tick: 100_000
    }

    classes = ~w(vanguard rogue ranger wizard)

    players =
      classes
      |> Enum.with_index(9_001)
      |> Enum.map(fn {class_id, id} ->
        StarterZone.player(id, %{
          name: "#{class_id}-#{id}",
          class_id: class_id,
          level: 2,
          group_id: "party",
          position: npc.position
        })
      end)

    state = %{state | entities: Map.new([npc | players], &{&1.id, &1}), obstacles: []}

    state =
      Enum.reduce(players, state, fn player, acc ->
        Simulation.queue(acc, command!(player.id, 1, "basic_attack", %{"target_id" => npc.id}))
      end)

    {ticks, defeated} = run_balanced_fight(state, npc.id, players, 0, %{})
    assert defeated.entities[npc.id].dead
    assert ticks >= 600
    assert ticks <= 1_200
  end

  defp ability_state(class_id, ability) do
    state = StarterZone.build("ability-#{class_id}-#{ability["id"]}")
    position = %{x: 7_400, z: 41_400}

    actor =
      StarterZone.player(9_001, %{
        name: "Caster",
        class_id: class_id,
        group_id: "party",
        position: position,
        unlocked_anchors: ["lanternwatch", "ashen_hollow"]
      })
      |> Map.put(:target_id, 1_001)

    ally =
      StarterZone.player(9_002, %{
        name: "Ally",
        group_id: "party",
        position: position
      })
      |> Map.put(:hp, 20)
      |> Map.put(:resource, 0)
      |> Map.put(:statuses, %{"rooted" => 100})

    owner = %{ally | id: 9_003, name: "Fallen", spirit: true}

    corpse = %Entity{
      id: 10_001,
      kind: :corpse,
      name: "Fallen's corpse",
      position: position,
      max_hp: 1,
      hp: 1,
      corpse_owner_id: owner.id
    }

    npc = %{
      state.entities[1_001]
      | position: position,
        spawn_position: position,
        aggressive: true,
        next_attack_tick: 100_000
    }

    %{state | entities: Map.new([actor, ally, owner, corpse, npc], &{&1.id, &1}), obstacles: []}
  end

  defp ability_payload(payload, %{"targeting" => "ground", "effect" => "guard"}, state) do
    actor = state.entities[9_001]
    Map.merge(payload, %{"x" => actor.position.x, "z" => actor.position.z})
  end

  defp ability_payload(payload, %{"targeting" => "ground"}, state) do
    npc = state.entities[1_001]
    Map.merge(payload, %{"x" => npc.position.x, "z" => npc.position.z})
  end

  defp ability_payload(payload, %{"targeting" => "self", "effect" => "group_port"}, _state) do
    Map.put(payload, "anchor", "lanternwatch")
  end

  defp ability_payload(payload, %{"targeting" => "self"}, _state), do: payload

  defp ability_payload(payload, %{"effect" => "resurrect"}, _state) do
    Map.put(payload, "target_id", 10_001)
  end

  defp ability_payload(payload, %{"effect" => effect}, _state)
       when effect in ["heal", "heal_over_time", "cleanse", "guard", "restore_resource"] do
    Map.put(payload, "target_id", 9_002)
  end

  defp ability_payload(payload, _ability, _state), do: Map.put(payload, "target_id", 1_001)

  defp run_balanced_fight(state, npc_id, players, ticks, sequences) when ticks < 1_400 do
    if state.entities[npc_id].dead do
      {ticks, state}
    else
      {state, sequences} =
        Enum.reduce(players, {state, sequences}, fn original, {acc, seqs} ->
          player = acc.entities[original.id]
          [ability | _rest] = Content.fetch!("classes", player.class_id)["abilities"]
          ready? = Map.get(player.cooldowns, ability["id"], 0) <= acc.tick

          if ready? and player.resource >= ability["resource_cost"] do
            sequence = Map.get(seqs, player.id, 1) + 1

            {
              Simulation.queue(
                acc,
                command!(player.id, sequence, "cast_ability", %{
                  "ability_id" => ability["id"],
                  "target_id" => npc_id
                })
              ),
              Map.put(seqs, player.id, sequence)
            }
          else
            {acc, seqs}
          end
        end)

      run_balanced_fight(Simulation.step(state), npc_id, players, ticks + 1, sequences)
    end
  end

  defp run_balanced_fight(state, _npc_id, _players, ticks, _sequences), do: {ticks, state}

  defp command!(actor_id, client_seq, type, payload) do
    assert {:ok, command} =
             Command.new(%{
               actor_id: actor_id,
               client_seq: client_seq,
               type: type,
               payload: payload
             })

    command
  end

  defp rejected?(state, client_seq, reason) do
    Enum.any?(state.events, fn event ->
      event.type == "command_result" and event.client_seq == client_seq and
        event.result == "rejected" and event.reason == reason
    end)
  end
end
