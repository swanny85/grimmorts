defmodule Grimmorts.Loot.ReleaseWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :economy,
    max_attempts: 5,
    unique: [
      period: :infinity,
      keys: [:allocation_id],
      states: :incomplete
    ]

  alias Grimmorts.Loot

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"allocation_id" => allocation_id}, scheduled_at: scheduled_at}) do
    case Loot.release_due_allocation(allocation_id, scheduled_at) do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
