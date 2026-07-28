defmodule Grimmorts.QuestsTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Characters.Character
  alias Grimmorts.Quests
  alias Grimmorts.Repo

  test "new characters begin the ordered five-quest chain at First Steps" do
    scope = user_scope_fixture()
    character = character_fixture(scope)

    assert [
             %{
               quest_key: "first_steps",
               status: "active",
               objectives: %{
                 "current" => 0,
                 "required" => 1,
                 "objective" => "speak",
                 "target" => "road_warden"
               }
             }
           ] = Quests.list_progress(scope, character.id)
  end

  test "authoritative objective events reward and unlock the next quest exactly once" do
    scope = user_scope_fixture()
    character = character_fixture(scope)

    event = %{
      type: "quest_objective",
      event_key: "gloamreach-1:#{character.id}:speak:road_warden:41",
      character_id: character.id,
      objective: "speak",
      target: "road_warden",
      server_tick: 41
    }

    assert {:ok, :processed, result} = Quests.process_objective_event(event)
    assert Enum.map(result.completed, & &1["id"]) == ["first_steps"]

    assert {:ok, :already_processed, replay} =
             Quests.process_objective_event(event)

    assert replay.completed == []

    character_after = Repo.get!(Character, character.id)
    assert character_after.coin == 10
    assert character_after.experience == 25

    assert Enum.map(Quests.list_progress(scope, character.id), &{&1.quest_key, &1.status}) ==
             [{"first_steps", "completed"}, {"the_safe_road", "active"}]

    assert {:ok, :processed, discovery} =
             Quests.process_objective_event(%{
               type: "quest_objective",
               event_key: "gloamreach-1:#{character.id}:discover:moss_bridge:92",
               character_id: character.id,
               objective: "discover",
               target: "moss_bridge",
               server_tick: 92
             })

    assert Enum.map(discovery.completed, & &1["id"]) == ["the_safe_road"]

    progressed = Repo.get!(Character, character.id)
    assert progressed.coin == 24
    assert progressed.experience == 60

    assert Enum.map(Quests.list_progress(scope, character.id), &{&1.quest_key, &1.status}) ==
             [
               {"first_steps", "completed"},
               {"the_safe_road", "completed"},
               {"beyond_the_lanterns", "active"}
             ]
  end

  test "personal loot advances only the currently unlocked tutorial quest" do
    scope = user_scope_fixture()
    character = character_fixture(scope)

    assert {:ok, :processed, _result} =
             Quests.process_objective_event(%{
               type: "quest_objective",
               event_key: "quest-chain:speak",
               character_id: character.id,
               objective: "speak",
               target: "road_warden",
               server_tick: 1
             })

    assert {:ok, :processed, _result} =
             Quests.process_objective_event(%{
               type: "quest_objective",
               event_key: "quest-chain:discover",
               character_id: character.id,
               objective: "discover",
               target: "moss_bridge",
               server_tick: 2
             })

    assert {:ok, :processed, result} =
             Quests.process_objective_event(%{
               type: "quest_objective",
               event_key: "quest-chain:personal-loot",
               character_id: character.id,
               objective: "loot",
               target: "personal_loot",
               server_tick: 3
             })

    assert [%{"id" => "beyond_the_lanterns"}] = result.completed

    assert {:ok, :already_processed, replay} =
             Quests.process_objective_event(%{
               type: "quest_objective",
               event_key: "quest-chain:personal-loot",
               character_id: character.id,
               objective: "loot",
               target: "personal_loot",
               server_tick: 3
             })

    assert replay.completed == []

    assert Enum.map(Quests.list_progress(scope, character.id), &{&1.quest_key, &1.status}) ==
             [
               {"first_steps", "completed"},
               {"the_safe_road", "completed"},
               {"beyond_the_lanterns", "completed"},
               {"a_careful_pull", "active"}
             ]
  end
end
