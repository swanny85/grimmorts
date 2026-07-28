defmodule Grimmorts.Rewards.Receipt do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "reward_receipts" do
    field :kill_id, :string
    field :zone_instance_key, :string
    field :server_tick, :integer
    field :npc_key, :string
    field :recipient_ids, {:array, :binary_id}, default: []
    field :event_payload, :map, default: %{}
    field :processed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(receipt, attrs) do
    receipt
    |> cast(attrs, [
      :kill_id,
      :zone_instance_key,
      :server_tick,
      :npc_key,
      :recipient_ids,
      :event_payload,
      :processed_at
    ])
    |> validate_required([
      :kill_id,
      :zone_instance_key,
      :server_tick,
      :npc_key,
      :recipient_ids,
      :event_payload,
      :processed_at
    ])
    |> validate_number(:server_tick, greater_than_or_equal_to: 0)
    |> unique_constraint(:kill_id)
  end
end
