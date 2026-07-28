defmodule Grimmorts.Loot do
  @moduledoc """
  Independent personal loot offers and atomically claimable public drops.

  Offers own a durable item instance from creation. Taking places it in the
  owner's inventory; leaving (or waiting sixty seconds) publishes that exact
  item for five minutes. A row lock makes simultaneous public claims resolve to
  one winner.
  """

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Characters
  alias Grimmorts.Characters.Character
  alias Grimmorts.Economy
  alias Grimmorts.Inventory
  alias Grimmorts.Inventory.ItemInstance
  alias Grimmorts.Loot.{ExpireDropWorker, LootAllocation, PublicDrop, ReleaseWorker}
  alias Grimmorts.Quests
  alias Grimmorts.Repo

  @personal_offer_seconds 60
  @public_drop_seconds 5 * 60
  @claim_radius_centimetres 500

  def list_allocations(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)

    LootAllocation
    |> where([allocation], allocation.character_id == ^character.id)
    |> order_by([allocation], desc: allocation.offered_at)
    |> Repo.all()
  end

  def list_pending_allocations(
        %Scope{} = scope,
        character_id,
        now \\ DateTime.utc_now(:microsecond)
      ) do
    character = Characters.get_character!(scope, character_id)

    LootAllocation
    |> where(
      [allocation],
      allocation.character_id == ^character.id and allocation.status == "offered" and
        allocation.releases_at > ^now
    )
    |> order_by([allocation], asc: allocation.releases_at)
    |> Repo.all()
  end

  def list_public_drops(zone_instance_key, now \\ DateTime.utc_now(:microsecond)) do
    PublicDrop
    |> where(
      [drop],
      drop.zone_instance_key == ^zone_instance_key and drop.status == "available" and
        drop.expires_at > ^now
    )
    |> order_by([drop], asc: drop.inserted_at)
    |> preload([:item_instance])
    |> Repo.all()
  end

  def list_visible_public_drops(
        zone_instance_key,
        character_id,
        now \\ DateTime.utc_now(:microsecond)
      )
      when is_binary(character_id) do
    PublicDrop
    |> where(
      [drop],
      drop.zone_instance_key == ^zone_instance_key and drop.status == "available" and
        drop.expires_at > ^now and
        (is_nil(drop.owner_character_id) or drop.owner_character_id == ^character_id or
           is_nil(drop.owner_until) or drop.owner_until <= ^now)
    )
    |> order_by([drop], asc: drop.inserted_at)
    |> preload([:item_instance])
    |> Repo.all()
  end

  def get_public_drop(drop_id) do
    with {:ok, drop_id} <- Ecto.UUID.cast(drop_id),
         %PublicDrop{} = drop <- Repo.get(PublicDrop, drop_id) do
      {:ok, Repo.preload(drop, :item_instance)}
    else
      _not_found -> {:error, :drop_not_found}
    end
  end

  @doc """
  Creates an idempotent personal allocation and its item.

  `source_key` identifies the kill/allocation roll; callers should include an
  ordinal when one source can award two copies of the same template.
  """
  def offer(%Scope{} = scope, character_id, attrs) do
    character = Characters.get_character!(scope, character_id)
    offer(character.id, attrs)
  end

  @doc false
  def offer(character_id, attrs) when is_binary(character_id) and is_map(attrs) do
    attrs = normalize_offer_attrs(attrs)

    transact_or_run(fn ->
      _locked_character = lock_character(character_id)

      case existing_allocation(character_id, attrs) do
        %LootAllocation{} = existing ->
          {:ok, existing}

        nil ->
          with {:ok, item} <- create_allocated_item(character_id, attrs),
               {:ok, allocation} <- insert_allocation(character_id, item.id, attrs),
               {:ok, _job} <- schedule_release(allocation) do
            {:ok, allocation}
          end
      end
    end)
  end

  def decide(%Scope{} = scope, character_id, allocation_id, decision)
      when decision in ["taken", "released"] do
    character = Characters.get_character!(scope, character_id)
    now = DateTime.utc_now(:microsecond)

    Repo.transact(fn ->
      _locked_character = lock_character(character.id)

      result =
        case lock_allocation(allocation_id, character.id) do
          nil ->
            {:error, :allocation_not_found}

          %LootAllocation{status: ^decision} = allocation ->
            {:ok, allocation}

          %LootAllocation{status: status} when status != "offered" ->
            {:error, :already_decided}

          %LootAllocation{} = allocation ->
            if DateTime.compare(allocation.releases_at, now) != :gt do
              with {:ok, released, _drop} <- release_locked(allocation, now) do
                {:ok, {:offer_expired, released}}
              end
            else
              decide_locked(allocation, decision, now)
            end
        end

      with {:ok, decision_result} <- result,
           :ok <- maybe_enqueue_personal_loot_objective(decision_result, character.id) do
        {:ok, decision_result}
      end
    end)
  end

  @doc false
  def release_due_allocation(allocation_id, now \\ DateTime.utc_now(:microsecond)) do
    Repo.transact(fn ->
      case Repo.one(
             from(allocation in LootAllocation,
               where: allocation.id == ^allocation_id,
               lock: "FOR UPDATE"
             )
           ) do
        nil ->
          {:ok, :allocation_missing}

        %LootAllocation{status: status} when status != "offered" ->
          {:ok, :already_decided}

        %LootAllocation{} = allocation ->
          if DateTime.compare(allocation.releases_at, now) == :gt do
            {:ok, :not_due}
          else
            with {:ok, released, _drop} <- release_locked(allocation, now) do
              {:ok, released}
            end
          end
      end
    end)
  end

  @doc """
  Claims a public drop after authoritative proximity and line-of-sight checks.

  The qualification map must contain the claimant's server-known
  `zone_instance_key`, quantized position, and `line_of_sight?: true`.
  """
  def claim_public_drop(%Scope{} = scope, character_id, drop_id, qualification) do
    character = Characters.get_character!(scope, character_id)
    qualification = normalize_qualification(qualification)
    now = DateTime.utc_now(:microsecond)

    Repo.transact(fn ->
      _locked_character = lock_character(character.id)

      case lock_drop(drop_id) do
        nil ->
          {:error, :drop_not_found}

        %PublicDrop{status: "claimed", claimed_by_character_id: claimant_id} = drop
        when claimant_id == character.id ->
          {:ok, drop}

        %PublicDrop{status: status} when status != "available" ->
          {:error, :already_claimed}

        %PublicDrop{} = drop ->
          with :ok <- ensure_not_expired(drop, now),
               :ok <- qualify_claim(drop, qualification),
               :ok <- ensure_owner_lock(drop, character.id, now),
               {:ok, _slot} <-
                 Inventory.transfer_ground_item(character.id, drop.item_instance_id),
               {:ok, claimed_drop} <-
                 drop
                 |> change(
                   status: "claimed",
                   claimed_by_character_id: character.id,
                   claimed_at: now
                 )
                 |> Repo.update() do
            {:ok, claimed_drop}
          end
      end
    end)
  end

  def claim_public_drop(%Scope{} = scope, character_id, drop_id) do
    _character = Characters.get_character!(scope, character_id)
    _drop_id = drop_id
    {:error, :claim_qualification_required}
  end

  @doc false
  def expire_public_drop(drop_id, now \\ DateTime.utc_now(:microsecond)) do
    Repo.transact(fn ->
      case lock_drop(drop_id) do
        nil ->
          {:ok, :drop_missing}

        %PublicDrop{status: status} when status != "available" ->
          {:ok, :not_available}

        %PublicDrop{} = drop ->
          if DateTime.compare(drop.expires_at, now) == :gt do
            {:ok, :not_due}
          else
            item = Repo.get!(ItemInstance, drop.item_instance_id)

            with {:ok, _drop} <- Repo.delete(drop),
                 {:ok, _item} <- Inventory.delete_item_tree(item) do
              {:ok, :expired}
            end
          end
      end
    end)
  end

  def split_kill_coin(character_ids, total_coin, reward_key, metadata \\ %{}) do
    Economy.split_kill_coin(character_ids, total_coin, reward_key, metadata)
  end

  defp decide_locked(allocation, "taken", now) do
    with {:ok, _slot} <-
           Inventory.store_owned_item(allocation.character_id, allocation.item_instance_id),
         {:ok, taken} <-
           allocation
           |> change(status: "taken", decided_at: now)
           |> Repo.update() do
      {:ok, taken}
    end
  end

  defp decide_locked(allocation, "released", now) do
    with {:ok, released, _drop} <- release_locked(allocation, now) do
      {:ok, released}
    end
  end

  defp maybe_enqueue_personal_loot_objective(
         %LootAllocation{status: "taken"} = allocation,
         character_id
       ) do
    Quests.enqueue_zone_events(allocation.zone_instance_key, [
      %{
        type: "quest_objective",
        event_key: "personal-loot:#{allocation.id}",
        character_id: character_id,
        actor_id: 0,
        entity_id: 0,
        objective: "loot",
        target: "personal_loot",
        server_tick: 0
      }
    ])
  end

  defp maybe_enqueue_personal_loot_objective(_decision_result, _character_id), do: :ok

  defp release_locked(allocation, now) do
    drop_attrs = %{
      item_instance_id: allocation.item_instance_id,
      zone_key: allocation.zone_key,
      zone_instance_key: allocation.zone_instance_key,
      position_x: allocation.position_x,
      position_y: allocation.position_y,
      position_z: allocation.position_z,
      expires_at: DateTime.add(now, @public_drop_seconds, :second)
    }

    with {:ok, drop} <- %PublicDrop{} |> PublicDrop.changeset(drop_attrs) |> Repo.insert(),
         {:ok, released} <-
           allocation
           |> change(status: "released", decided_at: now)
           |> Repo.update(),
         {:ok, _job} <- schedule_expiration(drop) do
      {:ok, released, drop}
    end
  end

  defp create_allocated_item(character_id, attrs) do
    item_attrs = %{
      template_key: Map.fetch!(attrs, :template_key),
      quantity: Map.get(attrs, :quantity, 1),
      durability: Map.get(attrs, :durability),
      container_capacity: Map.get(attrs, :container_capacity),
      metadata: Map.get(attrs, :item_metadata, %{})
    }

    %ItemInstance{character_id: character_id}
    |> ItemInstance.internal_changeset(item_attrs)
    |> Repo.insert()
  end

  defp insert_allocation(character_id, item_id, attrs) do
    %LootAllocation{character_id: character_id}
    |> LootAllocation.changeset(Map.put(attrs, :item_instance_id, item_id))
    |> Repo.insert()
  end

  defp existing_allocation(character_id, attrs) do
    Repo.get_by(LootAllocation,
      character_id: character_id,
      source_key: Map.get(attrs, :source_key),
      template_key: Map.get(attrs, :template_key)
    )
  end

  defp lock_allocation(allocation_id, character_id) do
    Repo.one(
      from(allocation in LootAllocation,
        where: allocation.id == ^allocation_id and allocation.character_id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_drop(drop_id) do
    Repo.one(
      from(drop in PublicDrop,
        where: drop.id == ^drop_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_character(character_id) do
    Repo.one!(
      from(character in Character,
        where: character.id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp ensure_not_expired(drop, now) do
    if DateTime.compare(drop.expires_at, now) == :gt,
      do: :ok,
      else: {:error, :drop_expired}
  end

  defp ensure_owner_lock(drop, character_id, now) do
    owner_allowed? =
      is_nil(drop.owner_character_id) or is_nil(drop.owner_until) or
        DateTime.compare(drop.owner_until, now) != :gt or
        drop.owner_character_id == character_id

    if owner_allowed?, do: :ok, else: {:error, :owner_locked}
  end

  defp qualify_claim(drop, qualification) do
    with true <- Map.get(qualification, :line_of_sight?) == true,
         true <-
           Map.get(qualification, :zone_instance_key) == drop.zone_instance_key,
         {x, y, z} when is_integer(x) and is_integer(y) and is_integer(z) <-
           {
             Map.get(qualification, :position_x),
             Map.get(qualification, :position_y),
             Map.get(qualification, :position_z)
           },
         true <- within_claim_radius?(drop, x, y, z) do
      :ok
    else
      false -> {:error, :not_qualified}
      _other -> {:error, :invalid_qualification}
    end
  end

  defp within_claim_radius?(drop, x, y, z) do
    dx = drop.position_x - x
    dy = drop.position_y - y
    dz = drop.position_z - z

    dx * dx + dy * dy + dz * dz <=
      @claim_radius_centimetres * @claim_radius_centimetres
  end

  defp normalize_offer_attrs(attrs) do
    now = DateTime.utc_now(:microsecond)

    attrs
    |> normalize_known_keys(%{
      "source_key" => :source_key,
      "template_key" => :template_key,
      "quantity" => :quantity,
      "durability" => :durability,
      "container_capacity" => :container_capacity,
      "item_metadata" => :item_metadata,
      "offered_at" => :offered_at,
      "releases_at" => :releases_at,
      "zone_key" => :zone_key,
      "zone_instance_key" => :zone_instance_key,
      "position_x" => :position_x,
      "position_y" => :position_y,
      "position_z" => :position_z
    })
    |> Map.put_new(:offered_at, now)
    |> Map.put_new(:releases_at, DateTime.add(now, @personal_offer_seconds, :second))
    |> Map.put_new(:zone_key, "gloamreach")
    |> Map.put_new(:zone_instance_key, "gloamreach-1")
    |> Map.put_new(:position_x, 0)
    |> Map.put_new(:position_y, 0)
    |> Map.put_new(:position_z, 0)
  end

  defp normalize_qualification(attrs) do
    normalize_known_keys(attrs, %{
      "zone_instance_key" => :zone_instance_key,
      "position_x" => :position_x,
      "position_y" => :position_y,
      "position_z" => :position_z,
      "line_of_sight?" => :line_of_sight?
    })
  end

  defp normalize_known_keys(attrs, mappings) do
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

  defp schedule_release(allocation) do
    %{allocation_id: allocation.id}
    |> ReleaseWorker.new(scheduled_at: allocation.releases_at)
    |> Oban.insert()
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
