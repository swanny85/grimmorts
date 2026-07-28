defmodule Grimmorts.GroupsTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Characters.Character
  alias Grimmorts.Economy
  alias Grimmorts.Groups
  alias Grimmorts.Groups.{HirelingContract, Party, PartyMember, RecruiterCatalog}

  test "global case-insensitive invites, promotion, leave, and the six-entity cap" do
    leader_scope = user_scope_fixture()
    leader = character_fixture(leader_scope, %{name: unique_character_name()})
    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)

    members =
      for _index <- 1..4 do
        scope = user_scope_fixture()
        character = character_fixture(scope)

        assert {:ok, invite} =
                 Groups.invite_character(
                   leader_scope,
                   party.id,
                   leader.id,
                   String.upcase(character.name)
                 )

        assert {:ok, _membership} = Groups.accept_invite(scope, character.id, invite.id)
        {scope, character}
      end

    assert {:ok, contract} =
             Groups.hire(leader_scope, party.id, leader.id, %{
               npc_key: "town_guard_adept",
               role_key: "healer",
               periodic_fee: 12
             })

    extra_scope = user_scope_fixture()
    extra = character_fixture(extra_scope)

    assert {:error, :party_full} =
             Groups.invite_character(leader_scope, party.id, leader.id, extra.name)

    assert Repo.aggregate(
             from(member in PartyMember, where: member.party_id == ^party.id),
             :count
           ) +
             Repo.aggregate(
               from(hireling in HirelingContract,
                 where: hireling.party_id == ^party.id and hireling.status in ["active", "grace"]
               ),
               :count
             ) == 6

    {promoted_scope, promoted} = hd(members)

    assert {:ok, promoted_membership} =
             Groups.promote_member(leader_scope, leader.id, promoted.id)

    assert promoted_membership.role == "leader"
    assert Repo.get!(Party, party.id).leader_character_id == promoted.id

    assert {:ok, _left} = Groups.leave_party(promoted_scope, promoted.id)
    refute Repo.get_by(PartyMember, character_id: promoted.id)
    refute Repo.get!(Party, party.id).leader_character_id == promoted.id
    assert Repo.get!(HirelingContract, contract.id).status == "active"
  end

  test "hireling billing splits one fee atomically and advances ten minutes" do
    leader_scope = user_scope_fixture()
    member_scope = user_scope_fixture()
    leader = character_fixture(leader_scope)
    member = character_fixture(member_scope)
    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)
    add_member!(leader_scope, leader, party, member_scope, member)

    for character <- [leader, member] do
      character |> Ecto.Changeset.change(coin: 10) |> Repo.update!()
    end

    due_at = DateTime.add(DateTime.utc_now(:microsecond), -1, :second)

    assert {:ok, contract} =
             Groups.hire(leader_scope, party.id, leader.id, %{
               npc_key: "road_warden",
               role_key: "tank",
               periodic_fee: 7,
               next_charge_at: due_at
             })

    expected_shares = Map.new(Economy.split_shares([leader.id, member.id], 7))

    assert {:ok, {:charged, charged_contract}} =
             Groups.bill_contract(contract.id, DateTime.utc_now(:microsecond))

    assert DateTime.diff(charged_contract.next_charge_at, due_at, :second) == 600

    for character <- [leader, member] do
      assert Repo.get!(Character, character.id).coin ==
               10 - Map.fetch!(expected_shares, character.id)
    end

    balances = Enum.map([leader, member], &Repo.get!(Character, &1.id).coin)
    assert {:ok, :not_due} = Groups.bill_contract(contract.id, DateTime.utc_now(:microsecond))
    assert Enum.map([leader, member], &Repo.get!(Character, &1.id).coin) == balances
  end

  test "failed billing charges nobody, warns the party, and dismisses after combat or grace" do
    leader_scope = user_scope_fixture()
    member_scope = user_scope_fixture()
    leader = character_fixture(leader_scope)
    member = character_fixture(member_scope)
    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)
    add_member!(leader_scope, leader, party, member_scope, member)
    leader |> Ecto.Changeset.change(coin: 10) |> Repo.update!()

    Phoenix.PubSub.subscribe(Grimmorts.PubSub, "groups:party:#{party.id}")
    due_at = DateTime.add(DateTime.utc_now(:microsecond), -1, :second)

    assert {:ok, contract} =
             Groups.hire(leader_scope, party.id, leader.id, %{
               npc_key: "ember_sage",
               role_key: "ranged_dps",
               periodic_fee: 8,
               next_charge_at: due_at
             })

    assert {:ok, {:grace, grace_contract}} =
             Groups.bill_contract(contract.id, DateTime.utc_now(:microsecond))

    assert grace_contract.status == "grace"

    assert DateTime.diff(grace_contract.dismiss_at, DateTime.utc_now(:microsecond), :second) in 59..60

    assert Repo.get!(Character, leader.id).coin == 10
    assert Repo.get!(Character, member.id).coin == 0
    assert_receive {:hireling_billing, :grace, %HirelingContract{id: contract_id}}
    assert contract_id == contract.id

    assert {:ok, dismissed} = Groups.resolve_grace(contract.id, false)
    assert dismissed.status == "dismissed"
  end

  test "recruitment uses the server catalog and enforces leader and town qualification" do
    leader_scope = user_scope_fixture()
    member_scope = user_scope_fixture()
    leader = character_fixture(leader_scope)
    member = character_fixture(member_scope)

    assert {:ok, result} = Groups.recruit(leader_scope, leader.id, "dawn_mender")
    assert result.contract.npc_key == "dawn_mender"
    assert result.contract.role_key == "healer"
    assert result.contract.periodic_fee == 42
    assert result.offering.periodic_fee == result.contract.periodic_fee

    assert {:error, :role_filled} =
             Groups.recruit(leader_scope, leader.id, "dawn_mender")

    assert {:error, :role_filled} =
             Groups.recruit(leader_scope, leader.id, "ironbound_sentinel")

    add_member!(leader_scope, leader, result.party, member_scope, member)

    assert {:error, :not_party_leader} =
             Groups.recruit(member_scope, member.id, "ironbound_sentinel")

    leader
    |> Ecto.Changeset.change(position_x: 12_100, position_z: 44_800)
    |> Repo.update!()

    assert {:error, :recruiter_too_far} =
             Groups.recruit(leader_scope, leader.id, "veil_speaker")

    assert RecruiterCatalog.billing_period_seconds() == 600
  end

  test "recruiter state offers only roles missing from humans and active hirelings" do
    leader_scope = user_scope_fixture()
    member_scope = user_scope_fixture()
    leader = character_fixture(leader_scope, %{class_key: "cleric"})
    member = character_fixture(member_scope, %{class_key: "ranger"})

    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)
    add_member!(leader_scope, leader, party, member_scope, member)

    assert {:ok, _support} =
             Groups.hire(leader_scope, party.id, leader.id, %{
               npc_key: "briar_warden",
               role_key: "support",
               periodic_fee: 40
             })

    state = Groups.recruiter_state(leader_scope, leader.id)

    assert Enum.map(state.offerings, & &1.id) == [
             "ironbound_sentinel",
             "gloam_knife",
             "veil_speaker"
           ]

    unavailable =
      Map.new(state.unavailable_offerings, fn entry ->
        {entry.offering.id, entry.reason}
      end)

    assert unavailable == %{
             "briar_warden" => :role_filled,
             "dawn_mender" => :role_filled,
             "ember_savant" => :role_filled,
             "trail_sentinel" => :role_filled
           }
  end

  test "concurrent recruits cannot fill the same missing role twice" do
    leader_scope = user_scope_fixture()
    leader = character_fixture(leader_scope)
    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)

    tasks =
      for catalog_id <- ["trail_sentinel", "ember_savant"] do
        Task.async(fn ->
          Groups.recruit(leader_scope, leader.id, catalog_id)
        end)
      end

    results = Enum.map(tasks, &Task.await(&1, 5_000))

    assert Enum.count(results, &match?({:ok, _result}, &1)) == 1
    assert Enum.count(results, &match?({:error, :role_filled}, &1)) == 1

    assert Repo.aggregate(
             from(contract in HirelingContract,
               where:
                 contract.party_id == ^party.id and contract.role_key == "ranged_dps" and
                   contract.status in ["active", "grace"]
             ),
             :count
           ) == 1
  end

  defp add_member!(leader_scope, leader, party, member_scope, member) do
    assert {:ok, invite} =
             Groups.invite_character(leader_scope, party.id, leader.id, member.name)

    assert {:ok, _membership} = Groups.accept_invite(member_scope, member.id, invite.id)
  end
end
