defmodule Grimmorts.Rewards.Worker do
  @moduledoc false

  use Oban.Worker,
    queue: :economy,
    max_attempts: 10,
    unique: [period: :infinity, keys: [:kill_id], states: :incomplete]

  alias Grimmorts.Realtime.SessionRegistry
  alias Grimmorts.Rewards
  alias Grimmorts.World.ZoneServer

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{
          "zone_instance_key" => zone_instance_key,
          "event" => event
        }
      }) do
    case Rewards.process_npc_defeat(zone_instance_key, event) do
      {:ok, _status, receipt} ->
        progress = Rewards.character_progress(receipt.recipient_ids)
        ZoneServer.sync_character_progress(zone_instance_key, progress)

        Enum.each(receipt.recipient_ids, fn character_id ->
          SessionRegistry.notify(
            character_id,
            {:loot_offer,
             %{
               status: "available",
               kill_id: receipt.kill_id,
               server_tick: receipt.server_tick
             }}
          )
        end)

        :ok

      {:error, :invalid_event} ->
        {:cancel, :invalid_event}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
