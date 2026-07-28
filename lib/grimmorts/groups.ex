defmodule Grimmorts.Groups do
  @moduledoc """
  Six-entity parties, invitations, leadership, and paid hireling contracts.

  All membership and hireling mutations lock the party row first. That single
  lock serializes capacity and hireling-role checks so concurrent accepts and
  hires cannot push a party beyond six total humans plus active/grace
  hirelings or recruit two companions for the same filled role.
  """

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias Ecto.Multi
  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Characters
  alias Grimmorts.Characters.Character
  alias Grimmorts.Economy

  alias Grimmorts.Groups.{
    BillingWorker,
    HirelingContract,
    Party,
    PartyInvite,
    PartyMember,
    RecruiterCatalog
  }

  alias Grimmorts.Repo
  alias Grimmorts.World

  @party_capacity 6
  @billing_period_seconds 10 * 60
  @grace_seconds 60

  def party_capacity, do: @party_capacity

  def create_party(%Scope{} = scope, leader_character_id) do
    leader = Characters.get_character!(scope, leader_character_id)
    now = DateTime.utc_now(:microsecond)

    result =
      Multi.new()
      |> Multi.insert(:party, Party.changeset(%Party{leader_character_id: leader.id}))
      |> Multi.insert(:leader, fn %{party: party} ->
        PartyMember.changeset(
          %PartyMember{party_id: party.id, character_id: leader.id},
          %{role: "leader", joined_at: now}
        )
      end)
      |> Repo.transact()

    case result do
      {:ok, %{party: party}} ->
        World.bind_party_instance(party.id, leader.id)
        result

      _result ->
        result
    end
  end

  def get_party_for_character(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)

    Party
    |> join(:inner, [party], member in PartyMember, on: member.party_id == party.id)
    |> where(
      [party, member],
      member.character_id == ^character.id and party.status == "active"
    )
    |> preload([party], members: :character, hireling_contracts: [])
    |> Repo.one()
  end

  @doc false
  def get_runtime_party(party_id) when is_binary(party_id) do
    Party
    |> where([party], party.id == ^party_id and party.status == "active")
    |> preload(members: :character, hireling_contracts: [])
    |> Repo.one()
  end

  @doc """
  Returns the selected recruiter's trusted catalog and the leader's
  authoritative proximity to it.
  """
  def recruiter_state(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)
    party = get_party_for_character(scope, character.id)
    location = World.authoritative_character_location(character, party && party.id)
    qualification = RecruiterCatalog.qualify(location)
    catalog = recruitment_catalog(character, party)

    %{
      recruiter: RecruiterCatalog.recruiter(),
      offerings: catalog.available,
      unavailable_offerings: catalog.unavailable,
      qualified?: qualification == :ok,
      qualification: qualification,
      party: party
    }
  end

  @doc """
  Recruits a catalog hireling for the authenticated character.

  The browser supplies only the catalog identifier. The contract role, class,
  name, and recurring fee always come from `RecruiterCatalog`.
  """
  def recruit(%Scope{} = scope, leader_character_id, catalog_id) do
    leader = Characters.get_character!(scope, leader_character_id)
    current_party = get_party_for_character(scope, leader.id)
    location = World.authoritative_character_location(leader, current_party && current_party.id)

    with {:ok, offering} <- RecruiterCatalog.fetch(catalog_id),
         :ok <- RecruiterCatalog.qualify(location),
         :ok <- offering_availability(leader, current_party, offering.role_key),
         {:ok, party} <- party_for_recruitment(scope, leader),
         {:ok, contract} <-
           hire_catalog_offering(scope, party.id, leader.id, %{
             npc_key: offering.id,
             role_key: offering.role_key,
             periodic_fee: offering.periodic_fee
           }) do
      publish_hireling_event(:recruited, contract)
      {:ok, %{party: party, contract: contract, offering: offering}}
    end
  end

  @doc """
  Dismisses a hireling contract. Only the current party leader may do so.
  """
  def dismiss_hireling(%Scope{} = scope, leader_character_id, contract_id) do
    leader = Characters.get_character!(scope, leader_character_id)

    with {:ok, contract_id} <- cast_uuid(contract_id) do
      result =
        Repo.transact(fn ->
          with %HirelingContract{} = unlocked_contract <- Repo.get(HirelingContract, contract_id),
               {:ok, party} <- lock_active_party(unlocked_contract.party_id),
               :ok <- ensure_leader(party, leader.id),
               %HirelingContract{} = contract <-
                 lock_party_contract(party.id, unlocked_contract.id) do
            case contract.status do
              "dismissed" ->
                {:ok, contract}

              _status ->
                contract
                |> change(
                  status: "dismissed",
                  dismiss_at: DateTime.utc_now(:microsecond)
                )
                |> Repo.update()
            end
          else
            nil -> {:error, :hireling_not_found}
            {:error, reason} -> {:error, reason}
          end
        end)

      case result do
        {:ok, %HirelingContract{} = contract} ->
          publish_hireling_event(:dismissed, contract)
          {:ok, contract}

        other ->
          other
      end
    end
  end

  def list_pending_invites(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)
    now = DateTime.utc_now(:microsecond)

    PartyInvite
    |> where(
      [invite],
      invite.invited_character_id == ^character.id and invite.status == "pending" and
        invite.expires_at > ^now
    )
    |> order_by([invite], desc: invite.inserted_at)
    |> preload([:party, :inviter_character])
    |> Repo.all()
  end

  def invite_character(%Scope{} = scope, party_id, inviter_character_id, invited_name) do
    inviter = Characters.get_character!(scope, inviter_character_id)
    normalized_name = invited_name |> String.trim() |> String.downcase()
    invited = Repo.get_by(Character, normalized_name: normalized_name)

    cond do
      is_nil(invited) ->
        {:error, :character_not_found}

      invited.id == inviter.id ->
        {:error, :cannot_invite_self}

      true ->
        Repo.transact(fn ->
          with {:ok, party} <- lock_active_party(party_id),
               :ok <- ensure_leader(party, inviter.id),
               :ok <- ensure_space(party.id),
               :ok <- ensure_not_grouped(invited.id) do
            expires_at = DateTime.add(DateTime.utc_now(:microsecond), 5, :minute)

            %PartyInvite{
              party_id: party.id,
              inviter_character_id: inviter.id,
              invited_character_id: invited.id
            }
            |> PartyInvite.changeset(%{expires_at: expires_at})
            |> Repo.insert()
          end
        end)
    end
  end

  def accept_invite(%Scope{} = scope, character_id, invite_id) do
    character = Characters.get_character!(scope, character_id)
    now = DateTime.utc_now(:microsecond)

    Repo.transact(fn ->
      with %PartyInvite{} = invitation <-
             Repo.get_by(PartyInvite,
               id: invite_id,
               invited_character_id: character.id,
               status: "pending"
             ),
           {:ok, party} <- lock_active_party(invitation.party_id),
           %PartyInvite{} = locked_invitation <-
             lock_pending_invitation(invitation.id, character.id),
           :ok <- ensure_invitation_current(locked_invitation, now),
           :ok <- ensure_space(party.id),
           :ok <- ensure_not_grouped(character.id),
           {:ok, member} <-
             %PartyMember{party_id: party.id, character_id: character.id}
             |> PartyMember.changeset(%{role: "member", joined_at: now})
             |> Repo.insert(),
           {:ok, _invite} <-
             locked_invitation
             |> change(status: "accepted", responded_at: now)
             |> Repo.update() do
        {:ok, member}
      else
        nil -> {:error, :invite_not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  def decline_invite(%Scope{} = scope, character_id, invite_id) do
    character = Characters.get_character!(scope, character_id)
    now = DateTime.utc_now(:microsecond)

    Repo.transact(fn ->
      case lock_pending_invitation(invite_id, character.id) do
        %PartyInvite{} = invitation ->
          invitation
          |> change(status: "declined", responded_at: now)
          |> Repo.update()

        nil ->
          {:error, :invite_not_found}
      end
    end)
  end

  def leave_party(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)

    Repo.transact(fn ->
      with %PartyMember{} = membership <-
             Repo.get_by(PartyMember, character_id: character.id),
           {:ok, party} <- lock_active_party(membership.party_id),
           %PartyMember{} = locked_membership <-
             lock_membership(party.id, character.id) do
        leave_locked_party(party, locked_membership)
      else
        nil -> {:error, :not_in_party}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  def kick_member(%Scope{} = scope, leader_character_id, target_character_id) do
    leader = Characters.get_character!(scope, leader_character_id)

    Repo.transact(fn ->
      with %PartyMember{} = leader_membership <-
             Repo.get_by(PartyMember, character_id: leader.id),
           {:ok, party} <- lock_active_party(leader_membership.party_id),
           :ok <- ensure_leader(party, leader.id),
           :ok <- ensure_different_character(leader.id, target_character_id),
           %PartyMember{} = target <- lock_membership(party.id, target_character_id) do
        Repo.delete(target)
      else
        nil -> {:error, :member_not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  def promote_member(%Scope{} = scope, leader_character_id, target_character_id) do
    leader = Characters.get_character!(scope, leader_character_id)

    Repo.transact(fn ->
      with %PartyMember{} = leader_membership <-
             Repo.get_by(PartyMember, character_id: leader.id),
           {:ok, party} <- lock_active_party(leader_membership.party_id),
           :ok <- ensure_leader(party, leader.id),
           :ok <- ensure_different_character(leader.id, target_character_id),
           %PartyMember{} = target <- lock_membership(party.id, target_character_id),
           {:ok, _old_leader} <-
             leader_membership |> change(role: "member") |> Repo.update(),
           {:ok, promoted} <- target |> change(role: "leader") |> Repo.update(),
           {:ok, _party} <-
             party |> change(leader_character_id: target.character_id) |> Repo.update() do
        {:ok, promoted}
      else
        nil -> {:error, :member_not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  @doc false
  def hire(%Scope{} = scope, party_id, leader_character_id, attrs) do
    do_hire(scope, party_id, leader_character_id, attrs, false)
  end

  defp hire_catalog_offering(%Scope{} = scope, party_id, leader_character_id, attrs) do
    do_hire(scope, party_id, leader_character_id, attrs, true)
  end

  defp do_hire(scope, party_id, leader_character_id, attrs, enforce_missing_role?) do
    leader = Characters.get_character!(scope, leader_character_id)
    attrs = normalize_contract_attrs(attrs)

    Repo.transact(fn ->
      with {:ok, party} <- lock_active_party(party_id),
           :ok <- ensure_leader(party, leader.id),
           :ok <- ensure_space(party.id),
           :ok <-
             maybe_ensure_missing_role(
               party.id,
               attrs[:role_key],
               enforce_missing_role?
             ),
           {:ok, contract} <-
             %HirelingContract{party_id: party.id}
             |> HirelingContract.changeset(attrs)
             |> Repo.insert(),
           {:ok, _job} <- schedule_billing(contract, "charge", contract.next_charge_at) do
        {:ok, contract}
      end
    end)
  end

  defp maybe_ensure_missing_role(party_id, role_key, true),
    do: ensure_missing_role(party_id, role_key)

  defp maybe_ensure_missing_role(_party_id, _role_key, false), do: :ok

  @doc """
  Charges one due hireling contract.

  A successful charge advances the exact ten-minute billing cadence. A failed
  all-member preflight enters a 60-second grace period without charging anyone.
  """
  def bill_contract(contract_id, now \\ DateTime.utc_now(:microsecond)) do
    result =
      Repo.transact(fn ->
        case lock_contract(contract_id) do
          nil ->
            {:error, :contract_not_found}

          %HirelingContract{status: "dismissed"} ->
            {:ok, :already_dismissed}

          %HirelingContract{status: "grace"} = contract ->
            dismiss_if_grace_elapsed(contract, now)

          %HirelingContract{} = contract ->
            bill_active_contract(contract, now)
        end
      end)

    publish_billing_result(result)
    result
  end

  @doc """
  Dismisses a contract as soon as combat ends during grace. At the persisted
  deadline dismissal is forced even if `in_combat?` remains true.
  """
  def resolve_grace(contract_id, in_combat?, now \\ DateTime.utc_now(:microsecond))
      when is_boolean(in_combat?) do
    result =
      Repo.transact(fn ->
        case lock_contract(contract_id) do
          %HirelingContract{status: "grace"} = contract ->
            deadline_elapsed? =
              not is_nil(contract.dismiss_at) and
                DateTime.compare(contract.dismiss_at, now) != :gt

            if not in_combat? or deadline_elapsed? do
              contract
              |> change(status: "dismissed")
              |> Repo.update()
            else
              {:ok, :waiting_for_combat}
            end

          %HirelingContract{status: "dismissed"} ->
            {:ok, :already_dismissed}

          %HirelingContract{} ->
            {:error, :not_in_grace}

          nil ->
            {:error, :contract_not_found}
        end
      end)

    publish_billing_result(result)
    result
  end

  defp bill_active_contract(contract, now) do
    if DateTime.compare(contract.next_charge_at, now) == :gt do
      {:ok, :not_due}
    else
      human_ids = human_character_ids(contract.party_id)
      billing_key = billing_key(contract)

      metadata = %{
        "party_id" => contract.party_id,
        "contract_id" => contract.id,
        "npc_key" => contract.npc_key
      }

      case Economy.charge_party(human_ids, contract.periodic_fee, billing_key, metadata) do
        {:ok, _status, _entries} ->
          next_charge_at = DateTime.add(contract.next_charge_at, @billing_period_seconds, :second)

          with {:ok, updated_contract} <-
                 contract
                 |> change(
                   status: "active",
                   next_charge_at: next_charge_at,
                   dismiss_at: nil,
                   last_billing_key: billing_key
                 )
                 |> Repo.update(),
               {:ok, _job} <- schedule_billing(updated_contract, "charge", next_charge_at) do
            {:ok, {:charged, updated_contract}}
          end

        {:error, reason} when reason in [:insufficient_funds, :no_participants] ->
          dismiss_at = DateTime.add(now, @grace_seconds, :second)

          with {:ok, updated_contract} <-
                 contract
                 |> change(
                   status: "grace",
                   dismiss_at: dismiss_at,
                   last_billing_key: billing_key
                 )
                 |> Repo.update(),
               {:ok, _job} <- schedule_billing(updated_contract, "dismiss", dismiss_at) do
            {:ok, {:grace, updated_contract}}
          end

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp dismiss_if_grace_elapsed(contract, now) do
    if not is_nil(contract.dismiss_at) and DateTime.compare(contract.dismiss_at, now) != :gt do
      contract
      |> change(status: "dismissed")
      |> Repo.update()
    else
      {:ok, :waiting_for_grace}
    end
  end

  defp leave_locked_party(party, membership) do
    remaining_members =
      PartyMember
      |> where([member], member.party_id == ^party.id and member.id != ^membership.id)
      |> order_by([member], asc: member.joined_at, asc: member.id)
      |> lock("FOR UPDATE")
      |> Repo.all()

    with {:ok, deleted_membership} <- Repo.delete(membership) do
      case remaining_members do
        [] ->
          from(contract in HirelingContract,
            where: contract.party_id == ^party.id and contract.status != "dismissed"
          )
          |> Repo.update_all(
            set: [status: "dismissed", updated_at: DateTime.utc_now(:microsecond)]
          )

          with {:ok, _party} <- party |> change(status: "disbanded") |> Repo.update() do
            {:ok, deleted_membership}
          end

        [successor | _rest] when party.leader_character_id == membership.character_id ->
          with {:ok, _successor} <- successor |> change(role: "leader") |> Repo.update(),
               {:ok, _party} <-
                 party
                 |> change(leader_character_id: successor.character_id)
                 |> Repo.update() do
            {:ok, deleted_membership}
          end

        _remaining ->
          {:ok, deleted_membership}
      end
    end
  end

  defp human_character_ids(party_id) do
    PartyMember
    |> where([member], member.party_id == ^party_id)
    |> order_by([member], asc: member.character_id)
    |> select([member], member.character_id)
    |> Repo.all()
  end

  defp lock_active_party(party_id) do
    case Repo.one(
           from(party in Party,
             where: party.id == ^party_id and party.status == "active",
             lock: "FOR UPDATE"
           )
         ) do
      %Party{} = party -> {:ok, party}
      nil -> {:error, :party_not_found}
    end
  end

  defp lock_contract(contract_id) do
    Repo.one(
      from(contract in HirelingContract,
        where: contract.id == ^contract_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_party_contract(party_id, contract_id) do
    Repo.one(
      from(contract in HirelingContract,
        where: contract.party_id == ^party_id and contract.id == ^contract_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_pending_invitation(invite_id, character_id) do
    Repo.one(
      from(invite in PartyInvite,
        where:
          invite.id == ^invite_id and invite.invited_character_id == ^character_id and
            invite.status == "pending",
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_membership(party_id, character_id) do
    Repo.one(
      from(member in PartyMember,
        where: member.party_id == ^party_id and member.character_id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp ensure_space(party_id) do
    human_count =
      Repo.aggregate(
        from(member in PartyMember, where: member.party_id == ^party_id),
        :count
      )

    hireling_count =
      Repo.aggregate(
        from(contract in HirelingContract,
          where: contract.party_id == ^party_id and contract.status in ["active", "grace"]
        ),
        :count
      )

    if human_count + hireling_count < @party_capacity, do: :ok, else: {:error, :party_full}
  end

  defp ensure_missing_role(party_id, role_key) when is_binary(role_key) do
    human_class_keys =
      Character
      |> join(:inner, [character], member in PartyMember, on: member.character_id == character.id)
      |> where([_character, member], member.party_id == ^party_id)
      |> select([character, _member], character.class_key)
      |> Repo.all()

    human_role_filled? =
      Enum.any?(human_class_keys, &(RecruiterCatalog.role_for_class(&1) == role_key))

    hireling_role_filled? =
      Repo.exists?(
        from(contract in HirelingContract,
          where:
            contract.party_id == ^party_id and contract.role_key == ^role_key and
              contract.status in ["active", "grace"]
        )
      )

    if human_role_filled? or hireling_role_filled?,
      do: {:error, :role_filled},
      else: :ok
  end

  defp ensure_missing_role(_party_id, _role_key), do: :ok

  defp ensure_not_grouped(character_id) do
    if Repo.exists?(from(member in PartyMember, where: member.character_id == ^character_id)),
      do: {:error, :already_grouped},
      else: :ok
  end

  defp ensure_leader(%Party{leader_character_id: leader_id}, leader_id), do: :ok
  defp ensure_leader(%Party{}, _character_id), do: {:error, :not_party_leader}

  defp ensure_different_character(character_id, character_id), do: {:error, :cannot_target_self}
  defp ensure_different_character(_leader_id, _target_id), do: :ok

  defp ensure_invitation_current(invitation, now) do
    if DateTime.compare(invitation.expires_at, now) == :gt do
      :ok
    else
      invitation
      |> change(status: "expired", responded_at: now)
      |> Repo.update()

      {:error, :invite_expired}
    end
  end

  defp party_for_recruitment(scope, leader) do
    case get_party_for_character(scope, leader.id) do
      %Party{leader_character_id: leader_id} = party when leader_id == leader.id ->
        {:ok, party}

      %Party{} ->
        {:error, :not_party_leader}

      nil ->
        case create_party(scope, leader.id) do
          {:ok, %{party: party}} ->
            {:ok, Repo.preload(party, members: :character, hireling_contracts: [])}

          {:error, _operation, _reason, _changes} ->
            case get_party_for_character(scope, leader.id) do
              %Party{leader_character_id: leader_id} = party when leader_id == leader.id ->
                {:ok, party}

              %Party{} ->
                {:error, :not_party_leader}

              nil ->
                {:error, :party_creation_failed}
            end
        end
    end
  end

  defp recruitment_catalog(character, party) do
    {available, unavailable} =
      Enum.reduce(RecruiterCatalog.list(), {[], []}, fn offering, {available, unavailable} ->
        case offering_availability(character, party, offering.role_key) do
          :ok ->
            {[offering | available], unavailable}

          {:error, reason} ->
            {available, [%{offering: offering, reason: reason} | unavailable]}
        end
      end)

    %{
      available: Enum.reverse(available),
      unavailable: Enum.reverse(unavailable)
    }
  end

  defp offering_availability(character, party, role_key) do
    cond do
      party && party.leader_character_id != character.id ->
        {:error, :not_party_leader}

      party && party_entity_count(party) >= @party_capacity ->
        {:error, :party_full}

      MapSet.member?(filled_roles(character, party), role_key) ->
        {:error, :role_filled}

      true ->
        :ok
    end
  end

  defp party_entity_count(party) do
    active_hireling_count =
      Enum.count(party.hireling_contracts, &(&1.status in ["active", "grace"]))

    length(party.members) + active_hireling_count
  end

  defp filled_roles(character, nil) do
    character.class_key
    |> RecruiterCatalog.role_for_class()
    |> then(&MapSet.new([&1]))
  end

  defp filled_roles(_character, party) do
    human_roles =
      Enum.map(party.members, fn member ->
        RecruiterCatalog.role_for_class(member.character.class_key)
      end)

    hireling_roles =
      party.hireling_contracts
      |> Enum.filter(&(&1.status in ["active", "grace"]))
      |> Enum.map(& &1.role_key)

    human_roles
    |> Enum.concat(hireling_roles)
    |> Enum.reject(&is_nil/1)
    |> MapSet.new()
  end

  defp normalize_contract_attrs(attrs) do
    now = DateTime.utc_now(:microsecond)

    attrs
    |> atomize_contract_keys()
    |> Map.put_new(:status, "active")
    |> Map.put_new(:next_charge_at, DateTime.add(now, @billing_period_seconds, :second))
  end

  defp atomize_contract_keys(attrs) do
    mappings = %{
      "npc_key" => :npc_key,
      "role_key" => :role_key,
      "periodic_fee" => :periodic_fee,
      "next_charge_at" => :next_charge_at
    }

    Enum.reduce(attrs, %{}, fn
      {key, value}, normalized when is_atom(key) ->
        Map.put(normalized, key, value)

      {key, value}, normalized ->
        case Map.fetch(mappings, key) do
          {:ok, atom_key} -> Map.put(normalized, atom_key, value)
          :error -> normalized
        end
    end)
  end

  defp billing_key(contract) do
    period = DateTime.to_unix(contract.next_charge_at, :second)
    "#{contract.id}:#{period}"
  end

  defp schedule_billing(contract, action, scheduled_at) do
    %{
      contract_id: contract.id,
      action: action,
      billing_at: DateTime.to_iso8601(scheduled_at)
    }
    |> BillingWorker.new(scheduled_at: scheduled_at)
    |> Oban.insert()
  end

  defp publish_billing_result({:ok, {event, %HirelingContract{} = contract}})
       when event in [:charged, :grace] do
    Phoenix.PubSub.broadcast(
      Grimmorts.PubSub,
      "groups:party:#{contract.party_id}",
      {:hireling_billing, event, contract}
    )

    World.request_party_hireling_sync(contract.party_id)
  end

  defp publish_billing_result({:ok, %HirelingContract{} = contract}) do
    Phoenix.PubSub.broadcast(
      Grimmorts.PubSub,
      "groups:party:#{contract.party_id}",
      {:hireling_billing, :dismissed, contract}
    )

    World.request_party_hireling_sync(contract.party_id)
  end

  defp publish_billing_result(_result), do: :ok

  defp publish_hireling_event(event, contract) do
    Phoenix.PubSub.broadcast(
      Grimmorts.PubSub,
      "groups:party:#{contract.party_id}",
      {:hireling_contract, event, contract}
    )

    World.request_party_hireling_sync(contract.party_id)
  end

  defp cast_uuid(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, :hireling_not_found}
    end
  end
end
