defmodule Grimmorts.Outbox do
  @moduledoc """
  Transactional events awaiting durable background publication.
  """

  import Ecto.Query, warn: false

  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Outbox.Event
  alias Grimmorts.Repo

  def enqueue(%Scope{}, attrs), do: enqueue(:system, attrs)

  def enqueue(:system, attrs) do
    %Event{}
    |> Event.changeset(attrs)
    |> Repo.insert(
      on_conflict: :nothing,
      conflict_target: :idempotency_key,
      returning: true
    )
  end

  def list_pending(:system, limit \\ 100) do
    Event
    |> where([event], event.status == "pending")
    |> where([event], event.available_at <= ^DateTime.utc_now(:microsecond))
    |> order_by([event], asc: event.available_at)
    |> limit(^limit)
    |> Repo.all()
  end
end
