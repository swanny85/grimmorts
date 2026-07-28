defmodule Grimmorts.Quests.ObjectiveWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :economy,
    max_attempts: 10,
    unique: [period: :infinity, keys: [:event_key], states: :incomplete]

  alias Grimmorts.Quests
  alias Grimmorts.World.ZoneServer

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{
          "zone_instance_key" => zone_instance_key,
          "event" => event
        }
      }) do
    case Quests.process_objective_event(event) do
      {:ok, _status, result} ->
        if result.character_id do
          ZoneServer.sync_character_progress(
            zone_instance_key,
            Quests.character_progress([result.character_id])
          )
        end

        :ok

      {:error, :invalid_event} ->
        {:cancel, :invalid_event}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
