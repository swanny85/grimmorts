defmodule Grimmorts.Outbox.Event do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "outbox_events" do
    field :aggregate_type, :string
    field :aggregate_id, :binary_id
    field :event_type, :string
    field :payload, :map, default: %{}
    field :idempotency_key, :string
    field :status, :string, default: "pending"
    field :attempts, :integer, default: 0
    field :available_at, :utc_datetime_usec
    field :processed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(event, attrs) do
    event
    |> cast(attrs, [
      :aggregate_type,
      :aggregate_id,
      :event_type,
      :payload,
      :idempotency_key,
      :status,
      :attempts,
      :available_at,
      :processed_at
    ])
    |> validate_required([
      :aggregate_type,
      :aggregate_id,
      :event_type,
      :payload,
      :idempotency_key,
      :status,
      :attempts,
      :available_at
    ])
    |> validate_number(:attempts, greater_than_or_equal_to: 0)
    |> validate_inclusion(:status, ~w(pending processing processed failed))
    |> unique_constraint(:idempotency_key)
    |> check_constraint(:attempts, name: :outbox_events_attempts_non_negative)
    |> check_constraint(:status, name: :outbox_events_valid_status)
  end
end
