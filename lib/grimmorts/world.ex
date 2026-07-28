defmodule Grimmorts.World do
  @moduledoc """
  Public boundary for zone assignment and authoritative zone interaction.
  """

  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Characters
  alias Grimmorts.Characters.Character
  alias Grimmorts.Content
  alias Grimmorts.Inventory
  alias Grimmorts.Loot
  alias Grimmorts.Loot.PublicDrop
  alias Grimmorts.Repo
  alias Grimmorts.World.{Manager, ZoneAssignment, ZoneServer}

  def assign_instance(party_id \\ nil), do: Manager.assign_instance(party_id)
  def join(instance_id, attrs, channel_pid), do: ZoneServer.join(instance_id, attrs, channel_pid)
  def leave(instance_id, network_id), do: ZoneServer.leave(instance_id, network_id)

  @doc false
  def transfer_leave(instance_id, network_id),
    do: ZoneServer.transfer_leave(instance_id, network_id)

  def command(instance_id, network_id, command),
    do: ZoneServer.command(instance_id, network_id, command)

  @doc false
  def character_handoff(instance_id, character_id),
    do: ZoneServer.character_handoff(instance_id, character_id)

  @doc false
  def bind_party_instance(party_id, leader_character_id)
      when is_binary(party_id) and is_binary(leader_character_id) do
    with {:ok, instance_id, _entity} <- find_character_entity(leader_character_id, nil),
         :ok <- Manager.remember_party_instance(party_id, instance_id) do
      {:ok, instance_id}
    else
      _reason -> :error
    end
  catch
    :exit, _reason -> :error
  end

  @doc false
  def authoritative_character_location(%Character{} = character, party_id \\ nil) do
    case find_character_entity(character.id, party_id) do
      {:ok, instance_id, entity} ->
        %{
          zone_key: "gloamreach",
          zone_instance_key: instance_id,
          x: entity.position.x,
          z: entity.position.z,
          online?: true
        }

      :error ->
        position = persisted_position(character)

        %{
          zone_key: character.zone_key,
          zone_instance_key: nil,
          x: position.x,
          z: position.z,
          online?: false
        }
    end
  end

  @doc false
  def sync_party_hirelings(party_id, character_id \\ nil) when is_binary(party_id) do
    case resolve_party_instance(party_id, character_id) do
      {:ok, instance_id} ->
        :ok = Manager.remember_party_instance(party_id, instance_id)
        safe_sync_party_hirelings(instance_id, party_id)

      :error ->
        {:ok, %{}}
    end
  end

  @doc false
  def request_party_hireling_sync(party_id) when is_binary(party_id) do
    with true <- manager_running?(),
         {:ok, instance_id} <- safe_instance_for_party(party_id) do
      safe_request_party_hireling_sync(instance_id, party_id)
    else
      _reason -> :ok
    end
  end

  @doc false
  def hireling_entity_ids(party_id, character_id \\ nil) when is_binary(party_id) do
    case resolve_party_instance(party_id, character_id) do
      {:ok, instance_id} -> safe_hireling_entity_ids(instance_id, party_id)
      :error -> %{}
    end
  end

  @doc false
  def list_public_drops(%Character{} = character, party_id \\ nil) do
    case find_character_entity(character.id, party_id) do
      {:ok, instance_id, _entity} ->
        Loot.list_visible_public_drops(instance_id, character.id)

      :error ->
        []
    end
  end

  @doc false
  def loot_claim_qualification(
        %Character{} = character,
        %PublicDrop{} = drop
      ) do
    ZoneServer.loot_claim_qualification(
      drop.zone_instance_key,
      character.id,
      drop
    )
  catch
    :exit, _reason -> {:error, :character_not_active}
  end

  @doc """
  Drops an equipped bag at the character's current authoritative zone position.

  The controller never supplies coordinates to this boundary. The active
  `ZoneServer` position is captured immediately before `Inventory.drop_bag/4`
  performs the database transaction, so a missing or stale checkpoint cannot
  place the container somewhere the character never stood.
  """
  def drop_bag(%Scope{} = scope, character_id, bag_id)
      when is_binary(character_id) and is_binary(bag_id) do
    character = Characters.get_character!(scope, character_id)

    with {:ok, instance_id, entity} <- find_character_entity(character.id, nil) do
      Inventory.drop_bag(scope, character.id, bag_id, %{
        zone_key: "gloamreach",
        zone_instance_key: instance_id,
        position_x: entity.position.x,
        position_y: 0,
        position_z: entity.position.z
      })
    else
      :error -> {:error, :character_not_active}
    end
  end

  def get_assignment(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)
    Repo.get_by(ZoneAssignment, character_id: character.id)
  end

  def put_assignment(%Scope{} = scope, character_id, attrs) do
    character = Characters.get_character!(scope, character_id)

    assignment =
      Repo.get_by(ZoneAssignment, character_id: character.id) ||
        %ZoneAssignment{character_id: character.id}

    assignment
    |> ZoneAssignment.changeset(attrs)
    |> Repo.insert_or_update()
  end

  defp find_character_entity(character_id, party_id) do
    candidate_instances(party_id, character_id)
    |> Enum.find_value(:error, fn instance_id ->
      case safe_character_entity(instance_id, character_id) do
        {:ok, entity} -> {:ok, instance_id, entity}
        :error -> false
      end
    end)
  end

  defp resolve_party_instance(party_id, character_id) do
    case safe_instance_for_party(party_id) do
      {:ok, instance_id} ->
        {:ok, instance_id}

      :error when is_binary(character_id) ->
        case find_character_entity(character_id, nil) do
          {:ok, instance_id, _entity} -> {:ok, instance_id}
          :error -> :error
        end

      :error ->
        :error
    end
  end

  defp candidate_instances(party_id, character_id) do
    party_instance =
      case party_id && safe_instance_for_party(party_id) do
        {:ok, instance_id} -> [instance_id]
        _other -> []
      end

    assignment_instance =
      case Repo.get_by(ZoneAssignment, character_id: character_id) do
        %ZoneAssignment{zone_instance_key: instance_id} when is_binary(instance_id) ->
          [instance_id]

        _assignment ->
          []
      end

    manager_instances =
      if manager_running?() do
        Manager.instances()
      else
        []
      end

    Enum.uniq(party_instance ++ assignment_instance ++ manager_instances)
  end

  defp safe_character_entity(instance_id, character_id) do
    ZoneServer.character_entity(instance_id, character_id)
  catch
    :exit, _reason -> :error
  end

  defp safe_sync_party_hirelings(instance_id, party_id) do
    ZoneServer.sync_party_hirelings(instance_id, party_id)
  catch
    :exit, _reason -> {:ok, %{}}
  end

  defp safe_request_party_hireling_sync(instance_id, party_id) do
    ZoneServer.request_party_hireling_sync(instance_id, party_id)
  catch
    :exit, _reason -> :ok
  end

  defp safe_hireling_entity_ids(instance_id, party_id) do
    ZoneServer.hireling_entity_ids(instance_id, party_id)
  catch
    :exit, _reason -> %{}
  end

  defp safe_instance_for_party(party_id) do
    if manager_running?() do
      Manager.instance_for_party(party_id)
    else
      :error
    end
  catch
    :exit, _reason -> :error
  end

  defp manager_running?, do: Process.whereis(Manager) != nil

  defp persisted_position(%Character{position_x: 0, position_z: 0}) do
    zone = Content.fetch!("zone", "gloamreach")
    %{x: zone["spawn"]["x"], z: zone["spawn"]["z"]}
  end

  defp persisted_position(character) do
    %{x: character.position_x, z: character.position_z}
  end
end
