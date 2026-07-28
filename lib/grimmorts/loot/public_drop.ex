defmodule Grimmorts.Loot.PublicDrop do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character
  alias Grimmorts.Inventory.ItemInstance

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "public_drops" do
    belongs_to :item_instance, ItemInstance
    belongs_to :owner_character, Character
    belongs_to :claimed_by_character, Character

    field :zone_key, :string
    field :zone_instance_key, :string
    field :position_x, :integer
    field :position_y, :integer
    field :position_z, :integer
    field :status, :string, default: "available"
    field :owner_until, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec
    field :claimed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(drop, attrs) do
    drop
    |> cast(attrs, [
      :item_instance_id,
      :owner_character_id,
      :zone_key,
      :zone_instance_key,
      :position_x,
      :position_y,
      :position_z,
      :status,
      :owner_until,
      :expires_at,
      :claimed_by_character_id,
      :claimed_at
    ])
    |> validate_required([
      :item_instance_id,
      :zone_key,
      :zone_instance_key,
      :position_x,
      :position_y,
      :position_z,
      :status,
      :expires_at
    ])
    |> validate_inclusion(:status, ~w(available claimed expired))
    |> foreign_key_constraint(:item_instance_id)
    |> foreign_key_constraint(:owner_character_id)
    |> foreign_key_constraint(:claimed_by_character_id)
    |> check_constraint(:status, name: :public_drops_valid_status)
  end
end
