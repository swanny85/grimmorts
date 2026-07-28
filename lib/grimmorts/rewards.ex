defmodule Grimmorts.Rewards do
  @moduledoc """
  Durable bridge between authoritative NPC defeats and persistent progression.

  Zone processes first commit an Oban job keyed by the deterministic `kill_id`.
  The worker then applies coin, XP/debt, quest objectives, quest completion
  rewards, and independent personal-loot rolls in one database transaction.
  A reward receipt and advisory lock make every defeat safe to replay.
  """

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias Ecto.Adapters.SQL
  alias Grimmorts.Characters.Character
  alias Grimmorts.Content
  alias Grimmorts.Economy
  alias Grimmorts.Loot
  alias Grimmorts.Outbox.Event
  alias Grimmorts.Quests
  alias Grimmorts.Repo
  alias Grimmorts.Rewards.{Receipt, Worker}

  @max_level 5

  def enqueue_zone_events(zone_instance_key, events)
      when is_binary(zone_instance_key) and is_list(events) do
    events
    |> Enum.filter(&(event_value(&1, :type) == "npc_defeated"))
    |> Enum.reduce_while(:ok, fn event, :ok ->
      event = stringify_keys(event)
      kill_id = event["kill_id"]

      job =
        Worker.new(%{
          kill_id: kill_id,
          zone_instance_key: zone_instance_key,
          event: event
        })

      case Oban.insert(job) do
        {:ok, _job} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  def process_npc_defeat(zone_instance_key, raw_event)
      when is_binary(zone_instance_key) and is_map(raw_event) do
    event = normalize_event(raw_event)

    with :ok <- validate_event(event) do
      Repo.transact(fn ->
        lock_kill_id(event.kill_id)

        case Repo.get_by(Receipt, kill_id: event.kill_id) do
          %Receipt{} = receipt ->
            {:ok, {:already_processed, receipt}}

          nil ->
            apply_defeat(zone_instance_key, event)
        end
      end)
      |> normalize_result()
    end
  end

  def process_npc_defeat(_zone_instance_key, _event), do: {:error, :invalid_event}

  def character_progress(character_ids) when is_list(character_ids) do
    ids = character_ids |> Enum.uniq() |> Enum.sort()

    Character
    |> where([character], character.id in ^ids)
    |> order_by([character], asc: character.id)
    |> select([character], %{
      character_id: character.id,
      experience: character.experience,
      experience_debt: character.experience_debt,
      level: character.level
    })
    |> Repo.all()
  end

  defp apply_defeat(zone_instance_key, event) do
    characters = lock_characters(event.eligible_character_ids)
    recipient_ids = Enum.map(characters, & &1.id)
    now = DateTime.utc_now(:microsecond)

    receipt_attrs = %{
      kill_id: event.kill_id,
      zone_instance_key: zone_instance_key,
      server_tick: event.server_tick,
      npc_key: event.npc_id,
      recipient_ids: recipient_ids,
      event_payload: stringify_keys(event.raw),
      processed_at: now
    }

    with {:ok, receipt} <- %Receipt{} |> Receipt.changeset(receipt_attrs) |> Repo.insert(),
         :ok <- split_coin(recipient_ids, event),
         {:ok, summaries} <-
           apply_character_rewards(characters, zone_instance_key, event, now),
         {:ok, _outbox} <- insert_outbox(receipt, event, summaries, now) do
      {:ok, {:processed, receipt}}
    end
  end

  defp split_coin([], _event), do: :ok
  defp split_coin(_recipient_ids, %{coin: 0}), do: :ok

  defp split_coin(recipient_ids, event) do
    case Economy.split_kill_coin(
           recipient_ids,
           event.coin,
           event.kill_id,
           %{
             "npc_id" => event.npc_id,
             "server_tick" => event.server_tick
           }
         ) do
      {:ok, _status, _entries} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_character_rewards(characters, zone_instance_key, event, now) do
    base_xp = base_kill_xp(event.npc_id, event.ultra_rare)

    Enum.reduce_while(characters, {:ok, []}, fn character, {:ok, summaries} ->
      with {:ok, quest_result} <- Quests.advance_kill(character.id, event.npc_id, now),
           :ok <- grant_quest_coin(character.id, quest_result.completed, event.kill_id),
           {:ok, updated_character} <-
             grant_experience(
               character,
               base_xp + quest_xp(quest_result.completed)
             ),
           {:ok, allocations} <-
             allocate_personal_loot(character, zone_instance_key, event) do
        summary = %{
          character_id: character.id,
          experience: updated_character.experience,
          experience_debt: updated_character.experience_debt,
          level: updated_character.level,
          completed_quests: Enum.map(quest_result.completed, & &1["id"]),
          loot_allocation_ids: Enum.map(allocations, & &1.id)
        }

        {:cont, {:ok, [summary | summaries]}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, summaries} -> {:ok, Enum.reverse(summaries)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp grant_quest_coin(character_id, completed_quests, kill_id) do
    Enum.reduce_while(completed_quests, :ok, fn quest, :ok ->
      case Economy.apply_entry(character_id, %{
             idempotency_key: "quest_completion:#{character_id}:#{quest["id"]}",
             reason: "quest_completion",
             amount: quest["coin"],
             metadata: %{
               "quest_id" => quest["id"],
               "completion_kill_id" => kill_id
             }
           }) do
        {:ok, _entry} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp grant_experience(character, amount) do
    debt_paid = min(character.experience_debt, amount)
    earned = amount - debt_paid
    experience = character.experience + earned

    character
    |> change(
      experience_debt: character.experience_debt - debt_paid,
      experience: experience,
      level: max(character.level, level_for_experience(experience))
    )
    |> Repo.update()
  end

  defp allocate_personal_loot(character, zone_instance_key, event) do
    case Content.get("loot_tables", event.loot_table_id) do
      {:ok, table} ->
        rolls = max(table["rolls"] || 1, 1)

        0..(rolls - 1)
        |> Enum.reduce_while({:ok, []}, fn roll_index, {:ok, allocations} ->
          case roll_entry(table["entries"], event.kill_id, character.id, roll_index) do
            %{"nothing" => true} ->
              {:cont, {:ok, allocations}}

            %{"item_id" => item_id} ->
              item_definition = Content.fetch!("items", item_id)

              attrs = %{
                source_key: "#{event.kill_id}:roll:#{roll_index}",
                template_key: item_id,
                container_capacity:
                  if(item_definition["type"] == "bag",
                    do: item_definition["capacity"],
                    else: nil
                  ),
                item_metadata: %{
                  "kill_id" => event.kill_id,
                  "npc_id" => event.npc_id,
                  "ultra_rare" => event.ultra_rare
                },
                zone_key: "gloamreach",
                zone_instance_key: zone_instance_key,
                position_x: event.x,
                position_y: 0,
                position_z: event.z
              }

              case Loot.offer(character.id, attrs) do
                {:ok, allocation} -> {:cont, {:ok, [allocation | allocations]}}
                {:error, reason} -> {:halt, {:error, reason}}
              end

            nil ->
              {:halt, {:error, :invalid_loot_table}}
          end
        end)
        |> case do
          {:ok, allocations} -> {:ok, Enum.reverse(allocations)}
          {:error, reason} -> {:error, reason}
        end

      :error ->
        {:error, :loot_table_not_found}
    end
  end

  defp roll_entry(entries, kill_id, character_id, roll_index) when is_list(entries) do
    total_weight = Enum.sum(Enum.map(entries, & &1["weight"]))

    if total_weight > 0 do
      roll = rem(deterministic_integer("#{kill_id}:#{character_id}:#{roll_index}"), total_weight)

      {_cursor, selected} =
        Enum.reduce_while(entries, {0, nil}, fn entry, {cursor, _selected} ->
          next_cursor = cursor + entry["weight"]

          if roll < next_cursor,
            do: {:halt, {next_cursor, entry}},
            else: {:cont, {next_cursor, nil}}
        end)

      selected
    end
  end

  defp deterministic_integer(seed) do
    <<value::unsigned-integer-size(64), _rest::binary>> = :crypto.hash(:sha256, seed)
    value
  end

  defp base_kill_xp(npc_id, ultra_rare?) do
    npc = Content.fetch!("npcs", npc_id)
    base = max(npc["level"] * 12, 12)
    if ultra_rare?, do: base * 3, else: base
  end

  defp quest_xp(completed_quests) do
    Enum.sum(Enum.map(completed_quests, & &1["xp"]))
  end

  defp level_for_experience(experience) do
    cond do
      experience >= 1_000 -> @max_level
      experience >= 600 -> 4
      experience >= 300 -> 3
      experience >= 100 -> 2
      true -> 1
    end
  end

  defp lock_characters(character_ids) do
    ids = character_ids |> Enum.uniq() |> Enum.sort()

    Repo.all(
      from(character in Character,
        where: character.id in ^ids,
        order_by: [asc: character.id],
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_kill_id(kill_id) do
    SQL.query!(
      Repo,
      "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
      ["reward:" <> kill_id]
    )
  end

  defp insert_outbox(receipt, event, summaries, now) do
    %Event{}
    |> Event.changeset(%{
      aggregate_type: "zone_reward",
      aggregate_id: receipt.id,
      event_type: "zone_reward.processed",
      payload: %{
        "kill_id" => event.kill_id,
        "npc_id" => event.npc_id,
        "recipients" => stringify_keys(summaries)
      },
      idempotency_key: "zone_reward:#{event.kill_id}",
      available_at: now
    })
    |> Repo.insert()
  end

  defp validate_event(event) do
    valid? =
      event.type == "npc_defeated" and is_binary(event.kill_id) and
        byte_size(event.kill_id) > 0 and is_integer(event.server_tick) and
        event.server_tick >= 0 and is_binary(event.npc_id) and
        is_binary(event.loot_table_id) and is_list(event.eligible_character_ids) and
        Enum.all?(event.eligible_character_ids, &valid_uuid?/1) and
        is_integer(event.coin) and event.coin >= 0 and is_integer(event.x) and
        is_integer(event.z) and is_boolean(event.ultra_rare)

    if valid?, do: :ok, else: {:error, :invalid_event}
  end

  defp valid_uuid?(value) when is_binary(value), do: match?({:ok, _}, Ecto.UUID.cast(value))
  defp valid_uuid?(_value), do: false

  defp normalize_event(event) do
    %{
      type: event_value(event, :type),
      kill_id: event_value(event, :kill_id),
      server_tick: event_value(event, :server_tick),
      npc_id: event_value(event, :npc_id),
      loot_table_id: event_value(event, :loot_table_id),
      eligible_character_ids: event_value(event, :eligible_character_ids) || [],
      coin: event_value(event, :coin),
      x: event_value(event, :x),
      z: event_value(event, :z),
      ultra_rare: event_value(event, :ultra_rare),
      raw: event
    }
  end

  defp event_value(event, key) do
    Map.get(event, key, Map.get(event, Atom.to_string(key)))
  end

  defp stringify_keys(value) when is_struct(value),
    do: value |> Map.from_struct() |> stringify_keys()

  defp stringify_keys(value) when is_map(value) do
    Map.new(value, fn {key, nested} ->
      string_key = if is_atom(key), do: Atom.to_string(key), else: to_string(key)
      {string_key, stringify_keys(nested)}
    end)
  end

  defp stringify_keys(value) when is_list(value), do: Enum.map(value, &stringify_keys/1)
  defp stringify_keys(value) when is_atom(value), do: Atom.to_string(value)
  defp stringify_keys(value), do: value

  defp normalize_result({:ok, {status, receipt}}), do: {:ok, status, receipt}
  defp normalize_result({:error, reason}), do: {:error, reason}
end
