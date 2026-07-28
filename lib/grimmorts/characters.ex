defmodule Grimmorts.Characters do
  @moduledoc """
  Owns account-scoped character rosters and their durable progression state.
  """

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias Grimmorts.Accounts.{Scope, User}
  alias Grimmorts.Characters.Character
  alias Grimmorts.Inventory.{InventorySlot, ItemInstance}
  alias Grimmorts.Outbox.Event
  alias Grimmorts.Quests
  alias Grimmorts.Repo

  @max_slots 8
  @starter_bag "starter_satchel"

  def max_slots, do: @max_slots

  def list_characters(%Scope{user: %User{id: user_id}}) do
    Character
    |> where([character], character.user_id == ^user_id)
    |> order_by([character], asc: character.slot)
    |> Repo.all()
  end

  def get_character!(%Scope{user: %User{id: user_id}}, id) do
    Repo.get_by!(Character, id: id, user_id: user_id)
  end

  def get_character(%Scope{user: %User{id: user_id}}, id) do
    with {:ok, character_id} <- Ecto.UUID.cast(id) do
      Repo.get_by(Character, id: character_id, user_id: user_id)
    else
      :error -> nil
    end
  end

  def get_selected_character(%Scope{user: %User{id: user_id}}) do
    Character
    |> where([character], character.user_id == ^user_id and not is_nil(character.selected_at))
    |> order_by([character], desc: character.selected_at)
    |> limit(1)
    |> Repo.one()
  end

  def change_character(%Scope{} = scope, attrs \\ %{}) do
    slot = next_available_slot(scope) || @max_slots
    Character.creation_changeset(%Character{}, attrs, slot)
  end

  def create_character(%Scope{user: %User{} = user}, attrs) do
    Repo.transact(fn ->
      Repo.one!(from candidate in User, where: candidate.id == ^user.id, lock: "FOR UPDATE")

      case next_available_slot(user.id) do
        nil ->
          {:error, roster_full_changeset(user)}

        slot ->
          with {:ok, character} <-
                 %Character{user_id: user.id}
                 |> Character.creation_changeset(attrs, slot)
                 |> Repo.insert(),
               {:ok, starter_bag} <-
                 %ItemInstance{character_id: character.id}
                 |> ItemInstance.internal_changeset(%{
                   template_key: @starter_bag,
                   quantity: 1,
                   container_capacity: 8,
                   metadata: %{"bound" => true}
                 })
                 |> Repo.insert(),
               {:ok, _inventory_slot} <-
                 %InventorySlot{character_id: character.id, item_instance_id: starter_bag.id}
                 |> InventorySlot.internal_changeset(%{location: "bag", slot_index: 0})
                 |> Repo.insert(),
               {:ok, _first_quest} <- Quests.initialize_chain(character.id),
               {:ok, _event} <-
                 %Event{}
                 |> Event.changeset(%{
                   aggregate_type: "character",
                   aggregate_id: character.id,
                   event_type: "character.created",
                   payload: %{
                     "character_id" => character.id,
                     "user_id" => user.id,
                     "slot" => character.slot
                   },
                   idempotency_key: "character:#{character.id}:created",
                   available_at: DateTime.utc_now(:microsecond)
                 })
                 |> Repo.insert() do
            {:ok, character}
          end
      end
    end)
  end

  def select_character(%Scope{user: %User{id: user_id}} = scope, id) do
    character = get_character!(scope, id)
    now = DateTime.utc_now(:microsecond)

    Repo.transact(fn ->
      Repo.one!(from candidate in User, where: candidate.id == ^user_id, lock: "FOR UPDATE")

      from(candidate in Character, where: candidate.user_id == ^user_id)
      |> Repo.update_all(set: [selected_at: nil])

      character
      |> change(selected_at: now)
      |> Repo.update()
    end)
  end

  @doc """
  Persists a trusted simulation checkpoint for a character.

  This internal boundary intentionally excludes coin and inventory, which are
  committed by their transactional contexts before the simulation acknowledges
  them.
  """
  def checkpoint_character(character_id, attrs)
      when is_binary(character_id) and is_map(attrs) do
    Character
    |> Repo.get!(character_id)
    |> Character.checkpoint_changeset(attrs)
    |> Repo.update()
  end

  def unlock_anchor(%Scope{} = scope, character_id, anchor_id)
      when is_binary(anchor_id) and byte_size(anchor_id) in 1..64 do
    character = get_character!(scope, character_id)

    Repo.transact(fn ->
      locked =
        Repo.one!(
          from(candidate in Character,
            where: candidate.id == ^character.id,
            lock: "FOR UPDATE"
          )
        )

      locked
      |> Character.checkpoint_changeset(%{
        unlocked_anchors: [anchor_id | locked.unlocked_anchors]
      })
      |> Repo.update()
    end)
  end

  def delete_character(%Scope{} = scope, id) do
    scope
    |> get_character!(id)
    |> Repo.delete()
  end

  defp next_available_slot(%Scope{user: %User{id: user_id}}), do: next_available_slot(user_id)

  defp next_available_slot(user_id) do
    used_slots =
      Character
      |> where([character], character.user_id == ^user_id)
      |> select([character], character.slot)
      |> Repo.all()

    Enum.find(1..@max_slots, &(&1 not in used_slots))
  end

  defp roster_full_changeset(user) do
    %Character{user_id: user.id}
    |> change()
    |> add_error(:slot, "all 8 character slots are occupied")
  end
end
