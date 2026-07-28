defmodule Grimmorts.World.AnchorUnlocks do
  @moduledoc """
  Idempotently bridges authoritative port-anchor interactions to durable
  character unlocks.
  """

  import Ecto.Query, warn: false

  alias Ecto.Adapters.SQL
  alias Grimmorts.Characters.Character
  alias Grimmorts.Content
  alias Grimmorts.Outbox.Event
  alias Grimmorts.Repo
  alias Grimmorts.World.{AnchorUnlockReceipt, AnchorUnlockWorker}

  @doc false
  def enqueue_zone_events(zone_instance_key, events)
      when is_binary(zone_instance_key) and is_list(events) do
    events
    |> Enum.filter(&(event_value(&1, :type) == "anchor_unlocked"))
    |> Enum.reduce_while(:ok, fn event, :ok ->
      event = stringify_keys(event)

      job =
        AnchorUnlockWorker.new(%{
          event_key: event["event_key"],
          zone_instance_key: zone_instance_key,
          event: event
        })

      case Oban.insert(job) do
        {:ok, _job} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  @doc false
  def process_event(zone_instance_key, raw_event)
      when is_binary(zone_instance_key) and is_map(raw_event) do
    event = normalize_event(raw_event)

    with :ok <- validate_event(zone_instance_key, event) do
      Repo.transact(fn ->
        lock_event_key(event.event_key)

        case Repo.get_by(AnchorUnlockReceipt, event_key: event.event_key) do
          %AnchorUnlockReceipt{} = receipt ->
            {:ok, {:already_processed, result_for_receipt(receipt)}}

          nil ->
            apply_unlock(zone_instance_key, event)
        end
      end)
      |> normalize_result()
    end
  end

  def process_event(_zone_instance_key, _event), do: {:error, :invalid_event}

  defp apply_unlock(zone_instance_key, event) do
    now = DateTime.utc_now(:microsecond)

    with %Character{} = character <- lock_character(event.character_id),
         {:ok, updated} <-
           character
           |> Character.checkpoint_changeset(%{
             unlocked_anchors: [event.anchor_id | character.unlocked_anchors]
           })
           |> Repo.update(),
         {:ok, receipt} <-
           %AnchorUnlockReceipt{}
           |> AnchorUnlockReceipt.changeset(%{
             event_key: event.event_key,
             character_id: character.id,
             anchor_id: event.anchor_id,
             zone_instance_key: zone_instance_key,
             server_tick: event.server_tick,
             processed_at: now
           })
           |> Repo.insert(),
         {:ok, _outbox} <- insert_outbox(receipt, updated.unlocked_anchors, now) do
      {:ok,
       {:processed,
        %{
          receipt: receipt,
          character_id: updated.id,
          anchor_id: event.anchor_id,
          unlocked_anchors: updated.unlocked_anchors
        }}}
    else
      nil -> {:error, :character_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp result_for_receipt(receipt) do
    character = Repo.get!(Character, receipt.character_id)

    %{
      receipt: receipt,
      character_id: receipt.character_id,
      anchor_id: receipt.anchor_id,
      unlocked_anchors: character.unlocked_anchors
    }
  end

  defp insert_outbox(receipt, unlocked_anchors, now) do
    %Event{}
    |> Event.changeset(%{
      aggregate_type: "port_anchor",
      aggregate_id: receipt.id,
      event_type: "port_anchor.unlocked",
      payload: %{
        "event_key" => receipt.event_key,
        "character_id" => receipt.character_id,
        "anchor_id" => receipt.anchor_id,
        "zone_instance_key" => receipt.zone_instance_key,
        "server_tick" => receipt.server_tick,
        "unlocked_anchors" => unlocked_anchors
      },
      idempotency_key: "anchor_unlock:#{receipt.event_key}",
      available_at: now
    })
    |> Repo.insert()
  end

  defp validate_event(zone_instance_key, event) do
    expected_key = "anchor-unlock:#{event.character_id}:#{event.anchor_id}"

    valid? =
      byte_size(zone_instance_key) in 1..255 and event.type == "anchor_unlocked" and
        is_binary(event.event_key) and byte_size(event.event_key) in 1..255 and
        event.event_key == expected_key and valid_uuid?(event.character_id) and
        unlockable_anchor?(event.anchor_id) and is_integer(event.server_tick) and
        event.server_tick >= 0

    if valid?, do: :ok, else: {:error, :invalid_event}
  end

  defp unlockable_anchor?(anchor_id) when is_binary(anchor_id) do
    Content.list("zone")
    |> Enum.any?(fn zone ->
      Enum.any?(zone["port_anchors"], fn anchor ->
        anchor["id"] == anchor_id and anchor["unlockable"] == true
      end)
    end)
  end

  defp unlockable_anchor?(_anchor_id), do: false

  defp normalize_event(event) do
    %{
      type: event_value(event, :type),
      event_key: event_value(event, :event_key),
      character_id: event_value(event, :character_id),
      anchor_id: event_value(event, :anchor_id),
      server_tick: event_value(event, :server_tick)
    }
  end

  defp lock_character(character_id) do
    Repo.one(
      from(character in Character,
        where: character.id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_event_key(event_key) do
    SQL.query!(
      Repo,
      "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
      ["anchor_unlock:" <> event_key]
    )
  end

  defp event_value(event, key) do
    Map.get(event, key, Map.get(event, Atom.to_string(key)))
  end

  defp valid_uuid?(value) when is_binary(value), do: match?({:ok, _}, Ecto.UUID.cast(value))
  defp valid_uuid?(_value), do: false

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

  defp normalize_result({:ok, {status, result}}), do: {:ok, status, result}
  defp normalize_result({:error, reason}), do: {:error, reason}
end
