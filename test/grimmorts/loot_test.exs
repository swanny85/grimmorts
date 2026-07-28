defmodule Grimmorts.LootTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Inventory.InventorySlot
  alias Grimmorts.Inventory.ItemInstance
  alias Grimmorts.Loot
  alias Grimmorts.Loot.{LootAllocation, PublicDrop}
  alias Grimmorts.Quests

  test "taking an offer stores its exact item once" do
    scope = user_scope_fixture()
    character = character_fixture(scope)

    assert {:ok, allocation} =
             Loot.offer(scope, character.id, offer_attrs("gnawer:10"))

    assert {:ok, taken} = Loot.decide(scope, character.id, allocation.id, "taken")
    assert taken.status == "taken"

    assert %InventorySlot{location: "bag_content"} =
             Repo.get_by!(InventorySlot, item_instance_id: allocation.item_instance_id)

    assert {:ok, replayed} = Loot.decide(scope, character.id, allocation.id, "taken")
    assert replayed.id == allocation.id

    assert Repo.aggregate(
             from(slot in InventorySlot,
               where: slot.item_instance_id == ^allocation.item_instance_id
             ),
             :count
           ) == 1
  end

  test "taking personal loot enqueues and completes the unlocked loot tutorial once" do
    scope = user_scope_fixture()
    character = character_fixture(scope)

    for event <- [
          %{
            type: "quest_objective",
            event_key: "loot-tutorial:speak",
            character_id: character.id,
            objective: "speak",
            target: "road_warden",
            server_tick: 1
          },
          %{
            type: "quest_objective",
            event_key: "loot-tutorial:discover",
            character_id: character.id,
            objective: "discover",
            target: "moss_bridge",
            server_tick: 2
          }
        ] do
      assert {:ok, :processed, _result} = Quests.process_objective_event(event)
    end

    assert {:ok, allocation} =
             Loot.offer(scope, character.id, offer_attrs("gnawer:loot-tutorial"))

    assert {:ok, %LootAllocation{status: "taken"}} =
             Loot.decide(scope, character.id, allocation.id, "taken")

    objective_job =
      Repo.get_by!(Oban.Job,
        worker: "Grimmorts.Quests.ObjectiveWorker"
      )

    assert objective_job.args["event_key"] == "personal-loot:#{allocation.id}"
    assert objective_job.args["event"]["objective"] == "loot"
    assert objective_job.args["event"]["target"] == "personal_loot"

    assert {:ok, :processed, result} =
             Quests.process_objective_event(objective_job.args["event"])

    assert [%{"id" => "beyond_the_lanterns"}] = result.completed

    assert Enum.map(Quests.list_progress(scope, character.id), &{&1.quest_key, &1.status}) ==
             [
               {"first_steps", "completed"},
               {"the_safe_road", "completed"},
               {"beyond_the_lanterns", "completed"},
               {"a_careful_pull", "active"}
             ]
  end

  test "leaving is immediately public, requires qualification, and expires after five minutes" do
    source_scope = user_scope_fixture()
    claimant_scope = user_scope_fixture()
    source = character_fixture(source_scope)
    claimant = character_fixture(claimant_scope)

    assert {:ok, allocation} = Loot.offer(source_scope, source.id, offer_attrs("scout:20"))
    assert {:ok, released} = Loot.decide(source_scope, source.id, allocation.id, "released")
    assert released.status == "released"

    drop = Repo.get_by!(PublicDrop, item_instance_id: allocation.item_instance_id)
    assert DateTime.diff(drop.expires_at, released.decided_at, :second) == 300

    assert {:error, :claim_qualification_required} =
             Loot.claim_public_drop(claimant_scope, claimant.id, drop.id)

    assert {:error, :not_qualified} =
             Loot.claim_public_drop(
               claimant_scope,
               claimant.id,
               drop.id,
               Map.put(claim_qualification(), :line_of_sight?, false)
             )

    assert {:ok, claimed} =
             Loot.claim_public_drop(
               claimant_scope,
               claimant.id,
               drop.id,
               claim_qualification()
             )

    assert claimed.claimed_by_character_id == claimant.id
    assert Repo.get!(ItemInstance, allocation.item_instance_id).character_id == claimant.id
  end

  test "an untouched offer auto-releases and an expired public item is removed" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    releases_at = DateTime.add(DateTime.utc_now(:microsecond), -1, :second)

    assert {:ok, allocation} =
             Loot.offer(
               scope,
               character.id,
               offer_attrs("shaman:30", %{releases_at: releases_at})
             )

    assert {:ok, %LootAllocation{status: "released"}} =
             Loot.release_due_allocation(allocation.id, DateTime.utc_now(:microsecond))

    drop = Repo.get_by!(PublicDrop, item_instance_id: allocation.item_instance_id)

    assert {:ok, :expired} =
             Loot.expire_public_drop(
               drop.id,
               DateTime.add(drop.expires_at, 1, :second)
             )

    refute Repo.get(PublicDrop, drop.id)
    refute Repo.get(ItemInstance, allocation.item_instance_id)
  end

  test "two simultaneous claims produce one durable winner" do
    source_scope = user_scope_fixture()
    first_scope = user_scope_fixture()
    second_scope = user_scope_fixture()
    source = character_fixture(source_scope)
    first = character_fixture(first_scope)
    second = character_fixture(second_scope)

    assert {:ok, allocation} = Loot.offer(source_scope, source.id, offer_attrs("embermaw:1"))
    assert {:ok, _released} = Loot.decide(source_scope, source.id, allocation.id, "released")
    drop = Repo.get_by!(PublicDrop, item_instance_id: allocation.item_instance_id)

    tasks =
      [{first_scope, first}, {second_scope, second}]
      |> Enum.map(fn {scope, character} ->
        Task.async(fn ->
          Loot.claim_public_drop(scope, character.id, drop.id, claim_qualification())
        end)
      end)

    results = Enum.map(tasks, &Task.await(&1, 5_000))

    assert Enum.count(results, &match?({:ok, %PublicDrop{}}, &1)) == 1
    assert Enum.count(results, &match?({:error, :already_claimed}, &1)) == 1

    claimed_drop = Repo.get!(PublicDrop, drop.id)
    assert claimed_drop.claimed_by_character_id in [first.id, second.id]

    assert Repo.get!(ItemInstance, allocation.item_instance_id).character_id ==
             claimed_drop.claimed_by_character_id
  end

  defp offer_attrs(source_key, overrides \\ %{}) do
    Map.merge(
      %{
        source_key: source_key,
        template_key: "ashen_talisman",
        zone_key: "gloamreach",
        zone_instance_key: "gloamreach-1",
        position_x: 1_000,
        position_y: 0,
        position_z: 2_000
      },
      overrides
    )
  end

  defp claim_qualification do
    %{
      zone_instance_key: "gloamreach-1",
      position_x: 1_000,
      position_y: 0,
      position_z: 2_000,
      line_of_sight?: true
    }
  end
end
