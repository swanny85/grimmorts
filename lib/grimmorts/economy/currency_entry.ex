defmodule Grimmorts.Economy.CurrencyEntry do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "currency_entries" do
    belongs_to :character, Character

    field :idempotency_key, :string
    field :reason, :string
    field :amount, :integer
    field :balance_after, :integer
    field :metadata, :map, default: %{}

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [:idempotency_key, :reason, :amount, :balance_after, :metadata])
    |> validate_required([
      :character_id,
      :idempotency_key,
      :reason,
      :amount,
      :balance_after,
      :metadata
    ])
    |> validate_number(:amount, not_equal_to: 0)
    |> validate_number(:balance_after, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:character_id)
    |> unique_constraint([:character_id, :idempotency_key])
    |> check_constraint(:amount, name: :currency_entries_nonzero)
    |> check_constraint(:balance_after, name: :currency_entries_balance_non_negative)
  end
end
