defmodule Grimmorts.Groups.HirelingContract do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Groups.Party

  @statuses ~w(active grace dismissed)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "hireling_contracts" do
    belongs_to :party, Party

    field :npc_key, :string
    field :role_key, :string
    field :status, :string, default: "active"
    field :periodic_fee, :integer
    field :next_charge_at, :utc_datetime_usec
    field :dismiss_at, :utc_datetime_usec
    field :last_billing_key, :string

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(contract, attrs) do
    contract
    |> cast(attrs, [
      :npc_key,
      :role_key,
      :status,
      :periodic_fee,
      :next_charge_at,
      :dismiss_at,
      :last_billing_key
    ])
    |> validate_required([
      :party_id,
      :npc_key,
      :role_key,
      :status,
      :periodic_fee,
      :next_charge_at
    ])
    |> validate_number(:periodic_fee, greater_than_or_equal_to: 0)
    |> validate_inclusion(:status, @statuses)
    |> foreign_key_constraint(:party_id)
    |> check_constraint(:periodic_fee, name: :hireling_contracts_fee_non_negative)
    |> check_constraint(:status, name: :hireling_contracts_valid_status)
  end
end
