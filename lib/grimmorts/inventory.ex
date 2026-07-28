defmodule Grimmorts.Inventory do
  @moduledoc """
  Durable item placement across sixteen equipment slots and four bag slots.

  Items are moved with row locks and unique database constraints. Bags can
  never be nested; dropping, claiming, expiring, or destroying a bag treats the
  bag and every contained item as one atomic ownership unit.
  """

  import Ecto.Query, warn: false

  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Characters
  alias Grimmorts.Characters.Character
  alias Grimmorts.Content
  alias Grimmorts.Inventory.{InventorySlot, ItemInstance}
  alias Grimmorts.Loot.{ExpireDropWorker, PublicDrop}
  alias Grimmorts.Repo

  @bag_slot_count 4
  @drop_owner_seconds 30
  @drop_public_seconds 5 * 60

  def equipment_slots, do: InventorySlot.equipment_slots()
  def bag_slot_count, do: @bag_slot_count
  def destroy_confirmation(bag_id), do: "DESTROY #{bag_id}"

  def list_items(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)
    ground_item_ids = available_ground_item_ids()

    ItemInstance
    |> join(:inner, [item], slot in InventorySlot, on: slot.item_instance_id == item.id)
    |> where(
      [item, slot],
      item.character_id == ^character.id and item.id not in subquery(ground_item_ids) and
        (is_nil(slot.container_item_id) or
           slot.container_item_id not in subquery(ground_item_ids))
    )
    |> distinct(true)
    |> order_by([item], asc: item.inserted_at)
    |> Repo.all()
  end

  def list_slots(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)
    ground_item_ids = available_ground_item_ids()

    InventorySlot
    |> where(
      [slot],
      slot.character_id == ^character.id and
        slot.item_instance_id not in subquery(ground_item_ids) and
        (is_nil(slot.container_item_id) or
           slot.container_item_id not in subquery(ground_item_ids))
    )
    |> preload([:item_instance, :container_item])
    |> Repo.all()
  end

  def create_item(%Scope{} = scope, character_id, attrs) do
    character = Characters.get_character!(scope, character_id)

    %ItemInstance{character_id: character.id}
    |> ItemInstance.internal_changeset(attrs)
    |> Repo.insert()
  end

  def place_item(%Scope{} = scope, character_id, item_id, attrs) do
    character = Characters.get_character!(scope, character_id)
    destination = normalize_destination(attrs)

    Repo.transact(fn ->
      with %ItemInstance{} = item <- lock_owned_item(character.id, item_id),
           nil <- lock_item_slot(item.id),
           location when is_binary(location) <- destination[:location],
           :ok <- validate_item_location(character, item, location, destination),
           :ok <- validate_equipment_destination(item, destination),
           :ok <- ensure_destination_available(character.id, nil, destination) do
        %InventorySlot{character_id: character.id, item_instance_id: item.id}
        |> InventorySlot.internal_changeset(destination)
        |> Repo.insert()
      else
        nil -> {:error, :item_not_found_or_already_placed}
        {:error, reason} -> {:error, reason}
        _other -> {:error, :invalid_location}
      end
    end)
  end

  @doc """
  Moves an owned, placed item between equipment and inventory containers.

  The current slot and destination are locked in one transaction. Equipment
  compatibility is derived from versioned item content rather than trusted
  client metadata.
  """
  def move_item(%Scope{} = scope, character_id, item_id, attrs) do
    character = Characters.get_character!(scope, character_id)
    destination = normalize_destination(attrs)

    Repo.transact(fn ->
      with %ItemInstance{} = item <- lock_owned_item(character.id, item_id),
           %InventorySlot{} = current_slot <- lock_item_slot(item.id),
           location when is_binary(location) <- destination[:location],
           :ok <- validate_item_location(character, item, location, destination),
           :ok <- validate_equipment_destination(item, destination),
           :ok <- ensure_destination_available(character.id, current_slot.id, destination) do
        current_slot
        |> InventorySlot.internal_changeset(destination)
        |> Repo.update()
      else
        nil -> {:error, :item_not_found}
        {:error, reason} -> {:error, reason}
        _other -> {:error, :invalid_location}
      end
    end)
  end

  @doc """
  Places an already-owned, unplaced item into the first legal storage slot.

  This is an internal server API used by loot transactions. It joins an
  existing transaction when one is active.
  """
  def store_owned_item(character_id, item_id) do
    transact_or_run(fn ->
      with %ItemInstance{} = item <- lock_owned_item(character_id, item_id),
           nil <- lock_item_slot(item.id) do
        attach_to_available_storage(character_id, item)
      else
        %InventorySlot{} -> {:error, :item_already_placed}
        nil -> {:error, :item_not_found}
      end
    end)
  end

  @doc false
  def transfer_ground_item(character_id, item_id) do
    transact_or_run(fn ->
      with %Character{} <- lock_character(character_id),
           %ItemInstance{} = item <- lock_item(item_id),
           nil <- lock_item_slot(item.id),
           {:ok, destination_slot} <- attach_to_available_storage(character_id, item),
           {:ok, _item} <-
             item |> Ecto.Changeset.change(character_id: character_id) |> Repo.update(),
           {_, _} <-
             from(content in ItemInstance,
               join: slot in InventorySlot,
               on: slot.item_instance_id == content.id,
               where: slot.container_item_id == ^item.id
             )
             |> Repo.update_all(set: [character_id: character_id]),
           {_, _} <-
             from(slot in InventorySlot, where: slot.container_item_id == ^item.id)
             |> Repo.update_all(set: [character_id: character_id]) do
        {:ok, destination_slot}
      else
        %InventorySlot{} -> {:error, :item_already_placed}
        nil -> {:error, :item_not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  def destroy_bag(%Scope{} = scope, character_id, bag_id) do
    _character = Characters.get_character!(scope, character_id)
    {:error, {:confirmation_required, destroy_confirmation(bag_id)}}
  end

  def destroy_bag(%Scope{} = scope, character_id, bag_id, confirmation) do
    character = Characters.get_character!(scope, character_id)

    if confirmation == destroy_confirmation(bag_id) do
      Repo.transact(fn ->
        case lock_owned_item(character.id, bag_id) do
          nil ->
            {:error, :bag_not_found}

          %ItemInstance{container_capacity: nil} ->
            {:error, :not_a_bag}

          %ItemInstance{} = bag ->
            case lock_item_slot(bag.id) do
              %InventorySlot{} -> delete_item_tree(bag)
              nil -> {:error, :bag_not_in_inventory}
            end
        end
      end)
    else
      {:error, {:confirmation_required, destroy_confirmation(bag_id)}}
    end
  end

  @doc """
  Drops an equipped bag and all contents as one ground container.

  It is owner-only for thirty seconds, then public for a full five minutes.
  """
  def drop_bag(%Scope{} = scope, character_id, bag_id, location_attrs) do
    character = Characters.get_character!(scope, character_id)
    location_attrs = normalize_location_keys(location_attrs)

    Repo.transact(fn ->
      with %Character{} <- lock_character(character.id),
           %ItemInstance{} = bag <- lock_owned_item(character.id, bag_id),
           :ok <- ensure_bag(bag),
           %InventorySlot{} = slot <- lock_equipped_bag_slot(character.id, bag.id),
           :ok <- validate_ground_location(location_attrs) do
        now = DateTime.utc_now(:microsecond)
        owner_until = DateTime.add(now, @drop_owner_seconds, :second)
        expires_at = DateTime.add(owner_until, @drop_public_seconds, :second)

        drop_attrs =
          Map.merge(location_attrs, %{
            item_instance_id: bag.id,
            owner_character_id: character.id,
            owner_until: owner_until,
            expires_at: expires_at
          })

        with {:ok, _slot} <- Repo.delete(slot),
             {:ok, drop} <-
               %PublicDrop{}
               |> PublicDrop.changeset(drop_attrs)
               |> Repo.insert(),
             {:ok, _job} <- schedule_expiration(drop) do
          {:ok, drop}
        end
      else
        nil -> {:error, :bag_not_found_or_not_equipped}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  @doc false
  def delete_item_tree(%ItemInstance{} = root_item) do
    transact_or_run(fn -> do_delete_item_tree(root_item) end)
  end

  defp do_delete_item_tree(root_item) do
    content_item_ids =
      from(slot in InventorySlot,
        where: slot.container_item_id == ^root_item.id,
        select: slot.item_instance_id
      )

    Repo.delete_all(
      from(item in ItemInstance,
        where: item.id in subquery(content_item_ids)
      )
    )

    case Repo.delete(root_item) do
      {:ok, deleted_item} -> {:ok, deleted_item}
      {:error, reason} -> {:error, reason}
    end
  end

  defp attach_to_available_storage(
         character_id,
         %ItemInstance{
           container_capacity: capacity
         } = bag
       )
       when is_integer(capacity) do
    case first_open_bag_slot(character_id) do
      nil ->
        {:error, :bag_slots_full}

      slot_index ->
        %InventorySlot{character_id: character_id, item_instance_id: bag.id}
        |> InventorySlot.internal_changeset(%{location: "bag", slot_index: slot_index})
        |> Repo.insert()
    end
  end

  defp attach_to_available_storage(character_id, %ItemInstance{} = item) do
    case first_open_content_slot(character_id) do
      nil ->
        {:error, :inventory_full}

      {bag_id, slot_index} ->
        %InventorySlot{character_id: character_id, item_instance_id: item.id}
        |> InventorySlot.internal_changeset(%{
          location: "bag_content",
          container_item_id: bag_id,
          slot_index: slot_index
        })
        |> Repo.insert()
    end
  end

  defp first_open_bag_slot(character_id) do
    used =
      InventorySlot
      |> where([slot], slot.character_id == ^character_id and slot.location == "bag")
      |> select([slot], slot.slot_index)
      |> lock("FOR UPDATE")
      |> Repo.all()
      |> MapSet.new()

    Enum.find(0..(@bag_slot_count - 1), &(not MapSet.member?(used, &1)))
  end

  defp first_open_content_slot(character_id) do
    equipped_bags =
      ItemInstance
      |> join(:inner, [bag], bag_slot in InventorySlot, on: bag_slot.item_instance_id == bag.id)
      |> where(
        [bag, bag_slot],
        bag.character_id == ^character_id and bag_slot.location == "bag" and
          not is_nil(bag.container_capacity)
      )
      |> order_by([_bag, bag_slot], asc: bag_slot.slot_index)
      |> select([bag, _bag_slot], {bag.id, bag.container_capacity})
      |> lock("FOR UPDATE")
      |> Repo.all()

    Enum.find_value(equipped_bags, fn {bag_id, capacity} ->
      used =
        InventorySlot
        |> where(
          [slot],
          slot.container_item_id == ^bag_id and slot.location == "bag_content"
        )
        |> select([slot], slot.slot_index)
        |> lock("FOR UPDATE")
        |> Repo.all()
        |> MapSet.new()

      case Enum.find(0..(capacity - 1), &(not MapSet.member?(used, &1))) do
        nil -> nil
        slot_index -> {bag_id, slot_index}
      end
    end)
  end

  defp validate_item_location(_character, %ItemInstance{container_capacity: nil}, "bag", _attrs),
    do: {:error, :not_a_bag}

  defp validate_item_location(
         _character,
         %ItemInstance{container_capacity: capacity},
         "bag_content",
         _attrs
       )
       when not is_nil(capacity),
       do: {:error, :nested_bags_not_allowed}

  defp validate_item_location(character, _item, "bag_content", attrs) do
    container_item_id =
      Map.get(attrs, :container_item_id) || Map.get(attrs, "container_item_id")

    slot_index = Map.get(attrs, :slot_index) || Map.get(attrs, "slot_index")

    case Repo.get_by(ItemInstance,
           id: container_item_id,
           character_id: character.id
         ) do
      %ItemInstance{container_capacity: capacity}
      when is_integer(capacity) and is_integer(slot_index) and slot_index >= 0 and
             slot_index < capacity ->
        if equipped_bag?(character.id, container_item_id),
          do: :ok,
          else: {:error, :bag_not_equipped}

      %ItemInstance{container_capacity: nil} ->
        {:error, :not_a_bag}

      %ItemInstance{} ->
        {:error, :bag_slot_out_of_range}

      nil ->
        {:error, :bag_not_found}
    end
  end

  defp validate_item_location(_character, _item, _location, _attrs), do: :ok

  defp validate_equipment_destination(
         %ItemInstance{container_capacity: capacity},
         %{location: "equipment"}
       )
       when is_integer(capacity),
       do: {:error, :bags_cannot_be_equipped}

  defp validate_equipment_destination(
         %ItemInstance{template_key: template_key},
         %{location: "equipment", equipment_slot: equipment_slot}
       ) do
    with {:ok, definition} <- Content.get("items", template_key),
         expected when is_binary(expected) <- definition["slot"],
         true <- equipment_slot == equipment_slot_name(expected) do
      :ok
    else
      :error -> {:error, :unknown_item_template}
      false -> {:error, :wrong_equipment_slot}
      _other -> {:error, :item_not_equippable}
    end
  end

  defp validate_equipment_destination(_item, _destination), do: :ok

  defp equipment_slot_name("main_hand"), do: "primary"
  defp equipment_slot_name("off_hand"), do: "secondary"
  defp equipment_slot_name("trinket_1"), do: "charm"
  defp equipment_slot_name(slot), do: slot

  defp ensure_destination_available(character_id, current_slot_id, destination) do
    excluded_slot_id = current_slot_id || "00000000-0000-0000-0000-000000000000"

    occupied? =
      case destination do
        %{location: "equipment", equipment_slot: equipment_slot} ->
          Repo.exists?(
            from(slot in InventorySlot,
              where:
                slot.character_id == ^character_id and slot.id != ^excluded_slot_id and
                  slot.location == "equipment" and slot.equipment_slot == ^equipment_slot
            )
          )

        %{location: "bag_content", container_item_id: container_id, slot_index: slot_index} ->
          Repo.exists?(
            from(slot in InventorySlot,
              where:
                slot.id != ^excluded_slot_id and slot.location == "bag_content" and
                  slot.container_item_id == ^container_id and slot.slot_index == ^slot_index
            )
          )

        %{location: location, slot_index: slot_index}
        when location in ["bag", "inventory"] ->
          Repo.exists?(
            from(slot in InventorySlot,
              where:
                slot.character_id == ^character_id and slot.id != ^excluded_slot_id and
                  slot.location == ^location and slot.slot_index == ^slot_index
            )
          )

        _destination ->
          false
      end

    if occupied?, do: {:error, :destination_occupied}, else: :ok
  end

  defp equipped_bag?(character_id, bag_id) do
    Repo.exists?(
      from(slot in InventorySlot,
        where:
          slot.character_id == ^character_id and slot.item_instance_id == ^bag_id and
            slot.location == "bag"
      )
    )
  end

  defp lock_character(character_id) do
    Repo.one(
      from(character in Character,
        where: character.id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_item(item_id) do
    Repo.one(from(item in ItemInstance, where: item.id == ^item_id, lock: "FOR UPDATE"))
  end

  defp lock_owned_item(character_id, item_id) do
    Repo.one(
      from(item in ItemInstance,
        where: item.id == ^item_id and item.character_id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_item_slot(item_id) do
    Repo.one(
      from(slot in InventorySlot,
        where: slot.item_instance_id == ^item_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_equipped_bag_slot(character_id, bag_id) do
    Repo.one(
      from(slot in InventorySlot,
        where:
          slot.character_id == ^character_id and slot.item_instance_id == ^bag_id and
            slot.location == "bag",
        lock: "FOR UPDATE"
      )
    )
  end

  defp ensure_bag(%ItemInstance{container_capacity: capacity}) when is_integer(capacity), do: :ok
  defp ensure_bag(%ItemInstance{}), do: {:error, :not_a_bag}

  defp validate_ground_location(attrs) do
    required = [:zone_key, :zone_instance_key, :position_x, :position_y, :position_z]

    if Enum.all?(required, &Map.has_key?(attrs, &1)),
      do: :ok,
      else: {:error, :invalid_ground_location}
  end

  defp normalize_location_keys(attrs) do
    mappings = %{
      "zone_key" => :zone_key,
      "zone_instance_key" => :zone_instance_key,
      "position_x" => :position_x,
      "position_y" => :position_y,
      "position_z" => :position_z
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

  defp normalize_destination(attrs) do
    normalized =
      Enum.reduce(attrs, %{}, fn
        {key, value}, destination when is_atom(key) ->
          Map.put(destination, key, value)

        {"location", value}, destination ->
          Map.put(destination, :location, value)

        {"equipment_slot", value}, destination ->
          Map.put(destination, :equipment_slot, value)

        {"container_item_id", value}, destination ->
          Map.put(destination, :container_item_id, value)

        {"slot_index", value}, destination ->
          Map.put(destination, :slot_index, value)

        {_key, _value}, destination ->
          destination
      end)

    case normalized[:location] do
      "equipment" ->
        %{
          location: "equipment",
          equipment_slot: normalized[:equipment_slot],
          container_item_id: nil,
          slot_index: nil
        }

      "bag_content" ->
        %{
          location: "bag_content",
          equipment_slot: nil,
          container_item_id: normalized[:container_item_id],
          slot_index: normalized[:slot_index]
        }

      location when location in ["bag", "inventory"] ->
        %{
          location: location,
          equipment_slot: nil,
          container_item_id: nil,
          slot_index: normalized[:slot_index]
        }

      _location ->
        normalized
    end
  end

  defp available_ground_item_ids do
    from(drop in PublicDrop,
      where: drop.status == "available",
      select: drop.item_instance_id
    )
  end

  defp schedule_expiration(drop) do
    %{drop_id: drop.id}
    |> ExpireDropWorker.new(scheduled_at: drop.expires_at)
    |> Oban.insert()
  end

  defp transact_or_run(fun) do
    if Repo.in_transaction?(), do: fun.(), else: Repo.transact(fun)
  end
end
