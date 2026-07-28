defmodule Grimmorts.Loot.LootAllocation do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character
  alias Grimmorts.Inventory.ItemInstance

  @statuses ~w(offered taken released expired)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "loot_allocations" do
    belongs_to :character, Character
    belongs_to :item_instance, ItemInstance

    field :source_key, :string
    field :template_key, :string
    field :status, :string, default: "offered"
    field :offered_at, :utc_datetime_usec
    field :releases_at, :utc_datetime_usec
    field :decided_at, :utc_datetime_usec
    field :zone_key, :string, default: "gloamreach"
    field :zone_instance_key, :string, default: "gloamreach-1"
    field :position_x, :integer, default: 0
    field :position_y, :integer, default: 0
    field :position_z, :integer, default: 0

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(allocation, attrs) do
    allocation
    |> cast(attrs, [
      :item_instance_id,
      :source_key,
      :template_key,
      :status,
      :offered_at,
      :releases_at,
      :decided_at,
      :zone_key,
      :zone_instance_key,
      :position_x,
      :position_y,
      :position_z
    ])
    |> validate_required([
      :character_id,
      :source_key,
      :template_key,
      :status,
      :offered_at,
      :releases_at,
      :zone_key,
      :zone_instance_key,
      :position_x,
      :position_y,
      :position_z
    ])
    |> validate_inclusion(:status, @statuses)
    |> foreign_key_constraint(:character_id)
    |> foreign_key_constraint(:item_instance_id)
    |> unique_constraint([:source_key, :character_id, :template_key])
    |> check_constraint(:status, name: :loot_allocations_valid_status)
  end
end
