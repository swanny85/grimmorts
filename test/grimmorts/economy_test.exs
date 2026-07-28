defmodule Grimmorts.EconomyTest do
  use Grimmorts.DataCase, async: false
  use ExUnitProperties

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Characters.Character
  alias Grimmorts.Economy
  alias Grimmorts.Economy.CurrencyEntry

  property "deterministic integer shares conserve every positive total" do
    check all(
            ids <- uniq_list_of(string(:alphanumeric, min_length: 1), min_length: 1),
            total <- non_negative_integer(),
            max_runs: 75
          ) do
      shares = Economy.split_shares(ids, total)

      assert Enum.map(shares, &elem(&1, 0)) == Enum.sort(ids)
      assert Enum.sum(Enum.map(shares, &elem(&1, 1))) == total

      assert Enum.max(Enum.map(shares, &elem(&1, 1))) -
               Enum.min(Enum.map(shares, &elem(&1, 1))) <= 1
    end
  end

  test "a replayed entry and party reward mutate balances exactly once" do
    first_scope = user_scope_fixture()
    second_scope = user_scope_fixture()
    first = character_fixture(first_scope)
    second = character_fixture(second_scope)

    attrs = %{
      idempotency_key: "quest:first-road",
      reason: "quest_reward",
      amount: 9,
      metadata: %{}
    }

    assert {:ok, first_entry} = Economy.apply_entry(first_scope, first.id, attrs)
    assert {:ok, replayed_entry} = Economy.apply_entry(first_scope, first.id, attrs)
    assert replayed_entry.id == first_entry.id
    assert Repo.get!(Character, first.id).coin == 9

    assert {:ok, :applied, entries} =
             Economy.split_kill_coin([first.id, second.id], 7, "gnawer:42")

    assert Enum.sum(Enum.map(entries, & &1.amount)) == 7

    balances_after_first =
      [first.id, second.id]
      |> Enum.map(&Repo.get!(Character, &1).coin)

    assert {:ok, :already_applied, replayed_entries} =
             Economy.split_kill_coin([second.id, first.id], 7, "gnawer:42")

    assert Enum.map(replayed_entries, & &1.id) |> Enum.sort() ==
             Enum.map(entries, & &1.id) |> Enum.sort()

    assert Enum.map([first.id, second.id], &Repo.get!(Character, &1).coin) ==
             balances_after_first
  end

  test "an unaffordable multi-member charge writes no balances or ledger entries" do
    first_scope = user_scope_fixture()
    second_scope = user_scope_fixture()
    first = character_fixture(first_scope)
    second = character_fixture(second_scope)

    first
    |> Ecto.Changeset.change(coin: 10)
    |> Repo.update!()

    assert {:error, :insufficient_funds} =
             Economy.charge_party([first.id, second.id], 8, "contract:one:period:one")

    assert Repo.get!(Character, first.id).coin == 10
    assert Repo.get!(Character, second.id).coin == 0

    refute Repo.exists?(
             from(entry in CurrencyEntry,
               where: entry.idempotency_key == "hireling_fee:contract:one:period:one"
             )
           )
  end
end
