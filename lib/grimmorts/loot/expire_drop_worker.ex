defmodule Grimmorts.Loot.ExpireDropWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :economy,
    max_attempts: 5,
    unique: [
      period: :infinity,
      keys: [:drop_id],
      states: :incomplete
    ]

  alias Grimmorts.Loot

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"drop_id" => drop_id}, scheduled_at: scheduled_at}) do
    case Loot.expire_public_drop(drop_id, scheduled_at) do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
