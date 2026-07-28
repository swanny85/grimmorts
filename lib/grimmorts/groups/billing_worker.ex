defmodule Grimmorts.Groups.BillingWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :economy,
    max_attempts: 5,
    unique: [
      period: :infinity,
      keys: [:contract_id, :action, :billing_at],
      states: :incomplete
    ]

  alias Grimmorts.Groups

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"contract_id" => contract_id, "action" => "charge"}
      }) do
    case Groups.bill_contract(contract_id) do
      {:ok, _result} -> :ok
      {:error, :contract_not_found} -> {:cancel, :contract_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def perform(%Oban.Job{
        args: %{"contract_id" => contract_id, "action" => "dismiss"}
      }) do
    case Groups.resolve_grace(contract_id, true) do
      {:ok, _result} ->
        :ok

      {:error, reason} when reason in [:contract_not_found, :not_in_grace] ->
        {:cancel, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
