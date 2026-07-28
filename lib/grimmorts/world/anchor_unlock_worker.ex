defmodule Grimmorts.World.AnchorUnlockWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :economy,
    max_attempts: 10,
    unique: [period: :infinity, keys: [:event_key], states: :incomplete]

  alias Grimmorts.World.{AnchorUnlocks, ZoneServer}

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{
          "zone_instance_key" => zone_instance_key,
          "event" => event
        }
      }) do
    case AnchorUnlocks.process_event(zone_instance_key, event) do
      {:ok, _status, result} ->
        ZoneServer.sync_character_anchors(zone_instance_key, [
          %{
            character_id: result.character_id,
            unlocked_anchors: result.unlocked_anchors
          }
        ])

        :ok

      {:error, :invalid_event} ->
        {:cancel, :invalid_event}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
