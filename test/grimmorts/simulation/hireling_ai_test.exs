defmodule Grimmorts.Simulation.HirelingAITest do
  use ExUnit.Case, async: false

  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.World.StarterZone

  test "only a human in the hireling's party can issue a tactical order" do
    state = StarterZone.build("hireling-orders")
    leader = StarterZone.player(9001, %{name: "Aster", group_id: "party"})

    hireling =
      StarterZone.hireling(9002, %{
        name: "Bram",
        class_id: "vanguard",
        group_id: "party",
        commander_id: leader.id
      })

    outsider = StarterZone.player(9003, %{name: "Other", group_id: "other"})

    accepted =
      command!(%{
        actor_id: leader.id,
        client_seq: 1,
        type: "hireling_order",
        payload: %{"hireling_id" => hireling.id, "order" => "hold"}
      })

    rejected =
      command!(%{
        actor_id: outsider.id,
        client_seq: 1,
        type: "hireling_order",
        payload: %{"hireling_id" => hireling.id, "order" => "retreat"}
      })

    ordered =
      %{state | entities: Map.new([leader, hireling, outsider], &{&1.id, &1})}
      |> Simulation.queue(accepted)
      |> Simulation.queue(rejected)
      |> Simulation.step()

    assert ordered.entities[hireling.id].ai_order == "hold"

    assert Enum.any?(ordered.events, fn event ->
             event.type == "command_result" and event.actor_id == outsider.id and
               event.reason == "invalid_hireling_order"
           end)
  end

  test "healer AI deterministically restores the most injured party member" do
    state = StarterZone.build("hireling-healer")
    leader = StarterZone.player(9001, %{name: "Aster", group_id: "party"})
    wounded = %{StarterZone.player(9002, %{name: "Bram", group_id: "party"}) | hp: 20}

    healer =
      StarterZone.hireling(9003, %{
        name: "Mender",
        class_id: "cleric",
        group_id: "party",
        commander_id: leader.id,
        position: leader.position,
        ai_order: "assist"
      })

    state = %{
      state
      | tick: 3,
        entities: Map.new([leader, wounded, healer], &{&1.id, &1})
    }

    healed = Simulation.step(state)

    assert healed.entities[wounded.id].hp > wounded.hp
    assert healed.entities[leader.id].hp == leader.hp

    assert Enum.any?(healed.events, fn event ->
             event.type == "hireling_action" and event.action == "heal" and
               event.target_id == wounded.id
           end)
  end

  test "crowd-control order mezzes a deterministic add but leaves the party's primary target active" do
    state = StarterZone.build("hireling-crowd-control")
    leader = StarterZone.player(9001, %{name: "Aster", group_id: "party"})

    primary = %{
      state.entities[1_001]
      | position: leader.position,
        spawn_position: leader.position,
        target_id: leader.id
    }

    add = %{
      state.entities[1_002]
      | position: leader.position,
        spawn_position: leader.position,
        target_id: leader.id
    }

    leader = %{leader | target_id: primary.id}

    controller =
      StarterZone.hireling(9002, %{
        name: "Sil",
        class_id: "enchanter",
        group_id: "party",
        commander_id: leader.id,
        position: leader.position,
        ai_order: "crowd_control"
      })

    state = %{
      state
      | tick: 3,
        obstacles: [],
        entities: Map.new([leader, controller, primary, add], &{&1.id, &1})
    }

    controlled = Simulation.step(state)

    refute Map.has_key?(controlled.entities[primary.id].statuses, "mezzed")
    assert Map.has_key?(controlled.entities[add.id].statuses, "mezzed")
    assert is_nil(controlled.entities[add.id].target_id)
  end

  defp command!(params) do
    assert {:ok, command} = Command.new(params)
    command
  end
end
