defmodule Grimmorts.World.HirelingLifecycleTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Groups
  alias Grimmorts.World.ZoneServer

  test "contracts materialize once, synchronize across joins, accept orders, and dismiss" do
    leader_scope = user_scope_fixture()
    member_scope = user_scope_fixture()
    leader = character_fixture(leader_scope, %{class_key: "vanguard"})
    member = character_fixture(member_scope, %{class_key: "cleric"})

    assert {:ok, %{party: party, contract: contract}} =
             Groups.recruit(leader_scope, leader.id, "veil_speaker")

    assert {:ok, invite} =
             Groups.invite_character(leader_scope, party.id, leader.id, member.name)

    assert {:ok, _membership} = Groups.accept_invite(member_scope, member.id, invite.id)

    instance_id = "hireling-lifecycle-#{System.unique_integer([:positive, :monotonic])}"
    start_supervised!({ZoneServer, instance_id: instance_id})

    assert {:ok, leader_join} =
             ZoneServer.join(
               instance_id,
               %{
                 durable_id: leader.id,
                 name: leader.name,
                 class_id: leader.class_key,
                 level: leader.level,
                 group_id: party.id
               },
               self()
             )

    hireling = only_hireling(leader_join.snapshot)
    assert hireling.id >= 2_000_000_000
    assert hireling.npc_id == contract.npc_key
    assert hireling.group_id == party.id

    contract_id = contract.id

    assert %{^contract_id => hireling_id} =
             ZoneServer.hireling_entity_ids(instance_id, party.id)

    assert hireling_id == hireling.id

    assert {:ok, member_join} =
             ZoneServer.join(
               instance_id,
               %{
                 durable_id: member.id,
                 name: member.name,
                 class_id: member.class_key,
                 level: member.level,
                 group_id: party.id
               },
               self()
             )

    assert only_hireling(member_join.snapshot).id == hireling_id

    assert {:ok, %{^contract_id => ^hireling_id}} =
             ZoneServer.sync_party_hirelings(instance_id, party.id)

    assert :ok =
             ZoneServer.command(instance_id, leader_join.network_id, %{
               "type" => "hireling_order",
               "client_seq" => 1,
               "payload" => %{
                 "hireling_id" => hireling_id,
                 "order" => "hold"
               }
             })

    assert_eventually(fn ->
      instance_id
      |> ZoneServer.snapshot()
      |> only_hireling()
      |> Map.fetch!(:ai_order)
      |> Kernel.==("hold")
    end)

    assert {:ok, dismissed} =
             Groups.dismiss_hireling(leader_scope, leader.id, contract.id)

    assert dismissed.status == "dismissed"
    assert {:ok, %{}} = ZoneServer.sync_party_hirelings(instance_id, party.id)

    refute Enum.any?(ZoneServer.snapshot(instance_id).entities, &(&1.kind == :hireling))
  end

  defp only_hireling(snapshot) do
    snapshot.entities
    |> Enum.filter(&(&1.kind == :hireling))
    |> then(fn hirelings ->
      assert length(hirelings) == 1
      hd(hirelings)
    end)
  end

  defp assert_eventually(predicate, attempts \\ 20)

  defp assert_eventually(predicate, attempts) when attempts > 0 do
    if predicate.() do
      :ok
    else
      Process.sleep(25)
      assert_eventually(predicate, attempts - 1)
    end
  end

  defp assert_eventually(_predicate, 0) do
    flunk("condition did not become true")
  end
end
