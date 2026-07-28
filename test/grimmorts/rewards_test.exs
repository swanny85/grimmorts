defmodule Grimmorts.RewardsTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Characters.Character
  alias Grimmorts.Economy.CurrencyEntry
  alias Grimmorts.Loot.LootAllocation
  alias Grimmorts.Outbox.Event
  alias Grimmorts.Quests
  alias Grimmorts.Quests.QuestProgress
  alias Grimmorts.Rewards
  alias Grimmorts.Rewards.Receipt

  test "one defeat atomically persists XP debt, coin, quests, and independent personal loot" do
    first_scope = user_scope_fixture()
    second_scope = user_scope_fixture()
    first = character_fixture(first_scope)
    second = character_fixture(second_scope)

    first
    |> Ecto.Changeset.change(experience_debt: 50)
    |> Repo.update!()

    assert {:ok, _progress} =
             Quests.put_progress(first_scope, first.id, %{
               quest_key: "the_unforgotten",
               status: "active",
               objectives: %{"current" => 0}
             })

    event = defeat_event([first.id, second.id])

    assert {:ok, :processed, receipt} =
             Rewards.process_npc_defeat("gloamreach-1", event)

    assert receipt.kill_id == event.kill_id
    assert Enum.sort(receipt.recipient_ids) == Enum.sort([first.id, second.id])

    first_after = Repo.get!(Character, first.id)
    second_after = Repo.get!(Character, second.id)

    assert first_after.coin == 160
    assert second_after.coin == 70
    assert first_after.experience_debt == 0
    assert first_after.experience == 382
    assert first_after.level == 3
    assert second_after.experience == 252
    assert second_after.level == 2

    progress = Repo.get_by!(QuestProgress, character_id: first.id, quest_key: "the_unforgotten")
    assert progress.status == "completed"
    assert progress.objectives["current"] == 1

    assert Repo.aggregate(
             from(allocation in LootAllocation,
               where: allocation.character_id in ^[first.id, second.id]
             ),
             :count
           ) == 4

    assert Repo.get_by!(Event, idempotency_key: "zone_reward:#{event.kill_id}")

    balances = {first_after.coin, second_after.coin}
    experience = {first_after.experience, second_after.experience}
    allocation_count = Repo.aggregate(LootAllocation, :count)
    ledger_count = Repo.aggregate(CurrencyEntry, :count)

    assert {:ok, :already_processed, replayed_receipt} =
             Rewards.process_npc_defeat("gloamreach-1", event)

    assert replayed_receipt.id == receipt.id

    assert {Repo.get!(Character, first.id).coin, Repo.get!(Character, second.id).coin} ==
             balances

    assert {
             Repo.get!(Character, first.id).experience,
             Repo.get!(Character, second.id).experience
           } == experience

    assert Repo.aggregate(LootAllocation, :count) == allocation_count
    assert Repo.aggregate(CurrencyEntry, :count) == ledger_count
    assert Repo.aggregate(Receipt, :count) == 1
  end

  test "an invalid loot table rolls the entire defeat reward back" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    event = %{defeat_event([character.id]) | loot_table_id: "missing_table"}

    assert {:error, :loot_table_not_found} =
             Rewards.process_npc_defeat("gloamreach-1", event)

    unchanged = Repo.get!(Character, character.id)
    assert unchanged.coin == 0
    assert unchanged.experience == 0
    assert Repo.aggregate(Receipt, :count) == 0
    assert Repo.aggregate(CurrencyEntry, :count) == 0
    assert Repo.aggregate(LootAllocation, :count) == 0
  end

  test "zone events enqueue one durable reward intent per kill" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    event = defeat_event([character.id])

    assert :ok =
             Rewards.enqueue_zone_events("gloamreach-1", [
               %{type: "damage", target_id: 1_007},
               event
             ])

    assert Repo.exists?(
             from(job in Oban.Job,
               where:
                 job.worker == "Grimmorts.Rewards.Worker" and
                   fragment("?->>'kill_id' = ?", job.args, ^event.kill_id)
             )
           )
  end

  defp defeat_event(character_ids) do
    %{
      type: "npc_defeated",
      source: "ember_bolt",
      kill_id: "gloamreach-1:100:1007:1",
      server_tick: 100,
      entity_id: 1_007,
      npc_id: "embermaw",
      loot_table_id: "embermaw",
      killer_id: 10_001,
      killer_character_id: hd(character_ids),
      killer_group_id: nil,
      eligible_entity_ids: [10_001, 10_002],
      eligible_character_ids: character_ids,
      coin: 140,
      x: 12_100,
      z: 44_800,
      ultra_rare: true,
      death_count: 1
    }
  end
end
