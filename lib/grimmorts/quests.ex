defmodule Grimmorts.Quests do
  @moduledoc """
  Persists the ordered starter quest chain and idempotent objective progress.

  Kill objectives are advanced inside the durable NPC reward transaction.
  Authoritative interaction and discovery events arrive through Oban and are
  fenced by a unique objective receipt before progress or rewards change.
  """

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias Ecto.Adapters.SQL
  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Characters
  alias Grimmorts.Characters.Character
  alias Grimmorts.Content
  alias Grimmorts.Economy
  alias Grimmorts.Outbox.Event
  alias Grimmorts.Quests.{ObjectiveReceipt, ObjectiveWorker, QuestProgress}
  alias Grimmorts.Repo

  @max_level 5

  def list_progress(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)

    case progress_rows(character.id) do
      [] ->
        with {:ok, _first} <- initialize_chain(character.id) do
          progress_rows(character.id)
        else
          {:error, _reason} -> []
        end

      rows ->
        rows
    end
  end

  defp progress_rows(character_id) do
    QuestProgress
    |> where([progress], progress.character_id == ^character_id)
    |> order_by([progress], asc: progress.inserted_at)
    |> Repo.all()
  end

  def put_progress(%Scope{} = scope, character_id, attrs) do
    character = Characters.get_character!(scope, character_id)
    quest_key = Map.get(attrs, :quest_key) || Map.get(attrs, "quest_key")

    progress =
      Repo.get_by(QuestProgress, character_id: character.id, quest_key: quest_key) ||
        %QuestProgress{character_id: character.id}

    progress
    |> QuestProgress.changeset(attrs)
    |> Repo.insert_or_update()
  end

  @doc false
  def initialize_chain(character_id) when is_binary(character_id) do
    case ordered_definitions() do
      [first | _rest] -> ensure_progress(character_id, first)
      [] -> {:error, :quest_content_missing}
    end
  end

  @doc false
  def enqueue_zone_events(zone_instance_key, events)
      when is_binary(zone_instance_key) and is_list(events) do
    events
    |> Enum.filter(&(event_value(&1, :type) == "quest_objective"))
    |> Enum.reduce_while(:ok, fn event, :ok ->
      event = stringify_keys(event)

      job =
        ObjectiveWorker.new(%{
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
  def process_objective_event(raw_event) when is_map(raw_event) do
    event = normalize_event(raw_event)

    with :ok <- validate_event(event) do
      Repo.transact(fn ->
        lock_event_key(event.event_key)

        case Repo.get_by(ObjectiveReceipt, event_key: event.event_key) do
          %ObjectiveReceipt{} = receipt ->
            {:ok,
             {:already_processed,
              %{
                receipt: receipt,
                character_id: receipt.character_id,
                advanced: [],
                completed: []
              }}}

          nil ->
            apply_objective_event(event)
        end
      end)
      |> normalize_process_result()
    end
  end

  def process_objective_event(_event), do: {:error, :invalid_event}

  @doc false
  def advance_kill(character_id, npc_id, now \\ DateTime.utc_now(:microsecond))
      when is_binary(character_id) and is_binary(npc_id) do
    advance_matching(character_id, "kill", npc_id, now)
  end

  @doc false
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

  defp apply_objective_event(event) do
    now = DateTime.utc_now(:microsecond)

    with %Character{} = character <- lock_character(event.character_id),
         {:ok, receipt} <-
           %ObjectiveReceipt{}
           |> ObjectiveReceipt.changeset(%{
             event_key: event.event_key,
             character_id: character.id,
             objective: event.objective,
             target: event.target,
             server_tick: event.server_tick,
             processed_at: now
           })
           |> Repo.insert(),
         {:ok, result} <-
           advance_matching(character.id, event.objective, event.target, now),
         :ok <- grant_completion_coin(character.id, result.completed, event.event_key),
         {:ok, _character} <-
           grant_experience(character, completion_experience(result.completed)),
         {:ok, _event} <- insert_objective_outbox(receipt, result, now) do
      {:ok,
       {:processed,
        Map.merge(result, %{
          receipt: receipt,
          character_id: character.id
        })}}
    else
      nil -> {:error, :character_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp advance_matching(character_id, objective, target, now) do
    definitions =
      ordered_definitions()
      |> Enum.filter(&(&1["objective"] == objective and &1["target"] == target))
      |> Map.new(&{&1["id"], &1})

    quest_keys = Map.keys(definitions)

    progress_rows =
      QuestProgress
      |> where(
        [progress],
        progress.character_id == ^character_id and progress.status == "active" and
          progress.quest_key in ^quest_keys
      )
      |> order_by([progress], asc: progress.inserted_at)
      |> lock("FOR UPDATE")
      |> Repo.all()

    Enum.reduce_while(progress_rows, {:ok, %{advanced: [], completed: []}}, fn progress,
                                                                               {:ok, result} ->
      definition = Map.fetch!(definitions, progress.quest_key)
      required = definition["count"]
      previous = progress.objectives["current"] || 0
      current = min(previous + 1, required)
      completed? = current >= required

      objectives =
        progress.objectives
        |> Map.put("current", current)
        |> Map.put("required", required)
        |> Map.put("objective", objective)
        |> Map.put("target", target)

      changes =
        if completed? do
          %{objectives: objectives, status: "completed", completed_at: now}
        else
          %{objectives: objectives}
        end

      with {:ok, updated} <- progress |> change(changes) |> Repo.update(),
           {:ok, _next_progress} <- maybe_unlock_next(character_id, definition, completed?) do
        next_result = %{
          advanced: [updated | result.advanced],
          completed:
            if(completed?,
              do: [definition | result.completed],
              else: result.completed
            )
        }

        {:cont, {:ok, next_result}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, result} ->
        {:ok,
         %{
           advanced: Enum.reverse(result.advanced),
           completed: Enum.reverse(result.completed)
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_unlock_next(_character_id, _definition, false), do: {:ok, :not_completed}

  defp maybe_unlock_next(character_id, definition, true) do
    case Enum.find(ordered_definitions(), &(&1["order"] == definition["order"] + 1)) do
      nil -> {:ok, :chain_complete}
      next -> ensure_progress(character_id, next)
    end
  end

  defp ensure_progress(character_id, definition) do
    case Repo.get_by(QuestProgress,
           character_id: character_id,
           quest_key: definition["id"]
         ) do
      %QuestProgress{} = progress ->
        {:ok, progress}

      nil ->
        %QuestProgress{character_id: character_id}
        |> QuestProgress.changeset(%{
          quest_key: definition["id"],
          status: "active",
          objectives: initial_objectives(definition)
        })
        |> Repo.insert()
    end
  end

  defp initial_objectives(definition) do
    %{
      "current" => 0,
      "required" => definition["count"],
      "objective" => definition["objective"],
      "target" => definition["target"]
    }
  end

  defp grant_completion_coin(character_id, completed, event_key) do
    Enum.reduce_while(completed, :ok, fn definition, :ok ->
      case Economy.apply_entry(character_id, %{
             idempotency_key: "quest_completion:#{character_id}:#{definition["id"]}",
             reason: "quest_completion",
             amount: definition["coin"],
             metadata: %{
               "quest_id" => definition["id"],
               "completion_event_key" => event_key
             }
           }) do
        {:ok, _entry} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp grant_experience(character, 0), do: {:ok, character}

  defp grant_experience(character, amount) do
    debt_paid = min(character.experience_debt, amount)
    earned = amount - debt_paid
    experience = character.experience + earned

    character
    |> change(
      experience_debt: character.experience_debt - debt_paid,
      experience: experience,
      level: level_for_experience(experience)
    )
    |> Repo.update()
  end

  defp completion_experience(completed) do
    Enum.sum(Enum.map(completed, & &1["xp"]))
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

  defp insert_objective_outbox(receipt, result, now) do
    %Event{}
    |> Event.changeset(%{
      aggregate_type: "quest_objective",
      aggregate_id: receipt.id,
      event_type: "quest_objective.processed",
      payload: %{
        "event_key" => receipt.event_key,
        "character_id" => receipt.character_id,
        "objective" => receipt.objective,
        "target" => receipt.target,
        "advanced" => Enum.map(result.advanced, & &1.quest_key),
        "completed" => Enum.map(result.completed, & &1["id"])
      },
      idempotency_key: "quest_objective:#{receipt.event_key}",
      available_at: now
    })
    |> Repo.insert()
  end

  defp ordered_definitions do
    Content.list("quests") |> Enum.sort_by(& &1["order"])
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
      ["quest_objective:" <> event_key]
    )
  end

  defp validate_event(event) do
    valid? =
      event.type == "quest_objective" and is_binary(event.event_key) and
        byte_size(event.event_key) in 1..255 and valid_uuid?(event.character_id) and
        event.objective in ["speak", "discover", "kill", "loot"] and
        is_binary(event.target) and byte_size(event.target) in 1..64 and
        is_integer(event.server_tick) and event.server_tick >= 0

    if valid?, do: :ok, else: {:error, :invalid_event}
  end

  defp normalize_event(event) do
    %{
      type: event_value(event, :type),
      event_key: event_value(event, :event_key),
      character_id: event_value(event, :character_id),
      objective: event_value(event, :objective),
      target: event_value(event, :target),
      server_tick: event_value(event, :server_tick)
    }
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

  defp normalize_process_result({:ok, {status, result}}), do: {:ok, status, result}
  defp normalize_process_result({:error, reason}), do: {:error, reason}
end
