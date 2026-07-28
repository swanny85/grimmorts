defmodule Grimmorts.World.ZoneLease do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  @type t :: %__MODULE__{
          id: Ecto.UUID.t() | nil,
          instance_id: String.t() | nil,
          owner_node: String.t() | nil,
          generation: integer() | nil,
          lease_expires_at: DateTime.t() | nil
        }

  schema "zone_instance_leases" do
    field :instance_id, :string
    field :owner_node, :string
    field :generation, :integer
    field :lease_expires_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(lease, attrs) do
    lease
    |> cast(attrs, [:instance_id, :owner_node, :generation, :lease_expires_at])
    |> validate_required([:instance_id, :owner_node, :generation, :lease_expires_at])
    |> validate_number(:generation, greater_than: 0)
    |> unique_constraint(:instance_id)
    |> check_constraint(:generation, name: :zone_instance_leases_generation_positive)
  end
end
