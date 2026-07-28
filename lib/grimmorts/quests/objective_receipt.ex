defmodule Grimmorts.Quests.ObjectiveReceipt do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "quest_objective_receipts" do
    field :event_key, :string
    field :objective, :string
    field :target, :string
    field :server_tick, :integer
    field :processed_at, :utc_datetime_usec

    belongs_to :character, Character

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(receipt, attrs) do
    receipt
    |> cast(attrs, [
      :event_key,
      :character_id,
      :objective,
      :target,
      :server_tick,
      :processed_at
    ])
    |> validate_required([
      :event_key,
      :character_id,
      :objective,
      :target,
      :server_tick,
      :processed_at
    ])
    |> validate_length(:event_key, min: 1, max: 255)
    |> validate_number(:server_tick, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:character_id)
    |> unique_constraint(:event_key)
  end
end
