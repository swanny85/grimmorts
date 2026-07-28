defmodule Grimmorts.Simulation.QuestWorldTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.World.StarterZone

  @character_id "00000000-0000-0000-0000-000000000101"

  test "starter content materializes a selectable, interactable, non-hostile Road Warden" do
    state = StarterZone.build("road-warden")
    warden = state.entities[1_008]

    assert warden.npc_id == "road_warden"
    assert warden.interaction_id == "road_warden"
    refute warden.aggressive

    player =
      StarterZone.player(9_001, %{
        durable_id: @character_id,
        name: "Aster",
        position: warden.position
      })

    state = %{state | entities: %{warden.id => warden, player.id => player}, obstacles: []}

    selected =
      state
      |> Simulation.queue(command!(player.id, 1, "select_target", %{"target_id" => warden.id}))
      |> Simulation.step()

    assert selected.entities[player.id].target_id == warden.id

    rejected =
      selected
      |> Simulation.queue(command!(player.id, 2, "basic_attack", %{"target_id" => warden.id}))
      |> Simulation.step()

    assert Enum.any?(rejected.events, fn event ->
             event.type == "command_result" and event.client_seq == 2 and
               event.reason == "invalid_target"
           end)

    assert rejected.entities[warden.id].hp == warden.hp
  end

  test "starter town materializes passive vendor and hireling recruiter interaction seams" do
    state = StarterZone.build("town-services")
    vendor = state.entities[1_010]
    recruiter = state.entities[1_011]

    assert vendor.npc_id == "briarwatch_provisioner"
    assert vendor.interaction_id == "vendor"
    refute vendor.aggressive

    assert recruiter.npc_id == "briarwatch_recruiter"
    assert recruiter.interaction_id == "hireling_recruiter"
    refute recruiter.aggressive
  end

  test "valid Road Warden interaction emits the speak objective exactly once per player" do
    state = StarterZone.build("quest-speak")
    warden = state.entities[1_008]

    player =
      StarterZone.player(9_001, %{
        durable_id: @character_id,
        name: "Aster",
        position: warden.position
      })

    state = %{state | entities: %{warden.id => warden, player.id => player}, obstacles: []}
    first = interact(state, player.id, warden.id, 1)

    objective = Enum.find(first.events, &(&1.type == "quest_objective"))
    assert objective.character_id == @character_id
    assert objective.actor_id == player.id
    assert objective.entity_id == warden.id
    assert objective.objective == "speak"
    assert objective.target == "road_warden"
    assert objective.server_tick == 1

    assert objective.event_key ==
             "quest-objective:#{@character_id}:speak:road_warden"

    assert "speak:road_warden" in first.entities[player.id].quest_objectives

    second = interact(first, player.id, warden.id, 2)
    refute Enum.any?(second.events, &(&1.type == "quest_objective"))
  end

  test "entering the broad Moss Bridge area discovers it and emits once" do
    state = StarterZone.build("quest-discover")

    player =
      StarterZone.player(9_001, %{
        durable_id: @character_id,
        name: "Aster",
        position: %{x: 3_999, z: 34_000}
      })

    move =
      command!(player.id, 1, "move_to", %{
        "x" => 4_010,
        "z" => 34_000
      })

    entered =
      %{state | entities: %{player.id => player}, obstacles: []}
      |> Simulation.queue(move)
      |> Simulation.step()

    objective = Enum.find(entered.events, &(&1.type == "quest_objective"))
    assert objective.character_id == @character_id
    assert objective.actor_id == player.id
    assert objective.entity_id == player.id
    assert objective.objective == "discover"
    assert objective.target == "moss_bridge"
    assert objective.server_tick == 1

    assert objective.event_key ==
             "quest-objective:#{@character_id}:discover:moss_bridge"

    assert entered.entities[player.id].discovered_areas == ["moss_bridge"]
    assert "discover:moss_bridge" in entered.entities[player.id].quest_objectives

    still_inside = Simulation.step(entered)
    refute Enum.any?(still_inside.events, &(&1.type == "quest_objective"))
  end

  test "interacting with the remote Ashen Hollow ring unlocks it exactly once" do
    state = StarterZone.build("anchor-unlock")
    anchor = state.entities[1_009]

    assert anchor.kind == :anchor
    assert anchor.anchor_id == "ashen_hollow"
    assert anchor.interaction_id == "port_anchor"
    assert anchor.position == state.anchors["ashen_hollow"]

    player =
      StarterZone.player(9_001, %{
        durable_id: @character_id,
        name: "Aster",
        position: anchor.position
      })

    state = %{state | entities: %{anchor.id => anchor, player.id => player}, obstacles: []}

    selected =
      state
      |> Simulation.queue(command!(player.id, 1, "select_target", %{"target_id" => anchor.id}))
      |> Simulation.step()

    assert selected.entities[player.id].target_id == anchor.id

    first = interact(selected, player.id, anchor.id, 2)
    unlock = Enum.find(first.events, &(&1.type == "anchor_unlocked"))

    assert unlock.character_id == @character_id
    assert unlock.actor_id == player.id
    assert unlock.entity_id == anchor.id
    assert unlock.anchor_id == "ashen_hollow"
    assert unlock.server_tick == 2
    assert unlock.event_key == "anchor-unlock:#{@character_id}:ashen_hollow"
    assert first.entities[player.id].unlocked_anchors == ["ashen_hollow", "lanternwatch"]
    refute Enum.any?(first.events, &(&1.type == "quest_objective"))

    second = interact(first, player.id, anchor.id, 3)
    refute Enum.any?(second.events, &(&1.type == "anchor_unlocked"))
  end

  defp interact(state, player_id, target_id, sequence) do
    state
    |> Simulation.queue(command!(player_id, sequence, "interact", %{"target_id" => target_id}))
    |> Simulation.step()
  end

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
end
